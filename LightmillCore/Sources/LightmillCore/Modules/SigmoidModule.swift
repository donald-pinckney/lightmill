import Foundation

/// Sigmoid display transform: compresses unbounded scene light into what a display can
/// show, with a log-logistic curve. Binary compatible with darktable's `sigmoid` v4, and
/// reads and writes v3 (darktable 5.6, the latest release).
///
/// Lightmill's curve is its own formulation of the same idea:
///
///     y(x) = W · (xⁿ / (xⁿ + k))ᵐ
///
/// with W the display white, m set by skew, and n and k solved so that middle grey
/// (18.45%) maps to itself and the slope in log-log space at middle grey equals the
/// contrast setting.
public struct SigmoidModule: EditModule {
    public static let operation = "sigmoid"
    public static let version: Int32 = 4
    public static let sidecarVersion: Int32 = 3
    public static let displayName = localized("Tone Mapping", comment: "A module (editing tool)")

    public enum ColorProcessing: Int32, Sendable { case perChannel = 0, rgbRatio = 1 }

    public var contrast: Float = 1.5
    public var skew: Float = 0
    /// Display white, percent (100 = SDR white).
    public var displayWhiteTarget: Float = 100
    /// Display black, percent.
    public var displayBlackTarget: Float = 0.0152
    public var colorProcessing: Int32 = ColorProcessing.perChannel.rawValue
    /// How much of the original hue to keep in per-channel mode, percent.
    public var huePreservation: Float = 100
    public var redInset: Float = 0, redRotation: Float = 0
    public var greenInset: Float = 0, greenRotation: Float = 0
    public var blueInset: Float = 0, blueRotation: Float = 0
    public var purity: Float = 0
    public var basePrimaries: Int32 = 0
    /// "Follow output peak" (v4): on an HDR display, white goes to the display's peak.
    /// Lightmill's HDR preview always does this.
    public var whiteTargetFromOutput = true

    public init() {}

    public init(darktable blob: Data, version: Int32) throws {
        guard version == 3 || version == 4 else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        contrast = try r.f32(); skew = try r.f32()
        displayWhiteTarget = try r.f32(); displayBlackTarget = try r.f32()
        colorProcessing = try r.i32(); huePreservation = try r.f32()
        redInset = try r.f32(); redRotation = try r.f32()
        greenInset = try r.f32(); greenRotation = try r.f32()
        blueInset = try r.f32(); blueRotation = try r.f32()
        purity = try r.f32(); basePrimaries = try r.i32()
        // v3 is v4 without the last field. It had no HDR output to follow; reading it as
        // "follow" lets imported edits use an HDR display as Lightmill's own edits do, and
        // changes nothing on SDR.
        whiteTargetFromOutput = version == 4 ? try r.bool() : true
        try r.finish()
    }

    public func darktableBlob(version: Int32) -> Data? {
        switch version {
        case 4: return darktableBlob()
        case 3: return darktableBlob().dropLast(4)
        default: return nil
        }
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.f32(contrast); w.f32(skew); w.f32(displayWhiteTarget); w.f32(displayBlackTarget)
        w.i32(colorProcessing); w.f32(huePreservation)
        w.f32(redInset); w.f32(redRotation); w.f32(greenInset); w.f32(greenRotation)
        w.f32(blueInset); w.f32(blueRotation); w.f32(purity); w.i32(basePrimaries); w.bool(whiteTargetFromOutput)
        return w.data
    }

    /// Lightmill's tone mapping for new raws, and what it uses when an edit has none:
    /// sigmoid at darktable's defaults (contrast 1.5, skew 0, per channel keeping hue, no
    /// primaries), as darktable's scene-referred develop has it.
    public static let standard = SigmoidModule()

