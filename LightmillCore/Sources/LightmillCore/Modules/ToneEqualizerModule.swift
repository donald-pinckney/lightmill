import Foundation

/// Tone equalizer: dodge and burn by brightness zone, with an edge-aware mask so local
/// contrast survives.
///
/// 1. A luminance mask is built and smoothed with a guided filter (He, Sun & Tang 2013)
///    so that it follows edges but ignores texture.
/// 2. Nine user gains at -8…0 EV are interpolated with Gaussian radial basis functions
///    into a smooth curve, solved so the curve passes exactly through each gain. Where that
///    would make darker tones brighter than lighter ones, it's straightened (`Line`).
/// 3. Each pixel is multiplied by 2^curve(log2 mask).
public struct ToneEqualizerModule: Tool {
    public static let displayName = localized("Tone Equalizer", comment: "A module (editing tool)")

    /// Gains in EV for the zones at -8, -7, … 0 EV.
    public var gains: [Float] = Array(repeating: 0, count: 9)
    /// Mask smoothing diameter, percent of the long image edge.
    public var blending: Float = 5
    /// Width of the interpolation kernels (curve smoothness).
    public var smoothing: Float = 1.414213562
    /// Edge sensitivity: higher follows edges more closely.
    public var feathering: Float = 1
    public var quantization: Float = 0
    /// Mask contrast compensation, EV.
    public var contrastBoost: Float = 0
    /// Mask exposure compensation, EV.
    public var exposureBoost: Float = 0
    /// 0 none, 1 averaged guided, 2 guided, 3 averaged EIGF, 4 EIGF.
    public var details: Int32 = 4
    /// Luminance estimator: 0 mean, 1 HSL lightness, 2 max, 3 sum, 4 euclidean norm, 5 power norm, 6 geometric mean.
    public var method: Int32 = 4
    public var iterations: Int32 = 1
    /// The curve turns tones inside out, as darktable's does: for an edit that came from there
    /// like that, and has to look as it did. Once someone changes the curve to one that doesn't,
    /// it can't any more (`settle`).
    public var canInvert = false

    public static let zoneNames = ["−8 EV", "−7 EV", "−6 EV", "−5 EV", "−4 EV", "−3 EV", "−2 EV", "−1 EV", "0 EV"]
    public static let zoneLabels = ["Noise", "Ultra-deep blacks", "Deep blacks", "Blacks", "Shadows", "Midtones",
                                    "Highlights", "Whites", "Speculars"]

    public init() {}

    public static let tool = ToolID.toneEqualizer
    /// The zones are named by their EV. Not stored: darktable's quantization, which
    /// Lightmill doesn't do.
    public static let format: [ToolSetting<Self>] = (0..<9).map { .number("zones.\($0 - 8)", \.gains[$0]) } + [
        .number("curve_smoothness", \.smoothing),
        .flag("preserve_details", \.preservesDetails),
        .choice("brightness_measure", \.method,
                [("euclidean_norm", 4), ("mean", 0), ("lightness", 1), ("maximum", 2), ("sum", 3), ("power_norm", 5), ("geometric_mean", 6)],
                other: "euclidean_norm"),
        .number("mask_smoothing", \.blending),
        .number("edge_detection", \.feathering),
        .number("mask_exposure", \.exposureBoost),
        .number("mask_contrast", \.contrastBoost),
        .whole("mask_passes", \.iterations),
        .flag("can_invert", \.canInvert),
    ]
    /// Version 1 always followed darktable.
    public static let upgrades: [SettingsUpgrade] = [{ values in
        values["can_invert"] = .bool(false)
        values["can_invert"] = .bool(try Self(settings: ToolSettings(version: 2, values: values)).wouldInvert)
    }]

    /// Whether the mask is smoothed. darktable's four filters are one here.
    private var preservesDetails: Bool {
        get { details != 0 }
        set { details = newValue ? 4 : 0 }
    }

    // MARK: - Curve

    static let centers: [Float] = (0..<9).map { Float($0) - 8 }

