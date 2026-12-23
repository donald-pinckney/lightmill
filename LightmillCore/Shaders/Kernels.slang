// Lightmill's GPU kernels. One source for both backends: `build.sh` compiles each entry point
// to SPIR-V (Vulkan) and to Metal Shading Language.
//
// Conventions, relied on by LightmillGPU's Swift side:
// - Every kernel runs on a 16×16 threadgroup over a width × height grid.
// - Buffers are entry-point parameters, bound in declaration order: Vulkan set 0,
//   bindings 0, 1, 2…; Metal buffer indices 0, 1, 2….
// - The last buffer is always `p`, a float array of parameters. p[0] = width, p[1] = height.
//   (A plain float array has the same layout in std430 and Metal, unlike a struct.)
// - Images are float4 per pixel (linear Rec.2020 RGB + alpha), like ImageBuffer.
//
// Each kernel mirrors a CPU reference implementation in LightmillCore, and tests compare them.

#define KERNEL [shader("compute")] [numthreads(16, 16, 1)]

bool outside(uint3 id, StructuredBuffer<float> p, out uint i)
{
    uint w = uint(p[0]), h = uint(p[1]);
    i = id.y * w + id.x;
    return id.x >= w || id.y >= h;
}

// ---------------------------------------------------------------------------------------
// Utility

/// dst = src
KERNEL void copy4(uint3 id : SV_DispatchThreadID,
                  uniform RWStructuredBuffer<float4> src,
                  uniform RWStructuredBuffer<float4> dst,
                  uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    dst[i] = src[i];
}

/// image = before + (image − before) · mask · opacity. Without a mask (masked = 0) any
/// buffer can stand in for it.                         p: w, h, opacity, masked
KERNEL void mix4(uint3 id : SV_DispatchThreadID,
                 uniform RWStructuredBuffer<float4> image,
                 uniform RWStructuredBuffer<float4> before,
                 uniform RWStructuredBuffer<float> mask,
                 uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 b = before[i];
    float4 change = image[i] - b;
    if (p[3] != 0.0) change *= clamp(mask[i], 0.0, 1.0);
    image[i] = b + change * p[2];
}

/// dst = under + (mix − under) · mask · opacity, where the mix is of a branch, `over`, and the
/// picture under it (MixModule.Mode). `dst` can be either. Without a mask (masked = 0) any
/// buffer can stand in for it.                         p: w, h, opacity, masked, mode
KERNEL void mix_over(uint3 id : SV_DispatchThreadID,
                     uniform RWStructuredBuffer<float4> dst,
                     uniform RWStructuredBuffer<float4> under,
                     uniform RWStructuredBuffer<float4> over,
                     uniform RWStructuredBuffer<float> mask,
                     uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 u = under[i], o = over[i], full = o;
    if (p[4] == 1.0) full = float4(u.xyz + o.xyz, u.w);
    if (p[4] == 2.0) full = float4(u.xyz * o.xyz, u.w);
    if (p[4] == 3.0) {
        float3 a = clamp(u.xyz, 0.0, 1.0), b = clamp(o.xyz, 0.0, 1.0);
        full = float4(a + b - a * b, u.w);
    }
    float amount = p[2];
    if (p[3] != 0.0) amount *= clamp(mask[i], 0.0, 1.0);
    dst[i] = u + (full - u) * amount;
}

// ---------------------------------------------------------------------------------------
// Exposure                                                        p: w, h, black, scale

KERNEL void exposure(uint3 id : SV_DispatchThreadID,
                     uniform RWStructuredBuffer<float4> image,
                     uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 v = image[i];
    image[i] = float4((v.xyz - p[2]) * p[3], v.w);
}

// ---------------------------------------------------------------------------------------
// 3×3 colour matrix, optionally followed by a weighted grey (monochrome).
//                                       p: w, h, m00 m01 m02 m10 … m22, mono, g0, g1, g2

KERNEL void matrix3(uint3 id : SV_DispatchThreadID,
                    uniform RWStructuredBuffer<float4> image,
                    uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 v = image[i];
    float3 c = v.xyz;
    float3 o = float3(p[2] * c.x + p[3] * c.y + p[4] * c.z,
                      p[5] * c.x + p[6] * c.y + p[7] * c.z,
                      p[8] * c.x + p[9] * c.y + p[10] * c.z);
    if (p[11] != 0.0)
        o = float3(dot(float3(p[12], p[13], p[14]), o));
    image[i] = float4(o, v.w);
}

// ---------------------------------------------------------------------------------------
// Sigmoid tone mapping                         p: w, h, white, black, n, k, m, mode, keep
// mode 0 = per channel with hue preservation `keep` (0…1), 1 = RGB ratio.

// darktable's sigmoid as measured (see SigmoidModule.Curve): y = W·((x+f)^n/((x+f)^n+k))^m,
// evaluated as W·(1 + exp(ln k − n·ln(x+f)))^(−m) so high contrasts can't overflow.
float sigmoidCurve(float x, StructuredBuffer<float> p)
{
    float white = p[2], fog = p[3], n = p[4], logK = p[5], m = p[6];
    float t = logK - n * log(max(max(x, 0.0) + fog, 1e-30));
    return white * pow(1.0 / (1.0 + exp(min(t, 80.0))), m);
}

KERNEL void sigmoid(uint3 id : SV_DispatchThreadID,
                    uniform RWStructuredBuffer<float4> image,
                    uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 px = image[i];
    float3 v = max(px.xyz, float3(0.0));

    if (p[7] != 0.0) {
        float norm = max(v.x, max(v.y, v.z));
        float3 o = norm > 1e-9 ? v * (sigmoidCurve(norm, p) / norm) : float3(sigmoidCurve(0.0, p));
        image[i] = float4(o, px.w);
        return;
    }

    float3 o = float3(sigmoidCurve(v.x, p), sigmoidCurve(v.y, p), sigmoidCurve(v.z, p));
    float keep = p[8];
    if (keep > 0.0) {
        // Put the middle channel back at its original relative position.
        int hi = 0, lo = 0;
        for (int c = 1; c < 3; c++) {
            if (v[c] > v[hi]) hi = c;
            if (v[c] < v[lo]) lo = c;
        }
        float span = v[hi] - v[lo];
        if (hi != lo && span > 1e-9) {
            int mid = 3 - hi - lo;
            float t = (v[mid] - v[lo]) / span;
            o[mid] = lerp(o[mid], o[lo] + t * (o[hi] - o[lo]), keep);
        }
    }
    image[i] = float4(o, px.w);
}