    /// darktable's "smooth" preset: per channel, with each primary attenuated and turned a
    /// little, so the brightest, purest colours fade smoothly to white instead of clipping
    /// (sigmoid's answer to AgX). AgX edits are converted with its primaries. It was the
    /// default for new raws until #17: with purity 0 the attenuation is never given back,
    /// so every colour came out about 12% less saturated than with `standard`, and bright
    /// blue skies and snow washed out.
    public static let smooth: SigmoidModule = {
        var m = SigmoidModule()
        m.contrast = 1.5
        m.skew = -0.2
        m.colorProcessing = ColorProcessing.perChannel.rawValue
        m.huePreservation = 0
        m.redInset = 0.1; m.greenInset = 0.1; m.blueInset = 0.15
        m.redRotation = 2 * .pi / 180; m.greenRotation = -1 * .pi / 180; m.blueRotation = -3 * .pi / 180
        m.purity = 0
        m.basePrimaries = BasePrimaries.rec2020.rawValue
        return m
    }()

    public enum BasePrimaries: Int32, Sendable {
        case workingProfile = 0, rec2020 = 1, displayP3 = 2, adobeRGB = 3, sRGB = 4
    }

    /// The primaries section, as matrices around the per-channel curve: `into` takes
    /// working-space RGB to the rendering primaries, `outOf` brings the curve's output back.
    ///
    /// Following the manual's description (and AgX's published idea), measured against
    /// darktable 5.6 on colour patches: in darktable's frame (CIE xy, primaries and white
    /// Bradford-adapted to D50), each base primary is turned around white by its rotation
    /// and moved towards white by its attenuation. A pixel is re-expressed through those
    /// primaries (desaturating it, so even the purest colours reach white smoothly), the
    /// curve runs per channel, and the result goes back through primaries that keep the
    /// rotation but only `purity` of the attenuation. Attenuation and purity match
    /// darktable to ΔE 0.1; "smooth" to ΔE 0.5 on average (2 at the 95th percentile);
    /// large rotations are approximate (10° on red: ΔE up to 10 on the most saturated
    /// patches).
    public struct Primaries: Sendable, Equatable {
        public let into: Mat3
        public let outOf: Mat3
    }

    /// Nil when the primaries section does nothing (RGB ratio mode, or all zero).
    public var primaries: Primaries? {
        guard colorProcessing == ColorProcessing.perChannel.rawValue,
              [redInset, greenInset, blueInset, redRotation, greenRotation, blueRotation].contains(where: { $0 != 0 })
        else { return nil }
        let base: RGBSpace
        switch BasePrimaries(rawValue: basePrimaries) {
        case .displayP3: base = .displayP3
        case .adobeRGB: base = .adobeRGB
        case .sRGB: base = .sRGB
        default: base = .rec2020   // Lightmill's working space is Rec.2020
        }
        return PrimariesMath.make(base: base, insets: [redInset, greenInset, blueInset],
                                  rotations: [redRotation, greenRotation, blueRotation], purity: clamp(purity, 0, 1))
    }

    /// The tone curve, precomputed: darktable's sigmoid, as measured from darktable 5.6.
    ///
    ///     y(x) = W · ( (x + f)ⁿ / ((x + f)ⁿ + k) )^m
    ///
    /// a generalized log-logistic curve, with W the display white and f a small offset
    /// ("fog") that sets where the curve starts, so that black maps to the display black.
    /// darktable's manual describes the curve but gives no formulas, so how its settings
    /// map onto n, m, f and k was measured: grey ramps from −12 to +8 EV rendered by
    /// darktable-cli with only sigmoid on, at 43 settings of contrast, skew and targets,
    /// then fitted. The family fits every curve to within 2·10⁻⁵ in log. The mapping:
    /// - m = 5^(−skew), exactly;
    /// - n = contrast · h(skew) · (1 − g) / (1 − g/W), with h measured (≈ 1 at skew 0, 0.54
    ///   at −1, 4.05 at +1) and the last factor keeping grey's slope as white moves;
    /// - f and k solved exactly so that black maps to the black target and middle grey
    ///   (g = 18.45%) to itself.
    ///
    /// Against all 43 measured curves the result is within 1.3 levels in 8-bit sRGB.
    /// (Lightmill's earlier formulation took contrast as the log-log slope at grey, which
    /// made it ~1.2× steeper than darktable's at the same setting: shadows half as bright.)
    public struct Curve: Sendable {
        /// Display white and black, as fractions of SDR white.
        public let white, black: Float
        public let n, m: Float
        /// The input offset ("fog") and ln k; k is kept as a logarithm because nⁿ-sized
        /// values over- and underflow in Float at high contrast.
        public let fog, logK: Float

