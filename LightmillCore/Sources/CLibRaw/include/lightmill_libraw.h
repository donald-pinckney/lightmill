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
    /// takes it to Lightmill's raw stage (Rec.2020, 1.0 = the first channel to saturate).
    /// Highlight reconstruction happens between the two (in Swift).
    ///
    /// When 0 (other sensors): already linear Rec.2020 with 1.0 = white, highlights
    /// clipped.
    float *pixels;
    int camera_space;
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

/// The cameras LibRaw lists as supported ("Canon EOS R5", …), and how many.
const char **lightmill_libraw_camera_list(int *count);

#ifdef __cplusplus
}
#endif

#endif