// ---------------------------------------------------------------------------------------
// Tone equalizer
//
// mask:   log2 luminance per pixel (float)
// pair:   two floats per pixel, reused for (p, p²) → (mean p, mean p²) → (a, b) → (mean a, mean b)
//
// Sequence per guided-filter iteration:
//   box_h, box_v on pair  → teq_ab  → box_h, box_v on pair → teq_refine
// then teq_apply.

/// p: w, h, method, boost (linear), contrast (linear)
KERNEL void teq_mask(uint3 id : SV_DispatchThreadID,
                     uniform RWStructuredBuffer<float4> image,
                     uniform RWStructuredBuffer<float> mask,
                     uniform RWStructuredBuffer<float2> pair,
                     uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float3 c = max(image[i].xyz, float3(0.0));
    int method = int(p[2]);
    float lum;
    switch (method) {
    case 0: lum = (c.x + c.y + c.z) / 3.0; break;
    case 1: lum = (max(c.x, max(c.y, c.z)) + min(c.x, min(c.y, c.z))) / 2.0; break;
    case 2: lum = max(c.x, max(c.y, c.z)); break;
    case 3: lum = c.x + c.y + c.z; break;
    case 5: {
        float3 c2 = c * c;
        float den = c2.x + c2.y + c2.z;
        lum = den > 0.0 ? dot(c2, c) / den : 0.0;
        break;
    }
    case 6: lum = pow(c.x * c.y * c.z, 1.0 / 3.0); break;
    default: lum = sqrt(dot(c, c)); break;  // the Euclidean norm as is (darktable's)
    }
    lum = max(lum * p[3], 1e-6);
    float q = log2(lum / 0.1845) * p[4] + log2(0.1845);
    mask[i] = q;
    pair[i] = float2(q, q * q);
}

/// Horizontal box mean over [x−r, x+r], clamped to the image.        p: w, h, r
KERNEL void box_h(uint3 id : SV_DispatchThreadID,
                  uniform RWStructuredBuffer<float2> src,
                  uniform RWStructuredBuffer<float2> dst,
                  uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int w = int(p[0]), r = int(p[2]);
    int x = int(id.x);
    int lo = max(0, x - r), hi = min(w - 1, x + r);
    uint row = id.y * uint(w);
    float2 acc = float2(0.0);
    for (int k = lo; k <= hi; k++) acc += src[row + uint(k)];
    dst[i] = acc / float(hi - lo + 1);
}

/// Vertical box mean over [y−r, y+r], clamped to the image.          p: w, h, r
KERNEL void box_v(uint3 id : SV_DispatchThreadID,
                  uniform RWStructuredBuffer<float2> src,
                  uniform RWStructuredBuffer<float2> dst,
                  uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int w = int(p[0]), h = int(p[1]), r = int(p[2]);
    int y = int(id.y);
    int lo = max(0, y - r), hi = min(h - 1, y + r);
    float2 acc = float2(0.0);
    for (int k = lo; k <= hi; k++) acc += src[uint(k) * uint(w) + id.x];
    dst[i] = acc / float(hi - lo + 1);
}

/// (mean p, mean p²) → guided-filter coefficients (a, b).            p: w, h, eps
KERNEL void teq_ab(uint3 id : SV_DispatchThreadID,
                   uniform RWStructuredBuffer<float2> pair,
                   uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float2 m = pair[i];
    float variance = max(m.y - m.x * m.x, 0.0);
    float a = variance / (variance + p[2]);
    pair[i] = float2(a, m.x * (1.0 - a));
}

/// mask = mean a · mask + mean b; pair = (mask, mask²) for the next iteration.   p: w, h
KERNEL void teq_refine(uint3 id : SV_DispatchThreadID,
                       uniform RWStructuredBuffer<float> mask,
                       uniform RWStructuredBuffer<float2> pair,
                       uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float2 ab = pair[i];
    float q = ab.x * mask[i] + ab.y;
    mask[i] = q;
    pair[i] = float2(q, q * q);
}

/// image *= 2^curve(mask), curve = Σ wᵢ · exp(−(e − cᵢ)² / 2σ²), cᵢ = i − 8, or between the ends
/// of one of n lines, offset + slope · mask.
///             p: w, h, sigma, w0 … w8, n, then for each line from, to, offset, slope
KERNEL void teq_apply(uint3 id : SV_DispatchThreadID,
                      uniform RWStructuredBuffer<float4> image,
                      uniform RWStructuredBuffer<float> mask,
                      uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float e = clamp(mask[i], -8.0, 0.0);
    float sigma = p[2];
    float kk = -1.0 / (2.0 * sigma * sigma);
    float sum = 0.0;
    for (int c = 0; c < 9; c++) {
        float d = e - (float(c) - 8.0);
        sum += p[3 + c] * exp(d * d * kk);
    }
    float m = mask[i];
    for (int l = 0; l < int(p[12]); l++) {
        int o = 13 + 4 * l;
        if (m > p[o] && m < p[o + 1]) sum = p[o + 2] + p[o + 3] * m;
    }
    float4 v = image[i];
    image[i] = float4(v.xyz * exp2(sum), v.w);
}

// ---------------------------------------------------------------------------------------
// Color balance (Color Grading). Mirrors ColorBalanceRGBModule.process; see
// ColorBalanceRGBModule+GPU.swift for the parameter layout, built by `gpuParams`.

float3 mul3(StructuredBuffer<float> p, int o, float3 v)
{
    return float3(p[o] * v.x + p[o + 1] * v.y + p[o + 2] * v.z,
                  p[o + 3] * v.x + p[o + 4] * v.y + p[o + 5] * v.z,
                  p[o + 6] * v.x + p[o + 7] * v.y + p[o + 8] * v.z);
}

float3 p3(StructuredBuffer<float> p, int o) { return float3(p[o], p[o + 1], p[o + 2]); }

float signedCbrt(float v) { return v < 0.0 ? -pow(-v, 1.0 / 3.0) : pow(v, 1.0 / 3.0); }

// Parameter offsets.
static const int CB_TO_XYZ = 2, CB_FROM_XYZ = 11, CB_OK_M1 = 20, CB_OK_M2 = 29, CB_OK_M1_INV = 38, CB_OK_M2_INV = 47;
static const int CB_LUM = 56, CB_WHITE = 59, CB_SHADOWS_W = 60, CB_HIGHLIGHTS_W = 61;
static const int CB_BRILLIANCE = 62;      // global, shadows, midtones, highlights
static const int CB_OFFSET = 66;          // luminance, then tint xyz
static const int CB_LIFT = 70, CB_GAIN = 74, CB_POWER = 78;
static const int CB_FLAGS = 82;           // brilliance on, power on, contrast on, lab on, hue on
static const int CB_CONTRAST = 87, CB_GREY = 88, CB_COS = 89, CB_SIN = 90;
static const int CB_CHROMA = 91;          // global, shadows, midtones, highlights
static const int CB_VIBRANCE = 95;
static const int CB_SATURATION = 96;      // global, shadows, midtones, highlights

