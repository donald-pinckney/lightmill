// Decodes raws with LibRaw into what Lightmill's pipeline starts from: linear,
// camera-reference white balance, stored orientation. For three-colour and monochrome
// sensors the pixels stay in the camera's RGB and unclipped, so Lightmill can rebuild clipped
// highlights before converting to Rec.2020 (see lightmill_libraw.h).
#include "../include/lightmill_libraw.h"
#include "../LibRaw/libraw/libraw.h"
#include "../LibRaw/libraw/libraw_internal.h"

#include <cmath>
#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <vector>

namespace {

void copy_string(char *dst, size_t n, const char *src) {
    std::strncpy(dst, src ? src : "", n - 1);
    dst[n - 1] = 0;
}

int fail(lightmill_raw_image *out, const char *what, int code) {
    std::snprintf(out->error, sizeof out->error, "%s: %s", what, libraw_strerror(code));
    return code ? code : -1;
}

// EXIF tags LibRaw reads past without keeping, caught through its EXIF callback (LibRaw
// calls it for every tag it parses, with the stream at the tag's value). Register with
// watch() before opening the file.
struct ExifReader {
    // ExposureBiasValue (0x9204), in EV. LibRaw has no field for it.
    float exposure_bias = 0;
    // 2: from an EXIF IFD (parse_exif passes the bare tag); 1: from another IFD (TIFF IFDs
    // and RW2's add bits above the tag); 0: not seen. The first of the best kind wins.
    int exposure_bias_found = 0;

    // DateTimeOriginal (0x9003) as the file has it ("2025:01:12 15:04:05"): LibRaw keeps
    // only a timestamp made with mktime, in this machine's time zone.
    char date_time_original[32] = {0};
    // Make and Model (0x010f, 0x0110) as the file spells them ("NIKON CORPORATION");
    // LibRaw keeps its own normalized names.
    char make[64] = {0}, model[64] = {0};
    // LensModel (0xa434), as the EXIF has it.
    char lens_model[128] = {0};

    void watch(LibRaw &raw) { raw.set_exifparser_handler(&ExifReader::callback, this); }

    static void read_ascii(LibRaw_abstract_datastream *s, int len, char *dst, size_t n) {
        if (dst[0] || len < 1) return;  // the first one wins
        const size_t count = std::min(size_t(len), n - 1);
        if (s->read(dst, 1, count) != int(count)) { dst[0] = 0; return; }
        dst[count] = 0;
        // Trailing spaces and padding, as cameras write them.
        for (size_t i = std::strlen(dst); i > 0 && (dst[i - 1] == ' ' || dst[i - 1] == '\0'); i--) dst[i - 1] = 0;
    }

    static int32_t read32(LibRaw_abstract_datastream *s, unsigned order) {
        unsigned char b[4];
        if (s->read(b, 1, 4) != 4) return 0;
        uint32_t v = order == 0x4949 ? uint32_t(b[0]) | uint32_t(b[1]) << 8 | uint32_t(b[2]) << 16 | uint32_t(b[3]) << 24
                                     : uint32_t(b[3]) | uint32_t(b[2]) << 8 | uint32_t(b[1]) << 16 | uint32_t(b[0]) << 24;
        return int32_t(v);
    }

