import Foundation

/// How noisy an image is: for each wavelet level (finest first) and each channel of
/// `DenoiseModule`'s opponent space (Y, U, V), the noise variance as a line in the local
/// brightness μ: σ² = a·μ + b. Shot noise grows with the light (a); read noise doesn't (b).
/// This is the Poisson–Gaussian model of Foi et al., "Practical Poissonian-Gaussian noise
/// modeling and fitting for single-image raw-data" (IEEE TIP 2008), fitted per level so
/// noise that demosaicing has spread over neighbouring pixels is measured where it is.
///
/// Measured once, on the decoded photo at `scale` (1: full size), and carried to smaller
/// renders by `at(scale:)`: measuring a small preview instead would take fine texture for
/// noise, since shrinking a photo leaves its texture and averages its noise away.
public struct NoiseProfile: Sendable, Equatable, Codable {
    public var a: [SIMD3<Float>]
    public var b: [SIMD3<Float>]
    /// The render scale the levels were measured at.
    public var scale: Float

    public init(a: [SIMD3<Float>], b: [SIMD3<Float>], scale: Float = 1) {
        self.a = a
        self.b = b
        self.scale = scale
    }

    /// σ² of `channel` at `level` where the local brightness is `mu`.
    public func variance(level: Int, channel: Int, mu: Float) -> Float {
        a[level][channel] * max(mu, 0) + b[level][channel]
    }

    /// The profile with what can't be sensor noise taken out. A photo's texture (city
    /// lights, rock, fur) measured as noise makes denoise wipe that texture out: colour
    /// denoise smeared the lights' colour into red outlines and a colour cast
    /// (IMG_4056, 2026-12-10). Texture gives itself away by breaking two rules noise keeps:
    ///
    /// - **Across channels**, noise keeps fixed proportions, set by the sensor and the
    ///   demosaicing; texture is usually in one channel. Each channel is capped by the
    ///   others: U at 1.1× V, V at 1.6× U, Y at 5× the larger of the two. Measured on
    ///   clean raws (Canon R50, ISO 100–6400): U is 0.80–0.87× V, V 1.15–1.25× U, and Y
    ///   2.4–4× V (more than independent channels give: demosaicing correlates them).
    /// - **Across levels**, noise thins out at coarser scales; texture doesn't. The second
    ///   level holds at most 1.2× the finest's (demosaicing spreads noise over two pixels,
    ///   so it can hold about as much; measured 0.14–1.05×), and every level after that
    ///   at most half the one before (measured 0.22–0.4×).
    ///
    /// Caps apply at two brightnesses, dark (0.01) and white (1), and a level's line is
    /// redrawn through the capped values, so it stays under the caps between them. When
    /// a cap is wrong it errs towards denoising less.
    public func plausible() -> NoiseProfile {
        let lo: Float = 0.01, hi: Float = 1
        func v(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ mu: Float) -> SIMD3<Float> { a * mu + b }
        func line(_ vLo: SIMD3<Float>, _ vHi: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
            let slope = pointwiseMax((vHi - vLo) / (hi - lo), .zero)
            return (slope, pointwiseMax(vLo - slope * lo, SIMD3(repeating: 1e-12)))
        }
        func acrossChannels(_ x: SIMD3<Float>) -> SIMD3<Float> {
            let u = min(x.y, 1.1 * x.z), vv = min(x.z, 1.6 * x.y)
            return SIMD3(min(x.x, 5 * max(u, vv)), u, vv)
        }
        var a = self.a, b = self.b
        // Redrawn only where a cap applies, so a plausible profile comes back unchanged.
        func cap(_ j: Int, _ capLo: SIMD3<Float>, _ capHi: SIMD3<Float>) {
            let vLo = v(a[j], b[j], lo), vHi = v(a[j], b[j], hi)
            // A tolerance, so a line already drawn to a cap isn't redrawn for rounding.
            let over = (vLo .> capLo * 1.0001) .| (vHi .> capHi * 1.0001)
            if any(over) { (a[j], b[j]) = line(pointwiseMin(vLo, capLo), pointwiseMin(vHi, capHi)) }
        }
        for j in a.indices {
            cap(j, acrossChannels(v(a[j], b[j], lo)), acrossChannels(v(a[j], b[j], hi)))
            guard j > 0 else { continue }
            let r: Float = j == 1 ? 1.2 : 0.5
            cap(j, r * v(a[j - 1], b[j - 1], lo), r * v(a[j - 1], b[j - 1], hi))
        }
        return NoiseProfile(a: a, b: b, scale: scale)
    }