KERNEL void colorbalance(uint3 id : SV_DispatchThreadID,
                         uniform RWStructuredBuffer<float4> image,
                         uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 px = image[i];
    float3 rgb = px.xyz;
    float white = p[CB_WHITE];

    // Tonal weights (shadows, midtones, highlights).
    float y0 = dot(p3(p, CB_LUM), rgb);
    float u = clamp(pow(max(y0, 0.0) / white, 1.0 / 2.4), 0.0, 1.0);
    float ws = pow(1.0 - u, 2.0 * max(p[CB_SHADOWS_W], 0.01));
    float wh = pow(u, 2.0 * max(p[CB_HIGHLIGHTS_W], 0.01));
    float3 w = float3(ws, max(0.0, 1.0 - ws - wh), wh);

    if (p[CB_FLAGS] != 0.0) {
        float b = 1.0 + p[CB_BRILLIANCE] + dot(float3(p[CB_BRILLIANCE + 1], p[CB_BRILLIANCE + 2], p[CB_BRILLIANCE + 3]), w);
        rgb *= max(b, 0.0);
    }

    rgb += 0.0185 * (float3(p[CB_OFFSET]) + p3(p, CB_OFFSET + 1));
    rgb += 0.1845 * w.x * (float3(p[CB_LIFT]) + p3(p, CB_LIFT + 1));
    rgb *= float3(1.0) + w.z * (float3(p[CB_GAIN]) + p3(p, CB_GAIN + 1));
    if (p[CB_FLAGS + 1] != 0.0) {
        float3 gamma = float3(1.0 + p[CB_POWER]) + p3(p, CB_POWER + 1);
        for (int c = 0; c < 3; c++)
            if (rgb[c] > 0.0) rgb[c] = white * pow(rgb[c] / white, 1.0 / max(gamma[c], 0.05));
    }

    if (p[CB_FLAGS + 2] != 0.0) {
        float y = dot(p3(p, CB_LUM), rgb);
        float grey = p[CB_GREY];
        if (y > 1e-6) rgb *= grey * pow(y / grey, 1.0 + p[CB_CONTRAST]) / y;
    }

    if (p[CB_FLAGS + 3] != 0.0) {
        float3 lms = mul3(p, CB_OK_M1, mul3(p, CB_TO_XYZ, rgb));
        float3 lab = mul3(p, CB_OK_M2, float3(signedCbrt(lms.x), signedCbrt(lms.y), signedCbrt(lms.z)));
        float a = lab.y, bb = lab.z;
        if (p[CB_FLAGS + 4] != 0.0) {
            float cs = p[CB_COS], sn = p[CB_SIN];
            float a2 = a * cs - bb * sn;
            bb = a * sn + bb * cs;
            a = a2;
        }
        float c = sqrt(a * a + bb * bb);
        if (c > 1e-6) {
            float gainC = 1.0 + p[CB_CHROMA] + dot(float3(p[CB_CHROMA + 1], p[CB_CHROMA + 2], p[CB_CHROMA + 3]), w);
            gainC *= 1.0 + p[CB_VIBRANCE] * max(0.0, 1.0 - c / 0.2);
            float sat = p[CB_SATURATION] + dot(float3(p[CB_SATURATION + 1], p[CB_SATURATION + 2], p[CB_SATURATION + 3]), w);
            gainC *= 1.0 + sat;
            lab.x *= max(0.2, 1.0 - 0.5 * sat * c / (c + 0.05));
            float newC = max(c * gainC, 0.0);
            a *= newC / c;
            bb *= newC / c;
        }
        lab.y = a; lab.z = bb;
        float3 l = mul3(p, CB_OK_M2_INV, lab);
        rgb = mul3(p, CB_FROM_XYZ, mul3(p, CB_OK_M1_INV, l * l * l));
    }
    image[i] = float4(rgb, px.w);
}

// ---------------------------------------------------------------------------------------
// Display output

float srgbEncode(float v)
{
    return v <= 0.0031308 ? 12.92 * max(v, 0.0) : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
}

/// The preview's last step, so only 4 bytes a pixel come back from the GPU: Rec.2020 →
/// the display space, out-of-gamut colours pulled toward their luminance, clipped, sRGB
/// transfer, packed RGBA8 (R in the low byte). Mirrors OutputEncoder.rgba8.
///                                             p: w, h, matrix (9, row-major), luminance (3)
KERNEL void encode8(uint3 id : SV_DispatchThreadID,
                    uniform RWStructuredBuffer<float4> image,
                    uniform RWStructuredBuffer<uint> encoded,
                    uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float3 c = image[i].xyz;
    float3 v = float3(p[2] * c.x + p[3] * c.y + p[4] * c.z,
                      p[5] * c.x + p[6] * c.y + p[7] * c.z,
                      p[8] * c.x + p[9] * c.y + p[10] * c.z);
    float y = max(p[11] * v.x + p[12] * v.y + p[13] * v.z, 0.0);
    float lo = min(v.x, min(v.y, v.z));
    if (lo < 0.0) {
        float t = y / max(y - lo, 1e-9);
        v = float3(y) + (v - float3(y)) * t;
    }
    v = clamp(v, float3(0.0), float3(1.0));
    uint r = uint(srgbEncode(v.x) * 255.0 + 0.5);
    uint g = uint(srgbEncode(v.y) * 255.0 + 0.5);
    uint b = uint(srgbEncode(v.z) * 255.0 + 0.5);
    encoded[i] = r | (g << 8) | (b << 16) | (255u << 24);
}

// ---------------------------------------------------------------------------------------
// The fast local Laplacian filter, on one channel, for Local Contrast (lc_*) and Highlights &
// Shadows (hs_*). Mirrors LocalLaplacian and the two modules (LightmillCore). Pyramid levels
// are single-channel buffers of their own sizes; p[0], p[1] are always the size of the level
// the kernel writes.
//
// The picture is remapped once for each reference value. The remapped pictures aren't stored,
// only their pyramids from level 1 on: all in one buffer per level, a plane for each
// reference, one after the other.
//
// Sequence: lc_lightness or hs_brightness; pyr_down per level (the guide pyramid);
// lc_remap_down or hs_remap_down makes level 1 of every plane, and pyr_down each level after
// it; lc_details or hs_details, then lap_details per level; pyr_up from the coarsest level
// down (collapse); lc_apply or hs_apply.