    static void callback(void *context, int tag, int type, int len, unsigned int order, void *stream, INT64) {
        auto *self = static_cast<ExifReader *>(context);
        auto *stream_ = static_cast<LibRaw_abstract_datastream *>(stream);
        if (type == 2) {
            switch (tag & 0xffff) {
            case 0x9003: read_ascii(stream_, len, self->date_time_original, sizeof self->date_time_original); return;
            case 0x010f: read_ascii(stream_, len, self->make, sizeof self->make); return;
            case 0x0110: read_ascii(stream_, len, self->model, sizeof self->model); return;
            case 0xa434: read_ascii(stream_, len, self->lens_model, sizeof self->lens_model); return;
            default: return;
            }
        }
        if ((tag & 0xffff) != 0x9204 || len < 1) return;
        const int kind = tag == 0x9204 ? 2 : 1;
        if (kind <= self->exposure_bias_found) return;
        // SRATIONAL (10) as the standard says; RATIONAL (5) seen in the wild too.
        if (type != 10 && type != 5) return;
        auto *s = static_cast<LibRaw_abstract_datastream *>(stream);
        const int32_t num = read32(s, order), den = read32(s, order);
        if (den == 0) return;
        const double ev = type == 10 ? double(num) / double(den) : double(uint32_t(num)) / double(uint32_t(den));
        if (!std::isfinite(ev) || std::fabs(ev) > 20) return;
        self->exposure_bias = float(ev);
        self->exposure_bias_found = kind;
    }
};

// LibRaw, with what it keeps to itself.
struct Decoder : LibRaw {
    // Whether it leaves this raw's black level to its general code (some formats subtract
    // it their own way).
    bool ordinary_black() {
        if (is_phaseone_compressed() || imgdata.idata.is_foveon) return false;
        libraw_decoder_info_t info{};
        return get_decoder_info(&info) == LIBRAW_SUCCESS && info.decoder_name
            && std::strcmp(info.decoder_name, "canon_600_load_raw()") != 0;
    }

    // The first `n` bytes of the JPEG preview (fewer if it's shorter); none without one.
    std::vector<unsigned char> preview_start(size_t n) {
        std::vector<unsigned char> out;
        LibRaw_abstract_datastream *s = libraw_internal_data.internal_data.input;
        const INT64 at = libraw_internal_data.internal_data.toffset;
        const size_t length = std::min(n, size_t(imgdata.thumbnail.tlength));
        if (!s || at <= 0 || length < 4) return out;
        out.resize(length);
        const INT64 was = s->tell();
        s->seek(at, SEEK_SET);
        const int got = s->read(out.data(), 1, length);
        s->seek(was, SEEK_SET);
        out.resize(got > 0 ? size_t(got) : 0);
        if (out.size() < 4 || out[0] != 0xff || out[1] != 0xd8) out.clear();
        return out;
    }
};

// Panasonic's maker note names the lens (LensType, 0x0051: "LUMIX G VARIO 12-32/F3.5-5.6"),
// in every camera's raws, but in the EXIF of the JPEG preview, which LibRaw doesn't parse.
// Newer cameras write LensModel as well.
struct PanasonicLens {
    char name[128] = {0};

    static void callback(void *context, int tag, int type, int len, unsigned int, void *stream, INT64) {
        if (tag != 0x0051 || type != 2) return;
        auto *self = static_cast<PanasonicLens *>(context);
        ExifReader::read_ascii(static_cast<LibRaw_abstract_datastream *>(stream), len, self->name, sizeof self->name);
        if (std::strcmp(self->name, "N/A") == 0) self->name[0] = 0;  // cameras with a fixed lens
    }