    /// The noise of the same photo shrunk to half size by area averaging (as Lightmill makes
    /// proxies and previews): the finest level keeps 0.15 of its own variance with twice
    /// the next level's folded into it; every other level is the next finer one's, a
    /// little up. Fitted to two cases: white noise (exact: a quarter of the variance) and
    /// an ISO 6400 raw measured at ½, ¼ and ⅛ size, whose demosaiced noise is spread over
    /// neighbouring pixels (about 12 % under: previews denoise a touch less, never more).
    /// Variances are linear in a and b, so both scale alike.
    public func halved() -> NoiseProfile {
        func fold(_ v: [SIMD3<Float>]) -> [SIMD3<Float>] {
            let n = v.count
            return (0..<n).map { j in
                if j == 0 { return 0.15 * v[0] + 2 * v[min(1, n - 1)] }
                // Past the coarsest level measured, a quarter of it (white noise's falloff).
                return 1.2 * (j + 1 < n ? v[j + 1] : 0.25 * v[n - 1])
            }
        }
        return NoiseProfile(a: fold(a), b: fold(b), scale: scale / 2)
    }

    /// The profile for a render at `target` scale: halved as often as it's smaller,
    /// blending between halvings for sizes in between. A render bigger than the
    /// measurement keeps the measurement.
    /// Profiles are made `plausible` first, including ones measured before that rule and
    /// stored in proxies.
    public func at(scale target: Float) -> NoiseProfile {
        let steps = log2(max(scale, 1e-6) / max(target, 1e-6))
        guard steps > 0.02 else { return plausible() }
        var p = plausible()
        for _ in 0..<Int(steps) { p = p.halved() }
        let f = steps - Float(Int(steps))
        guard f > 0.02 else { return NoiseProfile(a: p.a, b: p.b, scale: target) }
        let q = p.halved()
        func mix(_ x: [SIMD3<Float>], _ y: [SIMD3<Float>]) -> [SIMD3<Float>] { zip(x, y).map { $0 + ($1 - $0) * f } }
        return NoiseProfile(a: mix(p.a, q.a), b: mix(p.b, q.b), scale: target)
    }
}

/// Denoising: wavelet shrinkage in a brightness–colour space, with separate strengths for
/// luminance noise (grain) and colour noise (blotches), as most raw converters offer.
///
/// - The image is split into brightness and two colour-difference channels
///   (Y = (R+G+B)/3, U = (R−B)/2, V = (R+B)/2 − G). Colour is denoised relative to
///   brightness, as U/G and V/G (a pixel's colour, whatever its brightness). G is Y, or
///   Y with its noise removed where it's dark enough to be mostly noise (`brightness`):
///   noise Y shares with U and V moves their ratio's mean, which tinted near-black (#47).
///   Smoothing U and V themselves gave dark pixels the colour of bright neighbours at full
///   strength, which is a lot of colour for a dark pixel: in a dim forest with sunlit
///   leaves (Canon R50, ISO 6400) the shade turned yellow (b* +12, #20). Each is
///   decomposed by the
///   "à trous" B3-spline wavelet transform (Starck, Murtagh & Bijaoui, *Image Processing
///   and Data Analysis: The Multiscale Approach*, 1998): five levels of detail, each the
///   difference between successive blurs with the kernel [1 4 6 4 1]/16 dilated by 2^j.
/// - Each detail coefficient d is shrunk with the non-negative garrote (Breiman 1995;
///   Gao 1998, "Wavelet shrinkage denoising using the non-negative garrote"):
///   d' = d·max(0, 1 − T²/d²), T = k·σ, where σ is the noise expected there: the
///   image's own `NoiseProfile` at that level, channel and brightness (over the
///   brightness, for colour). Strong edges and texture pass almost untouched;
///   coefficients the size of the noise go.
/// - k is the strength, growing with the square of the setting (fine control where it's
///   gentle): up to 1.2 for luminance (less on coarse levels, which carry texture people
///   want to keep) and 5.6 for colour (blotchy colour noise is never wanted). At 0.5,
///   darktable's default, both remove what darktable 5.6's default removes, measured on
///   an ISO 6400 raw.
///
/// The noise is measured from the photo itself (`estimate`), not from a database of camera
/// profiles: the raw decoder measures the full-size decode and the profile travels with
/// the photo's proxy (`RenderContext.noise`), scaled to each render. Without one, the
/// module's input is measured.
///
/// Stored as darktable's `denoiseprofile` v12 (darktable 5.6), so edits round-trip:
/// luminance and colour are its wavelet curves for Y0 and U0V0 (flat; 0.5 is darktable's
/// default) and `strength` its overall strength. darktable's own algorithm and camera
/// profiles differ, so the two apps' results are alike, not identical.
public struct DenoiseModule: EditModule {
    public static let operation = "denoiseprofile"
    public static let version: Int32 = 12
    public static let displayName = localized("Denoise", comment: "A module (editing tool)")