    /// RBF weights that make the curve pass through every gain.
    public func curveWeights() -> [Float] {
        let sigma = max(smoothing, 0.1)
        let n = 9
        var a = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)
        for i in 0..<n {
            for j in 0..<n {
                let d = Double(Self.centers[i] - Self.centers[j])
                a[i][j] = exp(-d * d / (2 * Double(sigma * sigma)))
            }
            a[i][n] = Double(gains[i])
        }
        return LinearSolve.gaussian(a).map(Float.init)
    }

    /// Curve value (EV of correction) at `ev`, given precomputed weights.
    public static func curve(at ev: Float, weights: [Float], sigma: Float) -> Float {
        let e = clamp(ev, -8, 0)
        var sum: Float = 0
        let k = -1 / (2 * sigma * sigma)
        for i in 0..<9 {
            let d = e - (Float(i) - 8)
            sum += weights[i] * expf(d * d * k)
        }
        return sum
    }

    // MARK: - Keeping tones in order

    /// A part of the curve that's a straight line: `offset + slope · mask` between two values of
    /// the mask, in EV. It goes in where brightness would fall as the scene gets brighter.
    public struct Line: Equatable, Sendable {
        public var from, to, offset, slope: Float
    }

    /// The parts of the curve that are straightened.
    public func lines() -> [Line] { canInvert ? [] : straightened() }

    /// Whether the curve would turn tones inside out somewhere.
    var wouldInvert: Bool { !straightened().isEmpty }

    public mutating func settle() { canInvert = canInvert && wouldInvert }

    /// How fast brightness rises along a line, per EV of the scene, once the curve would fall
    /// about as fast or faster. Up to there it's less, so that nothing jumps as a fader moves.
    private static let leastSlope = 0.15

    /// The lines that keep darker tones darker, or none if the curve does that by itself. It's
    /// the closest curve that rises everywhere, so nothing else changes: isotonic regression, by
    /// pooling adjacent violators (Ayer, Brunk, Ewing, Reid & Silverman, "An empirical
    /// distribution function for sampling with incomplete information", Annals of Mathematical
    /// Statistics 26, 1955).
    private func straightened() -> [Line] {
        guard gains.contains(where: { $0 != 0 }) else { return [] }
        let weights = curveWeights().map(Double.init), sigma = Double(max(smoothing, 0.1)), contrast = exp2(Double(contrastBoost))
        func change(_ mask: Double) -> Double {
            let e = min(max(mask, -8), 0)
            return zip(weights, Self.centers).reduce(0) { sum, zone in
                let d = e - Double(zone.1)
                return sum + zone.0 * exp(-d * d / (2 * sigma * sigma))
            }
        }
        /// The brightness that comes out, for one of the mask.
        func after(_ mask: Double) -> Double { mask / contrast + change(mask) }

        let perEV = 32, inside = (0...8 * perEV).map { Double($0) / Double(perEV) - 8 }
        let changes = inside.map(change), range = changes.max()! - changes.min()!
        let slopes = zip(inside.dropFirst(), inside).map { (after($0) - after($1)) * Double(perEV) * contrast }
        guard range < 1000, contrast.isNormal, let steepestFall = slopes.min(), steepestFall < -1e-4 else { return [] }
        let slope = min(Self.leastSlope, -steepestFall / 2) / contrast

        // Beyond the zones the change stays as it is at the end, and a line can go on until
        // brightness has caught up.
        let step = contrast / Double(perEV)
        let beyond = (1...Int(range * 1.3 * Double(perEV)) + perEV).map { Double($0) * step }
        let masks = beyond.reversed().map { -8 - $0 } + inside + beyond
        var pools: [(first: Int, last: Int, sum: Double, weight: Double)] = []
        for (i, mask) in masks.enumerated() {
            let weight = mask < -8 || mask > 0 ? contrast : 1
            pools.append((i, i, (after(mask) - slope * mask) * weight, weight))
            while pools.count > 1, case let (a, b) = (pools[pools.count - 2], pools[pools.count - 1]), a.sum / a.weight > b.sum / b.weight {
                pools.removeLast(2)
                pools.append((a.first, b.last, a.sum + b.sum, a.weight + b.weight))
            }
        }
        return pools.filter { $0.first < $0.last && $0.first > 0 && $0.last < masks.count - 1 }.map { pool in
            let offset = pool.sum / pool.weight
            /// Where the curve meets the line, between two samples on either side of it.
            func meeting(_ i: Int) -> Float {
                var (low, high) = (masks[i], masks[i + 1])
                for _ in 0..<30 {
                    let middle = (low + high) / 2
                    if after(middle) - slope * middle < offset { low = middle } else { high = middle }
                }
                return Float((low + high) / 2)
            }
            return Line(from: meeting(pool.first - 1), to: meeting(pool.last), offset: Float(offset), slope: Float(slope - 1 / contrast))
        }
    }

    // MARK: - Processing

    /// Guided filter radius in pixels: `blending` is a diameter in percent of the image's
    /// long edge. Relative to the buffer being rendered, so a preview and an export
    /// smooth the same fraction of the picture.
    public func guidedFilterRadius(width: Int, height: Int) -> Int {
        guidedFilterRadius(longEdge: Float(max(width, height)))
    }

    /// The radius for a buffer, using the whole photo's size when the buffer is a region.
    public func guidedFilterRadius(width: Int, height: Int, context: RenderContext) -> Int {
        guidedFilterRadius(longEdge: context.wholeImageLongEdge ?? Float(max(width, height)))
    }

    func guidedFilterRadius(longEdge: Float) -> Int {
        max(1, Int(clamping: (min(blending, 100) / 100 * longEdge * 0.5).rounded()))
    }

    /// Guided-filter passes: up to 20, as in darktable.
    public var passes: Int { Int(clamp(iterations, 1, 20)) }

    /// Each guided-filter pass averages twice over the radius.
    public func reach(longEdge: Float) -> Int {
        guard gains.contains(where: { $0 != 0 }), details != 0 else { return 0 }
        return 2 * guidedFilterRadius(longEdge: longEdge) * passes + 2
    }

    /// Feathering is darktable's edge sensitivity; the guided filter's ε (in EV²) is
    /// inversely proportional to it. At the default, a 1-EV edge is kept (variance
    /// 0.25 EV² ≫ ε) while fine texture (≈0.03 EV²) is smoothed away.
    public var guidedFilterEpsilon: Float { 0.05 / max(feathering, 0.01) }

    func luminance(_ v: SIMD3<Float>) -> Float {
        let p = pointwiseMax(v, .zero)
        switch method {
        case 0: return p.sum() / 3
        case 1: return (p.max() + p.min()) / 2
        case 2: return p.max()
        case 3: return p.sum()
        case 5:
            let p2 = p * p
            let den = p2.sum()
            return den > 0 ? (p2 * p).sum() / den : 0
        case 6: return powf(p.x * p.y * p.z, 1 / 3)
        default:
            // The Euclidean norm as it is, √(R² + G² + B²): grey reads √3 × (0.79 EV)
            // brighter than its value. Measured: darktable's curve sits exactly that much
            // lower on grey ramps, and dividing by √3, as Lightmill did, made its tone
            // equalizer edits darker (IMG_4438: 6 L*).
            return sqrtf((p * p).sum())
        }
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        guard gains.contains(where: { $0 != 0 }) else { return }
        let w = image.width, h = image.height
        let boost = exp2f(exposureBoost)
        let contrast = exp2f(contrastBoost)

        // Log-luminance mask, so the guided filter works in EV like the controls do.
        var mask = [Float](repeating: 0, count: w * h)
        image.pixels.withUnsafeBufferPointer { src in
            mask.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: w * h) { range in
                    for i in range {
                        let lum = max(self.luminance(SIMD3(s[4 * i], s[4 * i + 1], s[4 * i + 2])) * boost, 1e-6)
                        // Contrast boost pivots around middle grey.
                        d[i] = log2f(lum / 0.1845) * contrast + log2f(0.1845)
                    }
                }
            }
        }

        if details != 0 {
            let radius = guidedFilterRadius(width: w, height: h, context: context)
            let eps = guidedFilterEpsilon
            for _ in 0..<passes {
                mask = GuidedFilter.selfGuided(mask, width: w, height: h, radius: radius, epsilon: eps)
            }
        }

        let weights = curveWeights(), lines = lines()
        let sigma = max(smoothing, 0.1)
        image.pixels.withUnsafeMutableBufferPointer { buf in
            mask.withUnsafeBufferPointer { m in
                let p = buf.baseAddress!, mp = m.baseAddress!
                Parallel.forChunks(count: w * h) { range in
                    for i in range {
                        var change = Self.curve(at: mp[i], weights: weights, sigma: sigma)
                        for line in lines where mp[i] > line.from && mp[i] < line.to { change = line.offset + line.slope * mp[i] }
                        let gain = exp2f(change)
                        p[4 * i] *= gain; p[4 * i + 1] *= gain; p[4 * i + 2] *= gain
                    }
                }
            }
        }
    }
}