static const float LC_TAPS[5] = { 1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0 };

float lcLightness(float y)
{
    return y > 216.0 / 24389.0 ? 1.16 * pow(y, 1.0 / 3.0) - 0.16 : y * (24389.0 / 27.0) / 100.0;
}

float lcLuminance(float l)
{
    return l > 0.08 ? pow((l + 0.16) / 1.16, 3.0) : l * 100.0 * 27.0 / 24389.0;
}

/// The 2× expansion of a plane of a coarse level at fine pixel (x, y): each coarse sample at
/// fine position 2j weighs 2·tap(x − 2j) in each direction (edges clamped).
float expand(RWStructuredBuffer<float> coarse, int cw, int ch, int plane, int x, int y)
{
    float v = 0.0;
    for (int jy = (y - 1) >> 1; 2 * jy <= y + 2; jy++) {
        if (2 * jy < y - 2) continue;
        float wy = 2.0 * LC_TAPS[2 * jy - y + 2];
        int cy = plane * ch + clamp(jy, 0, ch - 1);
        for (int jx = (x - 1) >> 1; 2 * jx <= x + 2; jx++) {
            if (2 * jx < x - 2) continue;
            float wx = 2.0 * LC_TAPS[2 * jx - x + 2];
            v += wy * wx * coarse[uint(cy * cw + clamp(jx, 0, cw - 1))];
        }
    }
    return v;
}

/// L = CIE L* / 100 of the pixel's luminance.                      p: w, h, lum r, g, b
KERNEL void lc_lightness(uint3 id : SV_DispatchThreadID,
                         uniform RWStructuredBuffer<float4> image,
                         uniform RWStructuredBuffer<float> lightness,
                         uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float3 c = image[i].xyz;
    lightness[i] = lcLightness(max(p[2] * c.x + p[3] * c.y + p[4] * c.z, 0.0));
}

/// dst = the 5×5 binomial blur of src (sw × sh) at every other pixel, plane by plane.
///                                                      p: w, h · planes, sw, sh, planes
KERNEL void pyr_down(uint3 id : SV_DispatchThreadID,
                     uniform RWStructuredBuffer<float> src,
                     uniform RWStructuredBuffer<float> dst,
                     uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int sw = int(p[2]), sh = int(p[3]), h = int(p[1]) / int(p[4]), plane = int(id.y) / h;
    int x = int(id.x) * 2, y = (int(id.y) - plane * h) * 2;
    float v = 0.0;
    for (int ty = -2; ty <= 2; ty++) {
        int sy = plane * sh + clamp(y + ty, 0, sh - 1);
        float row = 0.0;
        for (int tx = -2; tx <= 2; tx++) row += LC_TAPS[tx + 2] * src[uint(sy * sw + clamp(x + tx, 0, sw - 1))];
        v += LC_TAPS[ty + 2] * row;
    }
    dst[i] = v;
}

/// dst = base + expand(coarse) (cw × ch): one step of collapsing a pyramid.  p: w, h, cw, ch
KERNEL void pyr_up(uint3 id : SV_DispatchThreadID,
                   uniform RWStructuredBuffer<float> coarse,
                   uniform RWStructuredBuffer<float> base,
                   uniform RWStructuredBuffer<float> dst,
                   uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    dst[i] = base[i] + expand(coarse, int(p[2]), int(p[3]), 0, int(id.x), int(id.y));
}

/// The weights of the two references nearest to a guide's value: `s` and the one after it.
/// `t` is the value's place among the references, from 0.
void nearestReferences(float t, int references, out int s, out float2 weights)
{
    s = clamp(int(t), 0, references - 2);
    weights = float2(max(0.0, 1.0 - abs(t - float(s))), max(0.0, 1.0 - abs(t - float(s + 1))));
}

/// A level's coefficients: at each pixel, the Laplacian of the pictures remapped around the two
/// references nearest to the guide. The references go from `from` to `to`, `perUnit` for each
/// 1, and their planes start at `first`.
///                                p: w, h, cw, ch, first, references, from, to, perUnit
KERNEL void lap_details(uint3 id : SV_DispatchThreadID,
                        uniform RWStructuredBuffer<float> guide,
                        uniform RWStructuredBuffer<float> fine,
                        uniform RWStructuredBuffer<float> coarse,
                        uniform RWStructuredBuffer<float> details,
                        uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int s; float2 weights;
    nearestReferences((clamp(guide[i], p[6], p[7]) - p[6]) * p[8], int(p[5]), s, weights);
    float v = 0.0;
    for (int k = 0; k < 2; k++) {
        int plane = int(p[4]) + s + k;
        if (weights[k] > 0.0) {
            v += weights[k] * (fine[uint(plane) * uint(p[0]) * uint(p[1]) + i]
                               - expand(coarse, int(p[2]), int(p[3]), plane, int(id.x), int(id.y)));
        }
    }
    details[i] = v;
}

/// change = what the filter did to a level: after − before.                    p: w, h
KERNEL void lap_change(uint3 id : SV_DispatchThreadID,
                       uniform RWStructuredBuffer<float> before,
                       uniform RWStructuredBuffer<float> after,
                       uniform RWStructuredBuffer<float> change,
                       uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    change[i] = after[i] - before[i];
}

/// The coarsest level of a piece's pyramid: dst = guide + the change of a small copy of the
/// photo (cw × ch) at the same place (Plane.add).
///                                  p: w, h, cw, ch, step x, first x, step y, first y
KERNEL void lap_coarsest(uint3 id : SV_DispatchThreadID,
                         uniform RWStructuredBuffer<float> guide,
                         uniform RWStructuredBuffer<float> change,
                         uniform RWStructuredBuffer<float> dst,
                         uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int cw = int(p[2]), ch = int(p[3]);
    float2 at = float2(float(id.x) * p[4] + p[5], float(id.y) * p[6] + p[7]);
    int2 k = int2(floor(at));
    float4 wx = cubicWeights(at.x - float(k.x)), wy = cubicWeights(at.y - float(k.y));
    float v = 0.0;
    for (int j = 0; j < 4; j++) {
        int row = clamp(k.y + j - 1, 0, ch - 1) * cw;
        for (int n = 0; n < 4; n++) v += wy[j] * wx[n] * change[uint(row + clamp(k.x + n - 1, 0, cw - 1))];
    }
    dst[i] = guide[i] + v;
}

/// Lightness remapped around g: differences up to about sigma × gain.
float lcRemap(float x, float g, float gain, float sigma)
{
    float d = x - g;
    return g + d * (1.0 + (gain - 1.0) * exp(-d * d / (2.0 * sigma * sigma)));
}