        static let grey = 0.1845

        /// ln h(skew), fitted to the measured exponents (degree 4, within 1% of each).
        static let logH: [Double] = [-0.1319, 0.002612, 0.517734, 1.003236, 0.007649]

        public init(contrast: Float, skew: Float, whiteTarget: Float, blackTarget: Float) {
            let g = Self.grey
            let w = Double(max(whiteTarget / 100, 0.2))
            let b = Double(clamp(blackTarget / 100, 0, 0.1))
            let s = Double(clamp(skew, -1, 1))
            let m = pow(5, -s)
            let h = exp(Self.logH.reduce(0) { $0 * s + $1 })
            let n = Double(max(contrast, 0.1)) * h * (1 - g) / (1 - g / w)
            // In terms of z = (x + f)ⁿ / ((x + f)ⁿ + k): black needs z(0) = a, grey z(g) = c.
            let a = pow(b / w, 1 / m), c = pow(g / w, 1 / m)
            let fog: Double, logK: Double
            if a <= 0 {
                fog = 0
                logK = n * log(g) + log(1 / c - 1)
            } else {
                // k = fⁿ(1/a − 1) = (g + f)ⁿ(1/c − 1)  ⇒  (1 + g/f)ⁿ = (1/a − 1)/(1/c − 1)
                fog = g / (exp(log((1 / a - 1) / (1 / c - 1)) / n) - 1)
                logK = n * log(fog) + log(1 / a - 1)
            }
            white = Float(w); black = Float(b)
            self.n = Float(n); self.m = Float(m)
            self.fog = Float(fog); self.logK = Float(logK)
        }

        public func callAsFunction(_ x: Float) -> Float {
            // z⁻¹ = 1 + k·(x + f)⁻ⁿ, in logs so it can't overflow before it matters.
            let t = logK - n * logf(max(max(x, 0) + fog, 1e-30))
            return white * powf(1 / (1 + expf(min(t, 80))), m)
        }
    }

    public var curve: Curve {
        Curve(contrast: contrast, skew: skew, whiteTarget: displayWhiteTarget, blackTarget: displayBlackTarget)
    }

    /// The curve for a display whose peak is `context.displayPeak`: the white target is
    /// raised by it, and the curve still maps mid-grey to itself, so an HDR screen gets
    /// brighter highlights, not a brighter picture.
    public func curve(_ context: RenderContext) -> Curve {
        Curve(contrast: contrast, skew: skew, whiteTarget: displayWhiteTarget * max(context.displayPeak, 1),
              blackTarget: displayBlackTarget)
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        let curve = self.curve(context)
        if colorProcessing == ColorProcessing.rgbRatio.rawValue {
            image.mapRGB { rgb in
                let v = pointwiseMax(rgb, .zero)
                let norm = v.max()
                guard norm > 1e-9 else { return SIMD3(repeating: curve(0)) }
                return v * (curve(norm) / norm)
            }
            return
        }
        let keep = clamp(huePreservation / 100, 0, 1)
        let primaries = self.primaries
        image.mapRGB { rgb in
            // The GPU does this as three passes (matrix, curve, matrix); same order here.
            let v = pointwiseMax(primaries.map { $0.into * rgb } ?? rgb, .zero)
            var mapped = SIMD3(curve(v.x), curve(v.y), curve(v.z))
            if keep > 0 { mapped = Self.restoreHue(input: v, mapped: mapped, amount: keep) }
            return primaries.map { $0.outOf * mapped } ?? mapped
        }
    }

    /// Per-channel curves shift hue (a saturated orange drifts towards yellow). This puts
    /// the middle channel back at the same relative position between the largest and
    /// smallest channels that it had before the curve.
    static func restoreHue(input v: SIMD3<Float>, mapped o: SIMD3<Float>, amount: Float) -> SIMD3<Float> {
        var hi = 0, lo = 0
        for i in 1..<3 {
            if v[i] > v[hi] { hi = i }
            if v[i] < v[lo] { lo = i }
        }
        let span = v[hi] - v[lo]
        guard hi != lo, span > 1e-9 else { return o }
        let mid = 3 - hi - lo
        let t = (v[mid] - v[lo]) / span
        var out = o
        out[mid] = mix(o[mid], o[lo] + t * (o[hi] - o[lo]), amount)
        return out
    }
}