    explicit PanasonicLens(Decoder &raw) {
        // LibRaw's own parser reads the preview: its EXIF is in the first segment, 64 KB
        // at most. LibRaw then says it isn't a raw, which doesn't matter.
        std::vector<unsigned char> jpeg = raw.preview_start(68 * 1024);
        if (jpeg.empty()) return;
        auto preview = std::make_unique<LibRaw>();
        preview->set_makernotes_handler(&PanasonicLens::callback, this);
        preview->open_buffer(jpeg.data(), jpeg.size());
    }
};

// "18-140mm f/3.5-5.6", from a focal and aperture range; false when either is missing.
bool describe_lens(float min_focal, float max_focal, float ap_wide, float ap_tele, char *dst, size_t n) {
    // One focal length or aperture is recorded twice, or once with 0 for the other.
    if (max_focal == 0) max_focal = min_focal;
    if (ap_tele == 0) ap_tele = ap_wide;
    auto within = [](float v, float lo, float hi) { return std::isfinite(v) && v >= lo && v <= hi; };
    if (!within(min_focal, 1, 3000) || !within(max_focal, min_focal, 3000)) return false;
    if (!within(ap_wide, 0.5f, 64) || !within(ap_tele, 0.5f, 64)) return false;
    // At most one decimal, and none when it's 0.
    struct Number {
        char text[16];
        explicit Number(float v) {
            const long tenths = std::lround(double(v) * 10);
            if (tenths % 10) std::snprintf(text, sizeof text, "%ld.%ld", tenths / 10, tenths % 10);
            else std::snprintf(text, sizeof text, "%ld", tenths / 10);
        }
    };
    const Number f0(min_focal), f1(max_focal), a0(ap_wide), a1(ap_tele);
    const bool zoom = std::strcmp(f0.text, f1.text) != 0, varies = std::strcmp(a0.text, a1.text) != 0;
    std::snprintf(dst, n, "%s%s%smm f/%s%s%s", f0.text, zoom ? "-" : "", zoom ? f1.text : "",
                  a0.text, varies ? "-" : "", varies ? a1.text : "");
    return true;
}

// The lens, the same for identifying (what the library stores) and decoding (what Lens
// Correction looks up): its name where the file has one (the EXIF's LensModel, else what
// LibRaw found in the maker notes, else Panasonic's), else its focal lengths and apertures
// (#74). Those come from the maker notes first: Sony's compacts give the 35 mm equivalents
// there ("24-200mm"), the way Sony names those lenses, and the real ones in the EXIF.
void copy_lens_name(Decoder &raw, const ExifReader &exif, char *dst, size_t n) {
    const libraw_lensinfo_t &lens = raw.imgdata.lens;
    for (const char *name : {(const char *)exif.lens_model, (const char *)lens.Lens, (const char *)lens.makernotes.Lens})
        if (name[0]) return copy_string(dst, n, name);
    if (std::strcmp(raw.imgdata.idata.make, "Panasonic") == 0) {
        const PanasonicLens panasonic(raw);
        if (panasonic.name[0]) return copy_string(dst, n, panasonic.name);
    }
    const libraw_makernotes_lens_t &mn = lens.makernotes;
    const libraw_dnglens_t &dng = lens.dng;
    if (describe_lens(mn.MinFocal, mn.MaxFocal, mn.MaxAp4MinFocal, mn.MaxAp4MaxFocal, dst, n)) return;
    if (describe_lens(lens.MinFocal, lens.MaxFocal, lens.MaxAp4MinFocal, lens.MaxAp4MaxFocal, dst, n)) return;
    if (describe_lens(dng.MinFocal, dng.MaxFocal, dng.MaxAp4MinFocal, dng.MaxAp4MaxFocal, dst, n)) return;
    dst[0] = 0;
}

// Takes the part of the black level that every pixel shares out of LibRaw's settings and
// returns it. LibRaw cuts whatever is below black to 0, but noise goes below black as
// often as above: without its lower half dark areas come out too bright, in red and blue
// most, which showed as purple shadows (#3). Left in the pixels, the shared black is a
// pedestal that keeps them above 0 until decode_into subtracts it, in floats.
// After unpacking, before processing; the parts are the ones LibRaw's adjust_bl knows.
unsigned take_black(libraw_colordata_t &c, bool monochrome) {
    // One channel: only the first level means anything.
    if (monochrome) c.cblack[1] = c.cblack[2] = c.cblack[3] = c.cblack[0];
    unsigned taken = c.black;
    c.black = 0;
    // Per channel.
    const unsigned channel = *std::min_element(c.cblack, c.cblack + 4);
    for (int k = 0; k < 4; k++) c.cblack[k] -= channel;
    taken += channel;
    // A pattern repeated over the sensor (Fujifilm's is 6 × 6).
    const size_t cells = size_t(c.cblack[4]) * c.cblack[5];
    if (cells > 0 && cells <= LIBRAW_CBLACK_SIZE - 6) {
        unsigned *cell = c.cblack + 6;
        const unsigned shared = *std::min_element(cell, cell + cells);
        for (size_t k = 0; k < cells; k++) cell[k] -= shared;
        taken += shared;
    }
    return taken;
}

int decode_into(Decoder &raw, const ExifReader &exif, int opened, int half_size, lightmill_raw_image *out) {
    if (opened != LIBRAW_SUCCESS) return fail(out, "open", opened);
    out->exposure_bias = exif.exposure_bias;

    libraw_output_params_t &p = raw.imgdata.params;
    // Three-colour sensors: the camera's RGB, unclipped (Lightmill converts and rebuilds
    // highlights). Monochrome ones: their one channel, which becomes all three below.
    // Others (CMYG and the like): Rec.2020 from LibRaw, clipped.
    const bool monochrome = raw.imgdata.idata.colors == 1;
    const bool camera_space = raw.imgdata.idata.colors == 3 || monochrome;
    p.output_color = camera_space ? 0 : 8;
    p.output_bps = 16;
    p.gamm[0] = 1.0;         // linear
    p.gamm[1] = 1.0;
    p.no_auto_bright = 1;    // white level maps to 1.0, no automatic brightening
    p.use_camera_wb = 0;     // camera reference (daylight multipliers): Lightmill's own
    p.use_auto_wb = 0;       // white balance happens later, in color calibration
    // One channel has no balance: white is 1, whatever multipliers the file or LibRaw's
    // camera table has.
    if (monochrome) std::fill(p.user_mul, p.user_mul + 4, 1.0f);
    p.user_flip = 0;         // keep the stored orientation; Lightmill rotates
    // Unclipped: white balance scaling leaves every channel below the converter's range
    // instead of clipping the scaled-up ones (Lightmill rebuilds them). Clip otherwise.
    p.highlight = camera_space ? 1 : 0;
    p.half_size = half_size ? 1 : 0;
    // White is the file's white level, never this photo's brightest value. LibRaw's
    // default (0.75) raises or lowers white to the brightest value when that's above 75%
    // of it, so the same scene would develop brighter or darker depending on the rest of
    // the frame, and proxies wouldn't match their originals.
    p.adjust_maximum_thr = 0.0f;

    int rc = raw.unpack();
    if (rc != LIBRAW_SUCCESS) return fail(out, "unpack", rc);

    // Where the file records where its sensor actually saturates (Canon's specular white
    // level, a DNG's WhiteLevel, other makers' equivalents; LibRaw collects them in
    // linear_max), use that: it's below the converter's full range (Canon R50 at ISO 100:
    // 11606 of 16383), and scaling to the full range leaves clipped highlights at ~70% and
    // the whole photo ~0.5 EV darker than darktable develops it. The lowest channel's
    // level is where clipping starts. Set in rawdata.color: processing starts by copying
    // it over imgdata.color, so a change made only there would be lost.
    {
        libraw_colordata_t &c = raw.imgdata.rawdata.color;
        unsigned level = 0;
        for (int k = 0; k < 4; k++)
            if (c.linear_max[k] > c.black && (level == 0 || c.linear_max[k] < level)) level = c.linear_max[k];
        if (level > 0 && level < c.maximum) c.maximum = level;
    }
    const unsigned pedestal = camera_space && raw.ordinary_black() ? take_black(raw.imgdata.rawdata.color, monochrome) : 0;
    out->full_width = raw.imgdata.sizes.width;
    out->full_height = raw.imgdata.sizes.height;
    // Read before processing: with user_flip = 0, processing overwrites flip with 0.
    out->flip = raw.imgdata.sizes.flip;
    rc = raw.dcraw_process();
    if (rc != LIBRAW_SUCCESS) return fail(out, "process", rc);

    int err = 0;
    libraw_processed_image_t *img = raw.dcraw_make_mem_image(&err);
    if (!img) return fail(out, "image", err);
    std::unique_ptr<libraw_processed_image_t, void (*)(libraw_processed_image_t *)> guard(img, LibRaw::dcraw_clear_mem);
    if (img->type != LIBRAW_IMAGE_BITMAP || img->colors != (monochrome ? 1 : 3) || img->bits != 16) {
        std::snprintf(out->error, sizeof out->error, "unexpected image layout");
        return -1;
    }

    // After processing, pre_mul is normalised so the largest is 1 (unclipped) and channel
    // c saturates at pre_mul[c] of the output range. The smallest saturates first; Lightmill's
    // white (1.0) is there, as when clipping.
    out->camera_space = camera_space ? 1 : 0;
    out->monochrome = monochrome ? 1 : 0;
    out->exposure = 1.0f;
    if (camera_space) {
        const float *m = raw.imgdata.color.pre_mul;
        float lowest = m[0];
        for (int k = 0; k < 3; k++) { out->clip[k] = m[k]; if (m[k] < lowest) lowest = m[k]; }
        out->exposure = lowest > 0 ? 1.0f / lowest : 1.0f;
        // As LibRaw itself would for Rec.2020 output: its sRGB-to-Rec.2020 matrix after
        // rgb_cam (camera to linear sRGB). Gray is gray in any RGB: no matrix for it.
        for (int i = 0; i < 3; i++)
            for (int j = 0; j < 3; j++) {
                if (monochrome) { out->camera_to_rec2020[i][j] = i == j ? 1.0f : 0.0f; continue; }
                double v = 0;
                for (int k = 0; k < 3; k++) v += LibRaw_constants::rec2020_rgb[i][k] * raw.imgdata.color.rgb_cam[k][j];
                out->camera_to_rec2020[i][j] = float(v);
            }
    }

    // A DNG's BaselineExposure: how much brighter than its values the picture is meant to
    // be (Samsung's Galaxy Ultra DNGs are stored 3 EV dark; #16). LibRaw marks none as -999.
    const float baseline = raw.imgdata.color.dng_levels.baseline_exposure;
    if (raw.imgdata.idata.dng_version && baseline > -100 && baseline < 100) out->exposure *= std::exp2(baseline);

    // LibRaw decodes at half size by gathering each 2 x 2 of a mosaic, and leaves a raw
    // without one at full size. Average a monochrome raw's 2 x 2s here, so previews and
    // proxies of it take a quarter of the memory too.
    const int step = monochrome && half_size ? 2 : 1;
    out->width = (img->width + step - 1) / step;
    out->height = (img->height + step - 1) / step;
    const size_t n = size_t(out->width) * out->height;
    out->pixels = static_cast<float *>(std::malloc(n * 4 * sizeof(float)));
    if (!out->pixels) return fail(out, "memory", LIBRAW_UNSUFFICIENT_MEMORY);
    const unsigned short *src = reinterpret_cast<const unsigned short *>(img->data);
    // LibRaw scaled channel c so that `maximum` (white, with the pedestal still under it)
    // is at pre_mul[c]; without the pedestal, white is there and black at 0.
    float scale = 1.0f / 65535.0f, black[3] = {0, 0, 0};
    const float white = float(raw.imgdata.color.maximum);
    if (pedestal > 0 && white > float(pedestal)) {
        const float range = white - float(pedestal);
        scale *= white / range;
        for (int k = 0; k < 3; k++) black[k] = raw.imgdata.color.pre_mul[k] * float(pedestal) / range;
    }
    if (monochrome) {
        for (int y = 0; y < out->height; y++)
            for (int x = 0; x < out->width; x++) {
                unsigned sum = 0, count = 0;
                for (int v = y * step; v < std::min((y + 1) * step, int(img->height)); v++)
                    for (int u = x * step; u < std::min((x + 1) * step, int(img->width)); u++) {
                        sum += src[size_t(v) * img->width + u];
                        count++;
                    }
                const float gray = float(sum) / float(count) * scale - black[0];
                float *to = out->pixels + 4 * (size_t(y) * out->width + x);
                to[0] = to[1] = to[2] = gray;
                to[3] = 1.0f;
            }
    } else {
        for (size_t i = 0; i < n; i++) {
            for (int k = 0; k < 3; k++) out->pixels[4 * i + k] = src[3 * i + k] * scale - black[k];
            out->pixels[4 * i + 3] = 1.0f;
        }
    }

    // As-shot white in camera RGB (lightmill_libraw_as_shot_camera), over all the sensor's
    // colours (four on CMYG sensors); rgb_cam takes it to
    // linear sRGB. The daylight multipliers are pre_mul as the file was read
    // (rawdata.color): processing changes imgdata.color's, differently for raws the
    // camera already balanced, so reading those afterwards needed a special case (#2).
    const libraw_colordata_t &c = raw.imgdata.color;
    const int colors = raw.imgdata.idata.colors;
    float daylight[4];
    for (int k = 0; k < 4; k++) daylight[k] = raw.imgdata.rawdata.color.pre_mul[k];
    // As processing does when the file has none.
    if (daylight[1] == 0) daylight[1] = 1;
    if (daylight[3] == 0) daylight[3] = colors < 4 ? daylight[1] : 1;
    bool known = colors >= 3 && colors <= 4;
    for (int k = 0; k < colors && known; k++) known = c.cam_mul[k] > 0 && daylight[k] > 0;
    if (known) {
        float cam[4];
        lightmill_libraw_as_shot_camera(daylight, c.cam_mul, colors, cam);
        for (int i = 0; i < 3; i++) {
            float v = 0;
            for (int k = 0; k < colors; k++) v += c.rgb_cam[i][k] * cam[k];
            out->as_shot_srgb[i] = v;
        }
        out->has_as_shot = 1;
    }

    // Highlight preservation, from the maker notes (what the settings mean is the cameras'
    // convention: Canon ALO Standard/Low/Strong hold back about 0.5/0.33/0.66 EV,
    // Fujifilm DR200/DR400 one and two stops).
    out->highlight_preservation = 0;
    const libraw_makernotes_t &mn = raw.imgdata.makernotes;
    switch (mn.canon.AutoLightingOptimizer) {
    case 0: out->highlight_preservation = 0.5f; break;
    case 1: out->highlight_preservation = 0.33f; break;
    case 2: out->highlight_preservation = 0.66f; break;
    default: break;
    }
    unsigned dr = mn.fuji.DevelopmentDynamicRange != 0xffff ? mn.fuji.DevelopmentDynamicRange : mn.fuji.AutoDynamicRange;
    if (dr == 200) out->highlight_preservation = 1.0f;
    else if (dr == 400) out->highlight_preservation = 2.0f;

    copy_string(out->make, sizeof out->make, raw.imgdata.idata.make);
    copy_string(out->model, sizeof out->model, raw.imgdata.idata.model);
    copy_lens_name(raw, exif, out->lens, sizeof out->lens);
    out->iso = raw.imgdata.other.iso_speed;
    out->shutter = raw.imgdata.other.shutter;
    out->aperture = raw.imgdata.other.aperture;
    out->focal_length = raw.imgdata.other.focal_len;
    out->timestamp = (long long)raw.imgdata.other.timestamp;
    return 0;
}

} // namespace