/// Level 1 of src (sw × sh) remapped around each reference, a plane for each.
///                         p: w, h, sw, sh, references, from, to, perUnit, gain, sigma
KERNEL void lc_remap_down(uint3 id : SV_DispatchThreadID,
                          uniform RWStructuredBuffer<float> src,
                          uniform RWStructuredBuffer<float> planes,
                          uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int sw = int(p[2]), sh = int(p[3]);
    int x = int(id.x) * 2, y = int(id.y) * 2;
    float near[25];
    for (int k = 0; k < 25; k++) near[k] = src[uint(clamp(y + k / 5 - 2, 0, sh - 1) * sw + clamp(x + k % 5 - 2, 0, sw - 1))];
    for (int s = 0; s < int(p[4]); s++) {
        float g = p[5] + float(s) / p[7], v = 0.0;
        for (int ty = 0; ty < 5; ty++) {
            float row = 0.0;
            for (int tx = 0; tx < 5; tx++) row += LC_TAPS[tx] * lcRemap(near[ty * 5 + tx], g, p[8], p[9]);
            v += LC_TAPS[ty] * row;
        }
        planes[uint(s) * uint(p[0]) * uint(p[1]) + i] = v;
    }
}

/// Level 0's coefficients, as lap_details makes the others'.
///                         p: w, h, cw, ch, references, from, to, perUnit, gain, sigma
KERNEL void lc_details(uint3 id : SV_DispatchThreadID,
                       uniform RWStructuredBuffer<float> guide,
                       uniform RWStructuredBuffer<float> coarse,
                       uniform RWStructuredBuffer<float> details,
                       uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int s; float2 weights;
    nearestReferences((clamp(guide[i], p[5], p[6]) - p[5]) * p[7], int(p[4]), s, weights);
    float v = 0.0;
    for (int k = 0; k < 2; k++) {
        if (weights[k] > 0.0) {
            v += weights[k] * (lcRemap(guide[i], p[5] + float(s + k) / p[7], p[8], p[9])
                               - expand(coarse, int(p[2]), int(p[3]), s + k, int(id.x), int(id.y)));
        }
    }
    details[i] = v;
}

/// image ·= Y(after) / Y(before), lightness in, lightness out.           p: w, h
KERNEL void lc_apply(uint3 id : SV_DispatchThreadID,
                     uniform RWStructuredBuffer<float4> image,
                     uniform RWStructuredBuffer<float> before,
                     uniform RWStructuredBuffer<float> after,
                     uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float y0 = lcLuminance(before[i]);
    if (y0 <= 1e-6) return;
    float k = lcLuminance(max(after[i], 0.0)) / y0;
    float4 c = image[i];
    image[i] = float4(c.xyz * k, c.w);
}

/// EV from middle gray of the pixel's luminance.       p: w, h, lum r, g, b, gray, darkest
KERNEL void hs_brightness(uint3 id : SV_DispatchThreadID,
                          uniform RWStructuredBuffer<float4> image,
                          uniform RWStructuredBuffer<float> brightness,
                          uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float3 c = image[i].xyz;
    brightness[i] = log2(max(p[2] * c.x + p[3] * c.y + p[4] * c.z, p[6]) / p[5]);
}

/// The curve, a table from −end to end. It rises by 1 beyond it.
float hsCurve(RWStructuredBuffer<float> curve, float x, float end, float perEV)
{
    float inside = clamp(x, -end, end), t = (inside + end) * perEV;
    uint k = min(uint(t), uint(2.0 * end * perEV) - 1);
    return lerp(curve[k], curve[k + 1], t - float(k)) + (x - inside);
}

/// How the picture is remapped around a reference brightness (`Remap`): differences up to
/// `kept` stay as they are, and larger ones follow the curve, with `above` or `below` added.
/// The first is the curve itself: middle gray, with nothing kept.
struct Reference { float brightness, kept, center, above, below; };

/// Plane by plane from p[10] on. Read it once: p in the inner loop makes the pass twice as slow.
Reference hsReference(StructuredBuffer<float> p, int plane)
{
    int at = 10 + 5 * plane;
    return { p[at], p[at + 1], p[at + 2], p[at + 3], p[at + 4] };
}

/// x remapped; the curve's value there is `curved`.
float hsRemap(Reference r, float x, float curved)
{
    float d = x - r.brightness;
    return abs(d) <= r.kept ? r.center + d : curved + (d > 0.0 ? r.above : r.below);
}

/// Level 1 of src (sw × sh) through the curve, in plane 0, and remapped around each reference,
/// in the planes after it.
///                    p: w, h, sw, sh, references, from, to, perUnit, end, perEV, references…
KERNEL void hs_remap_down(uint3 id : SV_DispatchThreadID,
                          uniform RWStructuredBuffer<float> src,
                          uniform RWStructuredBuffer<float> planes,
                          uniform RWStructuredBuffer<float> curve,
                          uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int sw = int(p[2]), sh = int(p[3]);
    int x = int(id.x) * 2, y = int(id.y) * 2;
    float near[25], curved[25];
    for (int k = 0; k < 25; k++) {
        near[k] = src[uint(clamp(y + k / 5 - 2, 0, sh - 1) * sw + clamp(x + k % 5 - 2, 0, sw - 1))];
        curved[k] = hsCurve(curve, near[k], p[8], p[9]);
    }
    for (int plane = 0; plane <= int(p[4]); plane++) {
        Reference r = hsReference(p, plane);
        float v = 0.0;
        for (int ty = 0; ty < 5; ty++) {
            float row = 0.0;
            for (int tx = 0; tx < 5; tx++) row += LC_TAPS[tx] * hsRemap(r, near[ty * 5 + tx], curved[ty * 5 + tx]);
            v += LC_TAPS[ty] * row;
        }
        planes[uint(plane) * uint(p[0]) * uint(p[1]) + i] = v;
    }
}

/// Level 0's coefficients, as lap_details makes the others'.
///                    p: w, h, cw, ch, references, from, to, perUnit, end, perEV, references…
KERNEL void hs_details(uint3 id : SV_DispatchThreadID,
                       uniform RWStructuredBuffer<float> guide,
                       uniform RWStructuredBuffer<float> coarse,
                       uniform RWStructuredBuffer<float> details,
                       uniform RWStructuredBuffer<float> curve,
                       uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int s; float2 weights;
    float x = guide[i], curved = hsCurve(curve, x, p[8], p[9]);
    nearestReferences((clamp(x, p[5], p[6]) - p[5]) * p[7], int(p[4]), s, weights);
    float v = 0.0;
    for (int k = 0; k < 2; k++) {
        if (weights[k] > 0.0) {
            v += weights[k] * (hsRemap(hsReference(p, 1 + s + k), x, curved)
                               - expand(coarse, int(p[2]), int(p[3]), 1 + s + k, int(id.x), int(id.y)));
        }
    }
    details[i] = v;
}