enum LinearSolve {
    /// Solves an augmented n×(n+1) system by Gaussian elimination with partial pivoting.
    static func gaussian(_ input: [[Double]]) -> [Double] {
        var a = input
        let n = a.count
        for col in 0..<n {
            let pivot = (col..<n).max { abs(a[$0][col]) < abs(a[$1][col]) }!
            a.swapAt(col, pivot)
            let p = a[col][col]
            guard abs(p) > 1e-12 else { continue }
            for row in (col + 1)..<n {
                let f = a[row][col] / p
                if f == 0 { continue }
                for k in col...n { a[row][k] -= f * a[col][k] }
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var s = a[row][n]
            for k in (row + 1)..<n { s -= a[row][k] * x[k] }
            x[row] = abs(a[row][row]) > 1e-12 ? s / a[row][row] : 0
        }
        return x
    }
}

/// Box filters and the guided filter on single-channel float images.
public enum GuidedFilter {
    /// Mean over a (2r+1)² window, clamped at the borders, via running sums (O(1) per pixel).
    public static func boxMean(_ src: [Float], width w: Int, height h: Int, radius r: Int) -> [Float] {
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        src.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                let sp = s.baseAddress!, tp = t.baseAddress!
                Parallel.forChunks(count: h, minChunk: 8) { rows in
                    for y in rows {
                        let row = sp + y * w, o = tp + y * w
                        var acc: Double = 0
                        for x in 0...min(r, w - 1) { acc += Double(row[x]) }
                        for x in 0..<w {
                            let lo = max(0, x - r), hi = min(w - 1, x + r)
                            o[x] = Float(acc / Double(hi - lo + 1))
                            if x + r + 1 < w { acc += Double(row[x + r + 1]) }
                            if x - r >= 0 { acc -= Double(row[x - r]) }
                        }
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { t in
                let sp = s.baseAddress!, op = t.baseAddress!
                Parallel.forChunks(count: w, minChunk: 8) { cols in
                    for x in cols {
                        var acc: Double = 0
                        for y in 0...min(r, h - 1) { acc += Double(sp[y * w + x]) }
                        for y in 0..<h {
                            let lo = max(0, y - r), hi = min(h - 1, y + r)
                            op[y * w + x] = Float(acc / Double(hi - lo + 1))
                            if y + r + 1 < h { acc += Double(sp[(y + r + 1) * w + x]) }
                            if y - r >= 0 { acc -= Double(sp[(y - r) * w + x]) }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Guided filter with the image as its own guide: edge-preserving smoothing.
    public static func selfGuided(_ p: [Float], width w: Int, height h: Int, radius r: Int, epsilon eps: Float) -> [Float] {
        let meanP = boxMean(p, width: w, height: h, radius: r)
        let meanPP = boxMean(p.map { $0 * $0 }, width: w, height: h, radius: r)
        var a = [Float](repeating: 0, count: w * h)
        var b = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let variance = max(meanPP[i] - meanP[i] * meanP[i], 0)
            a[i] = variance / (variance + eps)
            b[i] = meanP[i] * (1 - a[i])
        }
        let meanA = boxMean(a, width: w, height: h, radius: r)
        let meanB = boxMean(b, width: w, height: h, radius: r)
        var q = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) { q[i] = meanA[i] * p[i] + meanB[i] }
        return q
    }
}