extern "C" void lightmill_libraw_as_shot_camera(const float daylight[4], const float cam_mul[4], int colors, float out[4]) {
    for (int k = 0; k < 4; k++) out[k] = k < colors ? daylight[k] / cam_mul[k] : 0;
}

extern "C" int lightmill_libraw_decode_file(const char *path, int half_size, lightmill_raw_image *out) {
    std::memset(out, 0, sizeof *out);
    auto raw = std::make_unique<Decoder>();
    ExifReader exif;
    exif.watch(*raw);
    return decode_into(*raw, exif, raw->open_file(path), half_size, out);
}

extern "C" int lightmill_libraw_decode_buffer(const void *data, size_t size, int half_size, lightmill_raw_image *out) {
    std::memset(out, 0, sizeof *out);
    auto raw = std::make_unique<Decoder>();
    ExifReader exif;
    exif.watch(*raw);
    return decode_into(*raw, exif, raw->open_buffer(data, size), half_size, out);
}

extern "C" void lightmill_libraw_free(lightmill_raw_image *img) {
    std::free(img->pixels);
    img->pixels = nullptr;
}

extern "C" const char *lightmill_libraw_version(void) { return LibRaw::version(); }

namespace {

// Reads what LibRaw decided about the camera's colours, which it keeps to itself.
struct ColourProbe : LibRaw {
    bool noColourMatrix() const { return libraw_internal_data.internal_output_params.raw_color != 0; }
};

} // namespace