/// image ·= 2^(after − before), both in EV.                              p: w, h
KERNEL void hs_apply(uint3 id : SV_DispatchThreadID,
                     uniform RWStructuredBuffer<float4> image,
                     uniform RWStructuredBuffer<float> before,
                     uniform RWStructuredBuffer<float> after,
                     uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 c = image[i];
    image[i] = float4(c.xyz * exp2(after[i] - before[i]), c.w);
}

// ---------------------------------------------------------------------------------------
// Sharpening: an unsharp mask on lightness (SharpenModule). L = CIE L* / 100 from
// lc_lightness; gauss_h then gauss_v blur it (taps exp(−k²/2σ²) over |k| ≤ r, normalised,
// edges clamped); sharpen_apply scales each pixel's RGB by the sharpened lightness.

float gaussTap(int k, float sigma) { return exp(-float(k * k) / (2.0 * sigma * sigma)); }

/// Horizontal Gaussian.                                              p: w, h, r, sigma
KERNEL void gauss_h(uint3 id : SV_DispatchThreadID,
                    uniform RWStructuredBuffer<float> src,
                    uniform RWStructuredBuffer<float> dst,
                    uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int w = int(p[0]), r = int(p[2]);
    float sigma = p[3];
    int x = int(id.x);
    uint row = id.y * uint(w);
    float acc = 0.0, norm = 0.0;
    for (int k = -r; k <= r; k++) {
        float t = gaussTap(k, sigma);
        acc += t * src[row + uint(clamp(x + k, 0, w - 1))];
        norm += t;
    }
    dst[i] = acc / norm;
}

/// Vertical Gaussian.                                                p: w, h, r, sigma
KERNEL void gauss_v(uint3 id : SV_DispatchThreadID,
                    uniform RWStructuredBuffer<float> src,
                    uniform RWStructuredBuffer<float> dst,
                    uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int w = int(p[0]), h = int(p[1]), r = int(p[2]);
    float sigma = p[3];
    int y = int(id.y);
    float acc = 0.0, norm = 0.0;
    for (int k = -r; k <= r; k++) {
        float t = gaussTap(k, sigma);
        acc += t * src[uint(clamp(y + k, 0, h - 1)) * uint(w) + id.x];
        norm += t;
    }
    dst[i] = acc / norm;
}

/// L' = L + amount · sign(d) · max(|d| − threshold, 0), d = L − blurred; RGB scaled by
/// the luminance ratio.                              p: w, h, amount, threshold (L*/100)
KERNEL void sharpen_apply(uint3 id : SV_DispatchThreadID,
                          uniform RWStructuredBuffer<float4> image,
                          uniform RWStructuredBuffer<float> lightness,
                          uniform RWStructuredBuffer<float> blurred,
                          uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float l = lightness[i];
    float d = l - blurred[i];
    float excess = abs(d) - p[3];
    if (excess <= 0.0) return;
    float s = l + p[2] * (d > 0.0 ? excess : -excess);
    float before = lcLuminance(l);
    if (before <= 1e-6) return;
    float k = lcLuminance(max(s, 0.0)) / before;
    float4 c = image[i];
    image[i] = float4(c.xyz * k, c.w);
}

// ---------------------------------------------------------------------------------------
// Denoise (DenoiseModule): à trous wavelet shrinkage in Y, U/g, V/g, g the brightness, with
// its noise removed where it's mostly noise. Two passes over the levels: the first, from dn_forward, removes
// brightness's noise; dn_relative makes g of it, divides colour by it and starts the
// accumulator again (keeping g for the way back) for the second. Per level, dn_atrous_h
// then dn_atrous_v blur with the B3 kernel, taps `step` apart, and dn_shrink adds the
// garrote-shrunk detail (fine − coarse) to the accumulator; dn_finish turns coarse +
// accumulated detail back into RGB. Without colour's noise there's only one pass, from
// dn_forward, and g is 1.

static const float DN_TAPS[5] = { 1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0 };

/// How far a pixel's own brightness can be trusted, 0…1: a smooth step from `lo` to `hi` σ
/// of its noise, σ² = a·y + b.
float dnTrust(float y, float a, float b, float lo, float hi)
{
    float x = clamp((y / sqrt(a * y + b) - lo) / (hi - lo), 0.0, 1.0);
    return x * x * (3.0 - 2.0 * x);
}

/// c = (Y, U, V, 0) of image; acc = (0, 0, 0, 1).                             p: w, h
KERNEL void dn_forward(uint3 id : SV_DispatchThreadID,
                       uniform RWStructuredBuffer<float4> image,
                       uniform RWStructuredBuffer<float4> c,
                       uniform RWStructuredBuffer<float4> acc,
                       uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float3 v = image[i].xyz;
    c[i] = float4((v.x + v.y + v.z) / 3.0, (v.x - v.z) / 2.0, (v.x + v.z) / 2.0 - v.y, 0.0);
    acc[i] = float4(0.0, 0.0, 0.0, 1.0);
}

/// From the first pass's coarse + acc, g = Y with its noise removed, giving way to Y itself
/// between `lo` and `hi` σ of its noise (σ² = a·g + b), at least `floor`: then
/// c = (Y, U/g, V/g, 0) of image; acc = (0, 0, 0, g).     p: w, h, floor, a, b, lo, hi
KERNEL void dn_relative(uint3 id : SV_DispatchThreadID,
                        uniform RWStructuredBuffer<float4> image,
                        uniform RWStructuredBuffer<float4> c,
                        uniform RWStructuredBuffer<float4> acc,
                        uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float3 v = image[i].xyz;
    float Y = (v.x + v.y + v.z) / 3.0, g = max(c[i].x + acc[i].x, p[2]);
    g = max(g + dnTrust(g, p[3], p[4], p[5], p[6]) * (Y - g), p[2]);
    c[i] = float4(Y, (v.x - v.z) / 2.0 / g, ((v.x + v.z) / 2.0 - v.y) / g, 0.0);
    acc[i] = float4(0.0, 0.0, 0.0, g);
}

/// Horizontal B3 blur, taps `step` apart, edges clamped.                 p: w, h, step
KERNEL void dn_atrous_h(uint3 id : SV_DispatchThreadID,
                        uniform RWStructuredBuffer<float4> src,
                        uniform RWStructuredBuffer<float4> dst,
                        uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int w = int(p[0]), step = int(p[2]);
    uint row = id.y * uint(w);
    float4 a = float4(0.0);
    for (int k = -2; k <= 2; k++) a += DN_TAPS[k + 2] * src[row + uint(clamp(int(id.x) + k * step, 0, w - 1))];
    dst[i] = a;
}