    /// Luminance noise reduction, 0…1.
    public var luminance: Float = 0.5
    /// Colour noise reduction, 0…1.
    public var color: Float = 0.5
    /// darktable's overall strength ("noise level after equalization"), 1 by default.
    public var strength: Float = 1
    /// The rest of darktable's settings, kept so a sidecar gives back what was read.
    public var darktable = Fields()

    public static let levels = 5
    /// Colour is denoised as if no pixel were darker than this (1: white), however clean
    /// the photo, so U/G stays finite where the brightness is about 0.
    static let darkest: Float = 1e-4
    /// How much of the brightness's noise is removed before colour is divided by it, in
    /// multiples of its σ, as a threshold.
    public static let brightnessK: Float = 1.5
    /// Where colour is divided by a pixel's own brightness, in σ of that brightness's
    /// noise: not at all below the first, wholly above the second. Lower ones tint
    /// near-black again (#47); higher ones, or never, give fine detail its neighbours'
    /// colour at low ISO (Panasonic G100D at ISO 200).
    public static let trusted: ClosedRange<Float> = 3...5
    /// How much stronger colour's threshold is where brightness is mostly noise (below
    /// `trusted`): colour detail can't be told from noise there, and what's left of the
    /// noise shows as speckle against the dark.
    public static let darkBoost: Float = 2
    /// Strength at 1 for luminance and colour (multiples of the noise's σ).
    static let maxLuminanceK: Float = 1.2
    static let maxColorK: Float = 5.6

    public init() {}

    // MARK: darktable's settings

    /// `dt_iop_denoiseprofile_params_t` v12, minus the two curves Lightmill edits.
    public struct Fields: Sendable, Equatable {
        public var radius: Float = 1, nbhood: Float = 7, shadows: Float = 1, bias: Float = 0
        public var scattering: Float = 0, centralPixelWeight: Float = 0.1, overshooting: Float = 1
        /// The noise profile darktable uses; a[0] = −1 asks darktable to pick its own.
        public var a: [Float] = [-1, 0, 0], b: [Float] = [0, 0, 0]
        /// 0 non-local means, 1 wavelets, 3 / 4 their "auto" versions, 2 compute variance.
        public var mode: Int32 = 1
        /// The six per-frequency curves (all, R, G, B, Y0, U0V0), seven points each.
        public var x: [[Float]] = Array(repeating: (0..<7).map { Float($0) / 6 }, count: 6)
        public var y: [[Float]] = Array(repeating: Array(repeating: 0.5, count: 7), count: 6)
        public var wbAdaptiveAnscombe = true, fixAnscombeAndNLMeansNorm = true, useNewVST = true
        /// 0 RGB, 1 Y0U0V0.
        public var waveletColorMode: Int32 = 1
        public var compensateHighlightPreservation = false

        public init() {}
    }