extern "C" int lightmill_libraw_develop_reference(const char *path, int half_size, lightmill_libraw_reference *out) {
    std::memset(out, 0, sizeof *out);
    auto raw = std::make_unique<ColourProbe>();
    auto failed = [out](const char *what, int code) {
        std::snprintf(out->error, sizeof out->error, "%s: %s", what, libraw_strerror(code));
        return code ? code : -1;
    };
    int rc = raw->open_file(path);
    if (rc != LIBRAW_SUCCESS) return failed("open", rc);
    copy_string(out->make, sizeof out->make, raw->imgdata.idata.make);
    copy_string(out->model, sizeof out->model, raw->imgdata.idata.model);
    out->dng_version = raw->imgdata.idata.dng_version;
    out->no_colour_matrix = raw->noColourMatrix() ? 1 : 0;
    raw->imgdata.params.use_camera_wb = 1;
    raw->imgdata.params.half_size = half_size ? 1 : 0;
    if ((rc = raw->unpack()) != LIBRAW_SUCCESS) return failed("unpack", rc);
    if ((rc = raw->dcraw_process()) != LIBRAW_SUCCESS) return failed("process", rc);
    int err = 0;
    libraw_processed_image_t *img = raw->dcraw_make_mem_image(&err);
    if (!img) return failed("image", err);
    std::unique_ptr<libraw_processed_image_t, void (*)(libraw_processed_image_t *)> guard(img, LibRaw::dcraw_clear_mem);
    if (img->type != LIBRAW_IMAGE_BITMAP || img->bits != 8 || (img->colors != 3 && img->colors != 1)) {
        std::snprintf(out->error, sizeof out->error, "unexpected image layout");
        return -1;
    }
    const size_t n = size_t(img->width) * img->height;
    out->rgb = static_cast<unsigned char *>(std::malloc(n * 3));
    if (!out->rgb) return failed("memory", LIBRAW_UNSUFFICIENT_MEMORY);
    for (size_t i = 0; i < n; i++)
        for (int k = 0; k < 3; k++) out->rgb[3 * i + k] = img->data[img->colors * i + (img->colors == 3 ? k : 0)];
    out->width = img->width;
    out->height = img->height;
    return 0;
}