/// Vertical B3 blur, taps `step` apart, edges clamped.                   p: w, h, step
KERNEL void dn_atrous_v(uint3 id : SV_DispatchThreadID,
                        uniform RWStructuredBuffer<float4> src,
                        uniform RWStructuredBuffer<float4> dst,
                        uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int w = int(p[0]), h = int(p[1]), step = int(p[2]);
    float4 a = float4(0.0);
    for (int k = -2; k <= 2; k++) a += DN_TAPS[k + 2] * src[uint(clamp(int(id.y) + k * step, 0, h - 1)) * uint(w) + id.x];
    dst[i] = a;
}

/// acc.xyz += d·max(0, 1 − T²/d²) per channel, d = fine − coarse, T² = k²·(a·μ + b), μ
/// the coarse Y; for colour over y², y = max(μ, floor), and up to boost² times that where
/// y is mostly noise (dnTrust).
///                    p: w, h, a (3), b (3), k (3), floor, brightness a, b, lo, hi, boost
KERNEL void dn_shrink(uint3 id : SV_DispatchThreadID,
                      uniform RWStructuredBuffer<float4> fine,
                      uniform RWStructuredBuffer<float4> coarse,
                      uniform RWStructuredBuffer<float4> acc,
                      uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 f = fine[i], c = coarse[i];
    float mu = max(c.x, 0.0);
    float3 d = f.xyz - c.xyz;
    float3 a = float3(p[2], p[3], p[4]), b = float3(p[5], p[6], p[7]), k = float3(p[8], p[9], p[10]);
    float y = max(mu, p[11]);
    float more = p[16] + (1.0 - p[16]) * dnTrust(y, p[12], p[13], p[14], p[15]);
    float colour = more * more / (y * y);
    float3 t2 = k * k * (a * mu + b) * float3(1.0, colour, colour);
    float3 d2 = d * d;
    float3 kept = float3(d2.x > t2.x ? d.x * (1.0 - t2.x / d2.x) : 0.0,
                         d2.y > t2.y ? d.y * (1.0 - t2.y / d2.y) : 0.0,
                         d2.z > t2.z ? d.z * (1.0 - t2.z / d2.z) : 0.0);
    acc[i] = acc[i] + float4(kept, 0.0);
}

/// image.rgb = RGB of coarse + acc, colour times acc's g; alpha kept.         p: w, h
KERNEL void dn_finish(uint3 id : SV_DispatchThreadID,
                      uniform RWStructuredBuffer<float4> image,
                      uniform RWStructuredBuffer<float4> coarse,
                      uniform RWStructuredBuffer<float4> acc,
                      uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 a = acc[i], s = coarse[i] + a;
    float y = s.x, u = s.y * a.w, v = s.z * a.w;
    image[i] = float4(y + v / 3.0 + u, y - 2.0 * v / 3.0, y + v / 3.0 - u, image[i].w);
}

// ---------------------------------------------------------------------------------------
// Color Mixer (ColorEqualizerModule): per-hue saturation, hue and brightness in Oklab.
// lut holds three curves of p[2] entries over 0…360° of Oklab hue: chroma gain, hue shift
// (degrees), brightness (log2).
//                    p: w, h, lut size, entries per degree, threshold, to LMS (9), from LMS (9), M2 (9), M2⁻¹ (9)
static const int CE_TO_LMS = 5, CE_FROM_LMS = 14, CE_M2 = 23, CE_M2_INV = 32;

KERNEL void ceq_apply(uint3 id : SV_DispatchThreadID,
                      uniform RWStructuredBuffer<float4> image,
                      uniform RWStructuredBuffer<float> lut,
                      uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float4 px = image[i];
    float3 lms = mul3(p, CE_TO_LMS, px.xyz);
    float3 lab = mul3(p, CE_M2, float3(signedCbrt(lms.x), signedCbrt(lms.y), signedCbrt(lms.z)));
    float c = sqrt(lab.y * lab.y + lab.z * lab.z);
    if (c <= 1e-6) return;
    float threshold = p[4];
    float w = 1.0;
    if (threshold > 0.0) {
        float x = min(c / (0.15 * threshold), 1.0);
        w = x * x * (3.0 - 2.0 * x);
    }
    if (w <= 0.0) return;
    float h = atan2(lab.z, lab.y) * 180.0 / 3.14159265358979;
    if (h < 0.0) h += 360.0;
    int n = int(p[2]);
    float xf = h * p[3];
    int i0 = clamp(int(xf), 0, n - 1);
    float f = xf - float(i0);
    int i1 = (i0 + 1) % n;
    float gainL = lut[i0] + (lut[i1] - lut[i0]) * f;
    float shift = lut[n + i0] + (lut[n + i1] - lut[n + i0]) * f;
    float logB = lut[2 * n + i0] + (lut[2 * n + i1] - lut[2 * n + i0]) * f;
    float gain = 1.0 + (gainL - 1.0) * w;
    float newHue = (h + shift * w) * 3.14159265358979 / 180.0;
    float stops = logB * min(11.2 * c / max(lab.x, 0.05), 3.0) * w;
    float k = exp2(stops / 3.0);
    float newC = max(c * gain, 0.0) * k;
    float3 lab2 = float3(lab.x * k, newC * cos(newHue), newC * sin(newHue));
    float3 l = mul3(p, CE_M2_INV, lab2);
    image[i] = float4(mul3(p, CE_FROM_LMS, l * l * l), px.w);
}

// ---------------------------------------------------------------------------------------
// Geometry: from one image into another, whose sizes can differ (p's w and h are dst's).

/// Whole pixels moved (PixelMove): dst(x, y) = src(origin + x · right + y · down).
///                     p: w, h, src width, origin x, y, right x, y, down x, y
KERNEL void move4(uint3 id : SV_DispatchThreadID,
                  uniform RWStructuredBuffer<float4> src,
                  uniform RWStructuredBuffer<float4> dst,
                  uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int x = int(id.x), y = int(id.y);
    int sx = int(p[3]) + x * int(p[5]) + y * int(p[7]);
    int sy = int(p[4]) + x * int(p[6]) + y * int(p[8]);
    dst[i] = src[sy * int(p[2]) + sx];
}

/// Catmull–Rom weights for a fractional offset (ImageBuffer.cubicWeights).
float4 cubicWeights(float t)
{
    float t2 = t * t, t3 = t2 * t;
    return float4(-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1.0, -1.5 * t3 + 2.0 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2);
}