    static let bands = 7
    static let channelY0 = 4, channelU0V0 = 5, channelAll = 0

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        var f = Fields()
        f.radius = try r.f32(); f.nbhood = try r.f32(); strength = try r.f32(); f.shadows = try r.f32()
        f.bias = try r.f32(); f.scattering = try r.f32(); f.centralPixelWeight = try r.f32(); f.overshooting = try r.f32()
        f.a = try r.floats(3); f.b = try r.floats(3)
        f.mode = try r.i32()
        f.x = try (0..<6).map { _ in try r.floats(Self.bands) }
        f.y = try (0..<6).map { _ in try r.floats(Self.bands) }
        f.wbAdaptiveAnscombe = try r.bool(); f.fixAnscombeAndNLMeansNorm = try r.bool(); f.useNewVST = try r.bool()
        f.waveletColorMode = try r.i32()
        f.compensateHighlightPreservation = try r.bool()
        try r.finish()
        darktable = f
        if f.mode == 0 || f.mode == 3 {
            // Non-local means has no per-channel curves: a moderate setting of both.
            luminance = 0.5; color = 0.5
        } else if f.waveletColorMode == 0 {
            luminance = Self.mean(f.y[Self.channelAll]); color = luminance
        } else {
            luminance = Self.mean(f.y[Self.channelY0]); color = Self.mean(f.y[Self.channelU0V0])
        }
    }

    static func mean(_ v: [Float]) -> Float { v.reduce(0, +) / Float(max(v.count, 1)) }

    public func darktableBlob() -> Data {
        var f = darktable
        // A curve darktable left alone keeps its shape; one Lightmill changed becomes flat.
        func curve(_ ch: Int, _ v: Float) {
            if abs(Self.mean(f.y[ch]) - v) > 1e-4 { f.y[ch] = Array(repeating: v, count: Self.bands) }
        }
        if f.mode == 1 || f.mode == 4, f.waveletColorMode == 1 {
            curve(Self.channelY0, luminance); curve(Self.channelU0V0, color)
        } else if f.mode == 1 || f.mode == 4 {
            curve(Self.channelAll, (luminance + color) / 2)
        }
        var w = BlobWriter()
        w.f32(f.radius); w.f32(f.nbhood); w.f32(strength); w.f32(f.shadows)
        w.f32(f.bias); w.f32(f.scattering); w.f32(f.centralPixelWeight); w.f32(f.overshooting)
        w.floats(f.a); w.floats(f.b)
        w.i32(f.mode)
        for row in f.x { w.floats(row) }
        for row in f.y { w.floats(row) }
        w.bool(f.wbAdaptiveAnscombe); w.bool(f.fixAnscombeAndNLMeansNorm); w.bool(f.useNewVST)
        w.i32(f.waveletColorMode)
        w.bool(f.compensateHighlightPreservation)
        return w.data
    }

    public var unsupportedFeatures: [String] {
        var out: [String] = []
        let f = darktable
        if f.mode == 0 || f.mode == 3 { out.append(localized("non-local means denoising (rendered with Lightmill's wavelets)", comment: "Part of a note about a darktable edit")) }
        else if f.mode == 2 { out.append(localized("denoise's variance mode", comment: "Part of a note about a darktable edit")) }
        else if f.waveletColorMode == 0 { out.append(localized("RGB wavelet denoising (rendered in Lightmill's brightness and color channels)", comment: "Part of a note about a darktable edit")) }
        let curves = f.waveletColorMode == 0 ? [Self.channelAll] : [Self.channelY0, Self.channelU0V0]
        if f.mode == 1 || f.mode == 4,
           curves.contains(where: { ch in f.y[ch].contains { abs($0 - f.y[ch][0]) > 1e-3 } }) {
            out.append(localized("denoise's per-frequency curves (averaged)", comment: "Part of a note about a darktable edit"))
        }
        return out
    }

    // MARK: Rendering

    public var isActive: Bool { (luminance > 0 || color > 0) && strength > 0 }

    /// Multiples of σ removed, for luminance at wavelet level `j` of a buffer at `scale`
    /// (level j there is level j + log2(1/scale) of the full-size photo), and for colour.
    public func thresholds(level j: Int, scale: Float) -> SIMD3<Float> {
        let s = min(max(strength, 0), 4)
        let fullLevel = Float(j) + log2(1 / max(scale, 1e-3))
        let lumaWeight = max(0.35, 1 - 0.15 * fullLevel)
        let kL = Self.maxLuminanceK * luminance * luminance * s * lumaWeight
        let kC = Self.maxColorK * color * color * s
        return SIMD3(kL, kC, kC)
    }

    /// The à trous transform's reach: 2·2^j for each level.
    public static var transformReach: Int { (0..<levels).reduce(0) { $0 + 2 << $1 } }

    /// Twice the transform's: colour within its reach is over a brightness that has its own.
    public func reach(longEdge: Float) -> Int { isActive ? 2 * Self.transformReach : 0 }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        guard isActive, image.width > 1, image.height > 1 else { return }
        let noise = (context.noise ?? Self.estimate(image, scale: context.scale)).at(scale: context.scale)
        let w = image.width, h = image.height, n = w * h
        // Y, U/g, V/g, with g the brightness colour is relative to, kept in acc's fourth
        // float for the way back.
        var c = Self.opponent(image.pixels)
        let floor = Self.brightnessFloor(noise)
        let g = Self.brightness(c, width: w, height: h, noise: noise)
        var acc = [Float](repeating: 0, count: n * 4)
        c.withUnsafeMutableBufferPointer { cp in
            acc.withUnsafeMutableBufferPointer { ap in
                Parallel.forChunks(count: n) { range in
                    for i in range {
                        cp[4 * i + 1] /= g[i]; cp[4 * i + 2] /= g[i]; ap[4 * i + 3] = g[i]
                    }
                }
            }
        }
        for j in 0..<Self.levels {
            let coarse = Self.atrous(c, width: w, height: h, step: 1 << j)
            Self.shrink(fine: c, coarse: coarse, into: &acc, noise: noise, level: j,
                        k: thresholds(level: j, scale: context.scale), floor: floor)
            c = coarse
        }
        image.pixels.withUnsafeMutableBufferPointer { px in
            c.withUnsafeBufferPointer { cp in
                acc.withUnsafeBufferPointer { ap in
                    Parallel.forChunks(count: n) { range in
                        for i in range {
                            let y = cp[4 * i] + ap[4 * i]
                            let u = (cp[4 * i + 1] + ap[4 * i + 1]) * ap[4 * i + 3], v = (cp[4 * i + 2] + ap[4 * i + 2]) * ap[4 * i + 3]
                            px[4 * i] = y + v / 3 + u
                            px[4 * i + 1] = y - 2 * v / 3
                            px[4 * i + 2] = y + v / 3 - u
                        }
                    }
                }
            }
        }
    }

    /// A pixel's whole brightness noise, over all levels: σ² = a·Y + b.
    public static func brightnessNoise(_ noise: NoiseProfile) -> (a: Float, b: Float) {
        (noise.a.reduce(0) { $0 + $1.x }, max(noise.b.reduce(0) { $0 + $1.x }, 1e-12))
    }

    /// How far a pixel's own brightness can be trusted at brightness `y`, 0…1: `trusted`,
    /// as a smooth step.
    @inline(__always) static func trust(_ y: Float, _ noise: (a: Float, b: Float)) -> Float {
        let t = (y / (noise.a * y + noise.b).squareRoot() - trusted.lowerBound) / (trusted.upperBound - trusted.lowerBound)
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// The least brightness colour is divided by: where brightness equals its own noise's σ
    /// (y² = a·y + b). Below that a pixel's brightness says nothing, and dividing by it
    /// blows colour noise up.
    public static func brightnessFloor(_ noise: NoiseProfile) -> Float {
        let (a, b) = brightnessNoise(noise)
        return max((a + (a * a + 4 * b).squareRoot()) / 2, darkest)
    }

    /// The brightness colour is denoised relative to, at least `brightnessFloor`. Where Y is
    /// well above its noise, Y itself, so fine detail keeps its own colour; where it isn't,
    /// Y with its noise removed (the same wavelets and shrinkage), which doesn't share the
    /// colour's noise. `trusted` says where one gives way to the other.
    static func brightness(_ opponent: [Float], width w: Int, height h: Int, noise: NoiseProfile) -> [Float] {
        let n = w * h, floor = brightnessFloor(noise), total = brightnessNoise(noise)
        var c = opponent
        var acc = [Float](repeating: 0, count: n * 4)
        for j in 0..<levels {
            let coarse = atrous(c, width: w, height: h, step: 1 << j)
            shrink(fine: c, coarse: coarse, into: &acc, noise: noise, level: j, k: SIMD3(brightnessK, 0, 0), floor: floor)
            c = coarse
        }
        var out = [Float](repeating: 0, count: n)
        out.withUnsafeMutableBufferPointer { o in
            opponent.withUnsafeBufferPointer { px in
                c.withUnsafeBufferPointer { cp in
                    acc.withUnsafeBufferPointer { ap in
                        Parallel.forChunks(count: n) { range in
                            for i in range {
                                let g = max(cp[4 * i] + ap[4 * i], floor)
                                o[i] = max(g + trust(g, total) * (px[4 * i] - g), floor)
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// RGB(A) → Y, U, V (and alpha 0), four floats a pixel.
    static func opponent(_ rgba: [Float]) -> [Float] {
        let n = rgba.count / 4
        var out = [Float](repeating: 0, count: rgba.count)
        rgba.withUnsafeBufferPointer { px in
            out.withUnsafeMutableBufferPointer { o in
                Parallel.forChunks(count: n) { range in
                    for i in range {
                        let r = px[4 * i], g = px[4 * i + 1], b = px[4 * i + 2]
                        o[4 * i] = (r + g + b) / 3
                        o[4 * i + 1] = (r - b) / 2
                        o[4 * i + 2] = (r + b) / 2 - g
                    }
                }
            }
        }
        return out
    }

    static let b3: [Float] = [1 / 16, 4 / 16, 6 / 16, 4 / 16, 1 / 16]

    /// One level of the à trous transform: the B3 blur with taps `step` apart, edges
    /// clamped; horizontal then vertical, as the GPU does.
    static func atrous(_ src: [Float], width w: Int, height h: Int, step: Int) -> [Float] {
        var tmp = [Float](repeating: 0, count: src.count)
        var out = [Float](repeating: 0, count: src.count)
        src.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                Parallel.forChunks(count: h, minChunk: 8) { rows in
                    for y in rows {
                        for x in 0..<w {
                            var acc = SIMD4<Float>(repeating: 0)
                            for k in -2...2 {
                                let sx = min(max(x + k * step, 0), w - 1)
                                let o = 4 * (y * w + sx)
                                acc += b3[k + 2] * SIMD4(s[o], s[o + 1], s[o + 2], s[o + 3])
                            }
                            let o = 4 * (y * w + x)
                            t[o] = acc.x; t[o + 1] = acc.y; t[o + 2] = acc.z; t[o + 3] = acc.w
                        }
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { t in
                Parallel.forChunks(count: h, minChunk: 8) { rows in
                    for y in rows {
                        for x in 0..<w {
                            var acc = SIMD4<Float>(repeating: 0)
                            for k in -2...2 {
                                let sy = min(max(y + k * step, 0), h - 1)
                                let o = 4 * (sy * w + x)
                                acc += b3[k + 2] * SIMD4(s[o], s[o + 1], s[o + 2], s[o + 3])
                            }
                            let o = 4 * (y * w + x)
                            t[o] = acc.x; t[o + 1] = acc.y; t[o + 2] = acc.z; t[o + 3] = acc.w
                        }
                    }
                }
            }
        }
        return out
    }

    /// acc += the garrote-shrunk detail (fine − coarse) of each channel. Colour is over a
    /// brightness of at least `floor`, so its noise is the profile's over that squared (in
    /// variance); its threshold grows to `darkBoost` times where brightness is mostly noise.
    static func shrink(fine: [Float], coarse: [Float], into acc: inout [Float], noise: NoiseProfile, level j: Int, k: SIMD3<Float>, floor: Float) {
        let n = fine.count / 4
        let a = noise.a[j], b = noise.b[j]
        let k2 = k * k
        let total = brightnessNoise(noise)
        fine.withUnsafeBufferPointer { f in
            coarse.withUnsafeBufferPointer { c in
                acc.withUnsafeMutableBufferPointer { o in
                    Parallel.forChunks(count: n) { range in
                        for i in range {
                            let mu = max(c[4 * i], 0), y = max(mu, floor)
                            let more = darkBoost + (1 - darkBoost) * trust(y, total), more2 = more * more
                            for ch in 0..<3 {
                                let d = f[4 * i + ch] - c[4 * i + ch]
                                let t2 = k2[ch] * (a[ch] * mu + b[ch]) * (ch == 0 ? 1 : more2 / (y * y))
                                let d2 = d * d
                                if d2 > t2 { o[4 * i + ch] += d * (1 - t2 / d2) }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Measuring the noise

    /// Measures `image`'s noise. Up to twelve tiles spread over the image are decomposed;
    /// at each level, coefficients are grouped by brightness into sixteen bins of equal
    /// count, each bin's σ is read from the 30th percentile of |d| (0.385σ for Gaussian
    /// noise; a low percentile, so edges and texture barely count), and a line σ² = a·μ + b
    /// is fitted through the bins by least squares.
    /// `scale`: the render scale of `image` (1: the full-size photo).
    public static func estimate(_ image: ImageBuffer, scale: Float = 1) -> NoiseProfile {
        let w = image.width, h = image.height
        let tile = min(256, w, h)
        let nx = w > tile ? 4 : 1, ny = h > tile ? 3 : 1
        // Per level: (μ, |d| per channel) samples.
        var samples = Array(repeating: [(Float, SIMD3<Float>)](), count: levels)
        for ty in 0..<ny {
            for tx in 0..<nx {
                let x0 = nx > 1 ? (w - tile) * tx / (nx - 1) : 0
                let y0 = ny > 1 ? (h - tile) * ty / (ny - 1) : 0
                var cut = [Float](repeating: 0, count: tile * tile * 4)
                image.pixels.withUnsafeBufferPointer { px in
                    for y in 0..<tile {
                        let src = 4 * ((y0 + y) * w + x0), dst = 4 * y * tile
                        for i in 0..<(4 * tile) { cut[dst + i] = px[src + i] }
                    }
                }
                var c = opponent(cut)
                for j in 0..<levels {
                    let coarse = atrous(c, width: tile, height: tile, step: 1 << j)
                    // Away from the tile's edges, where clamping would change the detail.
                    let margin = min((0...j).reduce(0) { $0 + 2 << $1 }, tile / 2 - 1)
                    let stride = j == 0 ? 2 : 1
                    var y = margin
                    while y < tile - margin {
                        var x = margin
                        while x < tile - margin {
                            let o = 4 * (y * tile + x)
                            let d = SIMD3(abs(c[o] - coarse[o]), abs(c[o + 1] - coarse[o + 1]), abs(c[o + 2] - coarse[o + 2]))
                            samples[j].append((coarse[o], d))
                            x += stride
                        }
                        y += stride
                    }
                    c = coarse
                }
            }
        }
        var a = [SIMD3<Float>](), b = [SIMD3<Float>]()
        for j in 0..<levels {
            if let fit = fitLevel(samples[j]) {
                a.append(fit.a); b.append(fit.b)
            } else if j > 0 {
                // Too small an image to measure this level: white noise's share of the
                // level above (each level holds about a quarter of the one before).
                a.append(a[j - 1] * 0.25); b.append(b[j - 1] * 0.25)
            } else {
                a.append(.zero); b.append(SIMD3(repeating: 1e-12))
            }
        }
        return NoiseProfile(a: a, b: b, scale: scale).plausible()
    }

    /// 30th percentile of |N(0, 1)|.
    static let q30: Float = 0.3853

    /// The line through one level's samples, or nil if there are too few to tell.
    static func fitLevel(_ samples: [(Float, SIMD3<Float>)]) -> (a: SIMD3<Float>, b: SIMD3<Float>)? {
        guard samples.count >= 256 else { return nil }
        let sorted = samples.sorted { $0.0 < $1.0 }
        let bins = 16
        var mus: [Float] = [], vars: [SIMD3<Float>] = []
        for k in 0..<bins {
            let lo = sorted.count * k / bins, hi = sorted.count * (k + 1) / bins
            guard hi - lo >= 16 else { continue }
            let slice = sorted[lo..<hi]
            mus.append(slice.reduce(0) { $0 + max($1.0, 0) } / Float(hi - lo))
            var v = SIMD3<Float>()
            for ch in 0..<3 {
                let mags = slice.map { $0.1[ch] }.sorted()
                let s = mags[Int(Float(mags.count - 1) * 0.3)] / q30
                v[ch] = s * s
            }
            vars.append(v)
        }
        guard mus.count >= 2 else { return nil }
        var a = SIMD3<Float>(), b = SIMD3<Float>()
        let m = Float(mus.count)
        let mx = mus.reduce(0, +) / m
        let sxx = mus.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }
        for ch in 0..<3 {
            let vs = vars.map { $0[ch] }
            let my = vs.reduce(0, +) / m
            var sxy: Float = 0
            for i in mus.indices { sxy += (mus[i] - mx) * (vs[i] - my) }
            var slope = sxx > 0 ? sxy / sxx : 0
            var icpt = my - slope * mx
            if slope < 0 { slope = 0; icpt = vs.sorted()[vs.count / 2] }
            if icpt < 0 {
                // Through the origin.
                icpt = 0
                let sx2 = mus.reduce(0) { $0 + $1 * $1 }
                var s: Float = 0
                for i in mus.indices { s += mus[i] * vs[i] }
                slope = sx2 > 0 ? max(s / sx2, 0) : 0
            }
            a[ch] = slope
            b[ch] = max(icpt, 1e-12)
        }
        return (a, b)
    }
}