extern "C" void lightmill_libraw_reference_free(lightmill_libraw_reference *ref) {
    std::free(ref->rgb);
    ref->rgb = nullptr;
}

extern "C" int lightmill_libraw_identify(const char *path, lightmill_libraw_identity *out) {
    std::memset(out, 0, sizeof *out);
    auto raw = std::make_unique<Decoder>();
    ExifReader exif;
    exif.watch(*raw);
    int rc = raw->open_file(path);
    if (rc != LIBRAW_SUCCESS) {
        std::snprintf(out->error, sizeof out->error, "open: %s", libraw_strerror(rc));
        return rc;
    }
    out->full_width = raw->imgdata.sizes.width;
    out->full_height = raw->imgdata.sizes.height;
    out->flip = raw->imgdata.sizes.flip;
    out->exposure_bias = exif.exposure_bias;
    out->has_exposure_bias = exif.exposure_bias_found ? 1 : 0;
    copy_string(out->exif_make, sizeof out->exif_make, exif.make);
    copy_string(out->exif_model, sizeof out->exif_model, exif.model);
    copy_string(out->date_time_original, sizeof out->date_time_original, exif.date_time_original);
    copy_lens_name(*raw, exif, out->lens, sizeof out->lens);
    copy_string(out->make, sizeof out->make, raw->imgdata.idata.make);
    copy_string(out->model, sizeof out->model, raw->imgdata.idata.model);
    libraw_decoder_info_t info{};
    if (raw->get_decoder_info(&info) == LIBRAW_SUCCESS && info.decoder_name)
        copy_string(out->decoder, sizeof out->decoder, info.decoder_name);
    out->filters = raw->imgdata.idata.filters;
    out->colors = raw->imgdata.idata.colors;
    out->dng_version = raw->imgdata.idata.dng_version;
    return 0;
}

extern "C" const char **lightmill_libraw_camera_list(int *count) {
    *count = LibRaw::cameraCount();
    return LibRaw::cameraList();
}