/// The primaries section's matrices, in double precision (see `SigmoidModule.Primaries`).
enum PrimariesMath {
    typealias M = [[Double]]

    /// Bradford's cone response matrix (XYZ → its LMS).
    static let bradford: M = [[0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296]]

    static func mul(_ a: M, _ b: M) -> M {
        (0..<3).map { i in (0..<3).map { j in (0..<3).reduce(0) { $0 + a[i][$1] * b[$1][j] } } }
    }

    static func mul(_ a: M, _ v: [Double]) -> [Double] { (0..<3).map { i in (0..<3).reduce(0) { $0 + a[i][$1] * v[$1] } } }

    static func inv(_ m: M) -> M { ICCProfile.inverse(m) }

    static func xyz(_ xy: SIMD2<Double>) -> [Double] { [xy.x / xy.y, 1, (1 - xy.x - xy.y) / xy.y] }

    static func xy(_ v: [Double]) -> SIMD2<Double> { let s = v[0] + v[1] + v[2]; return SIMD2(v[0] / s, v[1] / s) }

    /// RGB → XYZ for primaries and white given as xy (white has Y = 1).
    static func rgbToXYZ(_ p: [SIMD2<Double>], white: SIMD2<Double>) -> M {
        let cols = p.map(xyz)
        let P: M = (0..<3).map { r in (0..<3).map { c in cols[c][r] } }
        let s = mul(inv(P), xyz(white))
        return (0..<3).map { r in (0..<3).map { c in P[r][c] * s[c] } }
    }

    static func toMat3(_ m: M) -> Mat3 { Mat3(rows: m) }

    static func make(base: RGBSpace, insets: [Float], rotations: [Float], purity: Float) -> SigmoidModule.Primaries {
        // Base primaries in darktable's frame: Bradford-adapted from D65 to D50.
        let d65 = xyz(RGBSpace.d65), d50: [Double] = [0.9642, 1, 0.8249]
        let B = bradford
        let cone = (0..<3).map { mul(B, d50)[$0] / mul(B, d65)[$0] }
        let adapt = mul(inv(B), mul((0..<3).map { r in (0..<3).map { c in r == c ? cone[r] : 0 } }, B))
        let rows: [SIMD3<Float>] = [base.toXYZ.r0, base.toXYZ.r1, base.toXYZ.r2]
        let baseToXYZ65: M = rows.map { (row: SIMD3<Float>) -> [Double] in [Double(row.x), Double(row.y), Double(row.z)] }
        let white = xy(d50)
        let prims: [SIMD2<Double>] = (0..<3).map { c in xy(mul(adapt, (0..<3).map { r in baseToXYZ65[r][c] })) }
        func moved(insetScale: Double) -> [SIMD2<Double>] {
            (0..<3).map { i in
                let v = prims[i] - white, a = Double(rotations[i])
                let turned = SIMD2(cos(a) * v.x - sin(a) * v.y, sin(a) * v.x + cos(a) * v.y)
                return white + turned * (1 - Double(insets[i]) * insetScale)
            }
        }
        let Mb = rgbToXYZ(prims, white: white)
        let Mi = rgbToXYZ(moved(insetScale: 1), white: white)
        let Mo = rgbToXYZ(moved(insetScale: Double(purity)), white: white)
        let fwd = mul(inv(Mb), Mi)              // base RGB → rendering primaries (desaturates)
        let back = inv(mul(inv(Mb), Mo))        // and back, keeping `purity` of the attenuation
        let workToBase = mul(baseFromXYZ(base), toXYZ(RGBSpace.rec2020))
        return SigmoidModule.Primaries(into: toMat3(mul(fwd, workToBase)), outOf: toMat3(mul(inv(workToBase), back)))
    }

    static func toXYZ(_ s: RGBSpace) -> M { [s.toXYZ.r0, s.toXYZ.r1, s.toXYZ.r2].map { [Double($0.x), Double($0.y), Double($0.z)] } }
    static func baseFromXYZ(_ s: RGBSpace) -> M { inv(toXYZ(s)) }
}