/// Whether k + t is at most `edge` past the image. Not a number, for a mask that isn't there,
/// isn't inside.
bool isInside(int2 k, float2 t, int w, int h, float edge)
{
    return float(k.x) + t.x > -edge && float(k.y) + t.y > -edge
        && float(k.x - (w - 1)) + t.x < edge && float(k.y - (h - 1)) + t.y < edge;
}

/// src at `at` + `offset` (ImageBuffer.sampleBicubic): bicubic, kept within the four
/// nearest pixels' range, and 0 more than `edge` past the image. Of a picture (N = 4) or of
/// a mask (N = 1).
vector<float, N> sampleBicubic<let N : int>(RWStructuredBuffer<vector<float, N>> src, int w, int h, float edge, int2 at, float2 offset)
{
    float2 whole = floor(offset);
    float2 t = offset - whole;
    int2 k = at + int2(whole);
    if (!isInside(k, t, w, h, edge)) return vector<float, N>(0.0);
    float4 wx = cubicWeights(t.x), wy = cubicWeights(t.y);
    vector<float, N> acc = 0.0, lo = 0.0, hi = 0.0;
    for (int j = 0; j < 4; j++) {
        int row = clamp(k.y - 1 + j, 0, h - 1) * w;
        for (int i = 0; i < 4; i++) {
            vector<float, N> v = src[row + clamp(k.x - 1 + i, 0, w - 1)];
            acc += wx[i] * wy[j] * v;
            if ((i == 1 || i == 2) && (j == 1 || j == 2)) {
                bool first = i == 1 && j == 1;
                lo = first ? v : min(lo, v);
                hi = first ? v : max(hi, v);
            }
        }
    }
    return min(max(acc, lo), hi);
}

/// The src pixel nearest to `at` + `offset`, and 0 more than `edge` past the image.
float4 nearest(RWStructuredBuffer<float4> src, int w, int h, float edge, int2 at, float2 offset)
{
    float2 whole = floor(offset), t = offset - whole;
    int2 k = at + int2(whole);
    if (!isInside(k, t, w, h, edge)) return float4(0.0);
    k = clamp(k + int2(t + 0.5), int2(0, 0), int2(w - 1, h - 1));
    return src[uint(k.y * w + k.x)];
}

/// What the grid (WarpGrid) says for a pixel: how far away green comes from (x, y) and the
/// gain, and if they `split`, how far from green red (x, y) and blue (z, w) come from.
void lookUp(RWStructuredBuffer<float4> grid, int2 at, int spacing, int columns, bool split, out float4 green, out float4 others)
{
    int2 cell = at / spacing;
    float4 wx = cubicWeights(float(at.x - cell.x * spacing) / float(spacing));
    float4 wy = cubicWeights(float(at.y - cell.y * spacing) / float(spacing));
    green = float4(0.0); others = float4(0.0);
    for (int b = 0; b < 4; b++) {
        for (int a = 0; a < 4; a++) {
            int node = 2 * ((cell.y + b) * columns + cell.x + a);
            float k = wx[a] * wy[b];
            green += k * grid[node];
            if (split) others += k * grid[node + 1];
        }
    }
}

/// Every dst pixel looked up in src, where the grid (WarpGrid) says, times its gain.
///                     p: w, h, src width, src height, grid spacing, grid columns, edge,
///                        whether red and blue come from elsewhere than green,
///                        whether each is the nearest src pixel (ImageBuffer.warpedToNearest)
KERNEL void warp(uint3 id : SV_DispatchThreadID,
                 uniform RWStructuredBuffer<float4> src,
                 uniform RWStructuredBuffer<float4> grid,
                 uniform RWStructuredBuffer<float4> dst,
                 uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int w = int(p[2]), h = int(p[3]);
    int2 at = int2(int(id.x), int(id.y));
    bool split = p[7] != 0.0;
    float4 green, others;
    lookUp(grid, at, int(p[4]), int(p[5]), split, green, others);
    float4 v;
    if (p[8] == 0.0) {
        v = sampleBicubic(src, w, h, p[6], at, green.xy);
        if (split) {
            v.x = sampleBicubic(src, w, h, p[6], at, green.xy + others.xy).x;
            v.z = sampleBicubic(src, w, h, p[6], at, green.xy + others.zw).z;
        }
    } else {
        v = nearest(src, w, h, p[6], at, green.xy);
        if (split) {
            v.x = nearest(src, w, h, p[6], at, green.xy + others.xy).x;
            v.z = nearest(src, w, h, p[6], at, green.xy + others.zw).z;
        }
    }
    dst[i] = float4(v.xyz * green.z, v.w);
}

/// The same for a mask, which has one number a pixel, and no gain or colors.
///                     p: w, h, src width, src height, grid spacing, grid columns, edge
KERNEL void warp_mask(uint3 id : SV_DispatchThreadID,
                      uniform RWStructuredBuffer<float1> src,
                      uniform RWStructuredBuffer<float4> grid,
                      uniform RWStructuredBuffer<float1> dst,
                      uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    int2 at = int2(int(id.x), int(id.y));
    float4 from, unused;
    lookUp(grid, at, int(p[4]), int(p[5]), false, from, unused);
    dst[i] = sampleBicubic(src, int(p[2]), int(p[3]), p[6], at, from.xy);
}

/// A mask that's drawn (DrawnMask), one number a pixel. With a grid (WarpGrid) the gradient is on
/// the picture that says pixels come from; if its spacing is 0 any buffer can stand in for it.
///                     p: w, h, origin x, y, right x, y, down x, y, softness, whether radial,
///                        whether inverted, opacity, grid spacing, grid columns
KERNEL void gradient(uint3 id : SV_DispatchThreadID,
                     uniform RWStructuredBuffer<float> mask,
                     uniform RWStructuredBuffer<float4> grid,
                     uniform StructuredBuffer<float> p)
{
    uint i; if (outside(id, p, i)) return;
    float2 at = float2(float(id.x), float(id.y));
    if (p[12] != 0.0) {
        float4 from, unused;
        lookUp(grid, int2(int(id.x), int(id.y)), int(p[12]), int(p[13]), false, from, unused);
        at += from.xy;
    }
    float2 place = float2(p[2], p[3]) + float2(p[4], p[5]) * at.x + float2(p[6], p[7]) * at.y;
    float distance = p[9] != 0.0 ? sqrt(place.x * place.x + place.y * place.y) : place.x;
    float t = clamp((1.0 - distance) / p[8], 0.0, 1.0), value = t * t * (3.0 - 2.0 * t);
    if (p[10] != 0.0) value = 1.0 - value;
    mask[i] = value * p[11];
}
