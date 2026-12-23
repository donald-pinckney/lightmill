// Lightmill's C interface to LibRaw: decode a raw file into Lightmill's raw-stage output.
#ifndef LIGHTMILL_LIBRAW_H
#define LIGHTMILL_LIBRAW_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    /// Size of `pixels` (after half-size decoding, before orientation).
    int width, height;
    /// Size of the full decode, for scaling.
    int full_width, full_height;
    /// RGBA floats, linear, camera-reference white balance (D65 renders neutral). Free
    /// with lightmill_libraw_free.
    ///
    /// When `camera_space` is 1 (three-colour sensors): the camera's own RGB, unclipped,
    /// where channel c saturates at `clip[c]`; `camera_to_rec2020` times `exposure`
    /// takes it to Lightmill's raw stage (Rec.2020, 1.0 = the first channel to saturate,
    /// times a DNG's baseline exposure). Highlight reconstruction happens between the two
    /// (in Swift). Noise below black is kept as negative values, so a dark area averages
    /// to what the sensor recorded.
    ///
    /// A monochrome sensor's one channel is all three, with an identity matrix.
    ///
    /// When 0 (other sensors): already linear Rec.2020 with 1.0 = white, highlights
    /// clipped; `exposure` (a DNG's baseline exposure, else 1) still to be applied.
    float *pixels;
    int camera_space;
    /// The sensor has no color filters.
    int monochrome;
    float clip[3];
    float camera_to_rec2020[3][3];
    float exposure;
    /// LibRaw's orientation code (0 none, 3 = 180°, 5 = 90° CCW, 6 = 90° CW, …).
    int flip;
    /// The camera's as-shot white, as linear sRGB in the same (camera-reference) space;
    /// valid when has_as_shot is 1.
    float as_shot_srgb[3];
    int has_as_shot;
    /// How far the camera underexposed to protect highlights (EV): Canon's Auto Lighting
    /// Optimizer, Fujifilm's dynamic range setting. 0 when off or unknown.
    float highlight_preservation;
    /// The exposure compensation the camera recorded (EXIF ExposureBiasValue), in EV; 0
    /// when the file has none.
    float exposure_bias;
    char make[64], model[64], lens[128];
    float iso, shutter, aperture, focal_length;
    long long timestamp;
    /// Set when decoding fails.
    char error[256];
} lightmill_raw_image;

/// Decodes a raw file. Returns 0 on success; on failure, `out->error` says why.
/// `half_size` decodes at half resolution, much faster (for previews and proxies).
int lightmill_libraw_decode_file(const char *path, int half_size, lightmill_raw_image *out);

/// The same, from a file already in memory.
int lightmill_libraw_decode_buffer(const void *data, size_t size, int half_size, lightmill_raw_image *out);

void lightmill_libraw_free(lightmill_raw_image *img);

/// The camera's as-shot white in camera-reference camera RGB (before the colour matrix),
/// for the first `colors` of the sensor's colours (3, or 4 for CMYG): from the daylight
/// multipliers (LibRaw's `pre_mul` as the file was read, before processing changes it)
/// and the camera's `cam_mul`. Camera-reference pixels are balanced by daylight; a
/// neutral under the shooting light is balanced by cam_mul, so it comes out
/// daylight/cam_mul. The same for every kind of raw, including those the camera already
/// balanced (Sony's YCbCr raws, Nikon's sRAW), whose pixels LibRaw brings to daylight.
void lightmill_libraw_as_shot_camera(const float daylight[4], const float cam_mul[4], int colors, float out[4]);

/// LibRaw's version string.
const char *lightmill_libraw_version(void);

/// LibRaw's own development of a raw, for checking a camera: the camera's white balance,
/// LibRaw's colour matrix for the camera, sRGB, LibRaw's automatic brightness, rotated
/// upright. Lightmill never shows this; comparing it with Lightmill's render and the
/// camera's JPEG tells whether a problem is LibRaw's or Lightmill's.
typedef struct {
    int width, height;
    /// 8-bit sRGB, 3 bytes a pixel. Free with lightmill_libraw_reference_free.
    unsigned char *rgb;
    /// 1 when LibRaw has no colour matrix for the camera (it then leaves the camera's
    /// own RGB unconverted, so colours are wrong).
    int no_colour_matrix;
    /// The file's DNG version, 0 when it isn't a DNG.
    unsigned dng_version;
    char make[64], model[64];
    char error[256];
} lightmill_libraw_reference;

/// Returns 0 on success; on failure, `out->error` says why.
int lightmill_libraw_develop_reference(const char *path, int half_size, lightmill_libraw_reference *out);

void lightmill_libraw_reference_free(lightmill_libraw_reference *ref);

/// What LibRaw makes of a raw from its headers alone, without decoding it: the camera, and
/// how it would decode the file. Fast (no pixels are read), so import can ask it of every
/// raw. A camera's raw sizes and compressions differ in `decoder` and `filters`, so a
/// broken mode can be told from the camera's working ones.
typedef struct {
    /// LibRaw's names for the camera ("Sony", "ILCE-7M4").
    char make[64], model[64];
    /// LibRaw's decoder for the file ("sony_ljpeg_load_raw").
    char decoder[64];
    /// The colour filter pattern (0 when the file holds full-colour pixels, not a mosaic).
    unsigned filters;
    /// Colours per pixel the sensor records (1 monochrome, 3, or 4 for CMYG and RGBE).
    int colors;
    /// The file's DNG version, 0 when it isn't a DNG.
    unsigned dng_version;
    /// Size of a full decode, as `lightmill_raw_image.full_width` and `full_height`.
    int full_width, full_height;
    /// LibRaw's orientation code, as `lightmill_raw_image.flip`.
    int flip;
    /// As `lightmill_raw_image.exposure_bias`; `has_exposure_bias` is 1 when the file
    /// records one (0 EV included).
    float exposure_bias;
    int has_exposure_bias;
    /// The EXIF's own Make and Model, as the file spells them ("NIKON CORPORATION");
    /// `make` and `model` above are LibRaw's normalized names. Empty when absent.
    char exif_make[64], exif_model[64];
    /// EXIF DateTimeOriginal as written ("2025:01:12 15:04:05"), wall-clock time; empty
    /// when absent.
    char date_time_original[32];
    /// The lens: its name in the EXIF or maker notes, else its focal lengths and
    /// apertures ("18-140mm f/3.5-5.6"); empty when the file says neither. The same as
    /// `lightmill_raw_image.lens`.
    char lens[128];
    char error[256];
} lightmill_libraw_identity;

/// Returns 0 on success; on failure (LibRaw can't open the file), `out->error` says why.
int lightmill_libraw_identify(const char *path, lightmill_libraw_identity *out);

/// The cameras LibRaw lists as supported ("Canon EOS R5", …), and how many.
const char **lightmill_libraw_camera_list(int *count);

#ifdef __cplusplus
}
#endif

#endif
