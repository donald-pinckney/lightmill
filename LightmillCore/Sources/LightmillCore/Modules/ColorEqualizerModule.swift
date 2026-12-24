import Foundation

/// Per-hue adjustments: for eight hues around the colour wheel (red, orange, yellow,
/// green, cyan, blue, lavender, magenta), a hue shift, a saturation and a brightness.
/// The model is Lightmill's own, in Oklab (Björn Ottosson, 2020), and its meaning was
/// measured against darktable's color equalizer (5.6) on a hue wheel:
///
/// - **Nodes** sit where darktable's do in Oklab hue (measured: 25°, 70°, 116°, 159°,
///   201°, 245°, 293° and 340°; evenly spaced in darktable's own colour space), moved
///   together by `hueShift` (darktable's "node placement"). Between them, each setting
///   follows a periodic natural cubic spline through the eight values, so neighbouring
///   hues blend smoothly (and, as in darktable, overshoot a little next to a strongly
///   changed node). Where the nodes sit matters: a blue sky at 259° takes a third of its
///   adjustment from lavender's.
/// - **Saturation** s scales Oklab chroma by 1 + 1.55·(s − 1): darktable's saturation 2
///   gives about 2.5 × the chroma of a muted colour, 0.75 about 0.6 ×, and 0 takes a
///   hue's colour out.
/// - **Hue** shifts Oklab hue by that many degrees.
/// - **Brightness** b scales the colour's light by 2^(log2 b · 11.2 · C / L), C / L its
///   Oklab saturation (at most 3 stops either way): stronger colours change more and
///   greys not at all, at every lightness, as measured from darktable (within about
///   10 % at Oklab lightness 0.35–0.88).
/// - **Saturation threshold** fades all of it out for near-greys (chroma below about
///   0.15 × the threshold), so neutral things stay neutral.
///
/// A pixel's channels below 0 aren't light, and Oklab is endlessly steep there, so the
/// adjustments are worked out from the channels above 0. What's below changes with them (see
/// `adjusted`).
///
/// darktable also smooths its corrections spatially with a guided filter; Lightmill applies
/// them per pixel (noted for imported edits that use it). Its "contrast" and "white
/// level" had no measurable effect on flat colours and are carried over unchanged.
public struct ColorEqualizerModule: Tool {
    public static let displayName = localized("Color Mixer", comment: "A module (editing tool)")

    public static let nodeNames = [
        localized("Red", comment: "A color"), localized("Orange", comment: "A color"), localized("Yellow", comment: "A color"),
        localized("Green", comment: "A color"), localized("Cyan", comment: "A color"), localized("Blue", comment: "A color"),
        localized("Lavender", comment: "A color"), localized("Magenta", comment: "A color"),
    ]
    /// The colors' names in stored settings.
    static let nodeKeys = ["red", "orange", "yellow", "green", "cyan", "blue", "lavender", "magenta"]
    /// Oklab hue of each node with no node shift, as measured from darktable 5.6.
    public static let nodeHues: [Float] = [25.2, 70.5, 116.4, 159.4, 201.0, 245.4, 293.2, 340.3]

    /// Saturation per node (1: unchanged, 0: grey, 2: much stronger).
    public var saturation: [Float] = Array(repeating: 1, count: 8)
    /// Hue shift per node, degrees.
    public var hue: [Float] = Array(repeating: 0, count: 8)
    /// Brightness per node (1: unchanged).
    public var brightness: [Float] = Array(repeating: 1, count: 8)
    /// Moves every node around the wheel, degrees (darktable's "node placement").
    public var hueShift: Float = 0
    /// Below this saturation (darktable's units) the adjustments fade out.
    public var threshold: Float = 0.1
    /// The rest of darktable's settings, kept so a sidecar gives back what was read.
    public var smoothingHue: Float = 1, contrast: Float = 0, whiteLevel: Float = 1
    public var chromaSize: Float = 1.5, paramSize: Float = 1
    /// darktable's guided-filter smoothing. Lightmill doesn't do it, so its own edits turn it
    /// off, and darktable then renders them as Lightmill does.
    public var useFilter = false

    public init() {}

    public static let tool = ToolID.colorMixer
    /// Not stored: darktable's smoothing, contrast and white level, which Lightmill doesn't do.
    public static let format: [ToolSetting<Self>] = nodeKeys.enumerated().flatMap { (i: Int, color: String) -> [ToolSetting<Self>] in
        [.number(color + ".hue", \.hue[i]),
         .number(color + ".saturation", \.saturation[i]),
         .number(color + ".brightness", \.brightness[i])]
    } + [
        .number("wheel_rotation", \.hueShift),
        .number("saturation_threshold", \.threshold),
    ]

    public var isNeutral: Bool {
        saturation.allSatisfy { $0 == 1 } && hue.allSatisfy { $0 == 0 } && brightness.allSatisfy { $0 == 1 }
    }

    public var unsupportedFeatures: [String] {
        guard !isNeutral else { return [] }
        var out: [String] = []
        if useFilter { out.append(localized("the color equalizer's spatial smoothing (applied per pixel)", comment: "Part of a note about a darktable edit")) }
        if contrast != 0 { out.append(localized("the color equalizer's contrast", comment: "Part of a note about a darktable edit")) }
        return out
    }

    /// Whether node `i` changes anything.
    public func isChanged(node i: Int) -> Bool { saturation[i] != 1 || hue[i] != 0 || brightness[i] != 1 }

    // MARK: Curves over hue

    /// Lookup-table entries per degree of hue.
    public static let lutPerDegree = 2
    public static var lutSize: Int { 360 * lutPerDegree }

    /// The three curves sampled every half degree of Oklab hue, one after another:
    /// saturation gain on chroma (1 + 1.6·(s − 1), at least 0), hue shift in degrees, and
    /// brightness as log2 of the factor. CPU and GPU both read this.
    public func lut() -> [Float] {
        let n = Self.lutSize
        let knots = Self.nodeHues.map { $0 + hueShift }
        let sat = Self.spline(knots, saturation), hues = Self.spline(knots, hue), bright = Self.spline(knots, brightness)
        var out = [Float](repeating: 0, count: 3 * n)
        for k in 0..<n {
            let h = Float(k) / Float(Self.lutPerDegree)
            out[k] = max(0, 1 + 1.55 * (sat(h) - 1))
            out[n + k] = hues(h)
            out[2 * n + k] = log2(max(bright(h), 1e-3))
        }
        return out
    }

    /// A periodic natural cubic spline through `y` at hues `x` (degrees, increasing,
    /// spanning less than a turn), evaluated at any hue.
    static func spline(_ x: [Float], _ y: [Float]) -> (Float) -> Float {
        let n = x.count
        // Spacing after each knot, wrapping round the circle.
        var hs = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let next: Float = i + 1 < n ? x[i + 1] : x[0] + 360
            hs[i] = next - x[i]
        }
        // Second derivatives: h[i−1] M[i−1] + 2 (h[i−1] + h[i]) M[i] + h[i] M[i+1]
        //   = 6 ((y[i+1] − y[i]) / h[i] − (y[i] − y[i−1]) / h[i−1]), cyclic. Diagonally
        // dominant, so a few dozen sweeps converge.
        var m = [Float](repeating: 0, count: n)
        for _ in 0..<80 {
            for i in 0..<n {
                let a = (i + n - 1) % n, b = (i + 1) % n
                let slopeAfter: Float = (y[b] - y[i]) / hs[i]
                let slopeBefore: Float = (y[i] - y[a]) / hs[a]
                let rhs: Float = 6 * (slopeAfter - slopeBefore)
                let neighbours: Float = hs[a] * m[a] + hs[i] * m[b]
                m[i] = (rhs - neighbours) / (2 * (hs[a] + hs[i]))
            }
        }
        return { h in
            // The knot at or before h, going round the circle.
            var t = h - x[0]
            t -= 360 * (t / 360).rounded(.down)
            var i = 0
            while i + 1 < n, x[i + 1] - x[0] <= t { i += 1 }
            let j = (i + 1) % n, hi = hs[i]
            let u: Float = (t - (x[i] - x[0])) / hi
            let v: Float = 1 - u
            let linear: Float = v * y[i] + u * y[j]
            let bendI: Float = (v * v * v - v) * m[i]
            let bendJ: Float = (u * u * u - u) * m[j]
            return linear + (bendI + bendJ) * hi * hi / 6
        }
    }

    /// How much of the adjustment a colour of Oklab chroma `c` gets.
    func thresholdWeight(_ c: Float) -> Float {
        guard threshold > 0 else { return 1 }
        let x = min(c / (0.15 * threshold), 1)
        return x * x * (3 - 2 * x)
    }

    // MARK: Rendering

    /// Linear Rec.2020 → Oklab's LMS, and back.
    public static let toLMS = Oklab.m1 * RGBSpace.rec2020.toXYZ
    public static let fromLMS = RGBSpace.rec2020.fromXYZ * Oklab.m1Inv

    public func onGray() -> Self? { nil }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        guard !isNeutral else { return }
        let table = lut()
        let n = image.pixelCount
        image.pixels.withUnsafeMutableBufferPointer { px in
            table.withUnsafeBufferPointer { lut in
                Parallel.forChunks(count: n) { range in
                    for i in range {
                        let rgb = SIMD3(px[4 * i], px[4 * i + 1], px[4 * i + 2])
                        let out = apply(rgb, lut: lut)
                        px[4 * i] = out.x; px[4 * i + 1] = out.y; px[4 * i + 2] = out.z
                    }
                }
            }
        }
    }

    func apply(_ rgb: SIMD3<Float>, lut: UnsafeBufferPointer<Float>) -> SIMD3<Float> {
        let below = rgb.replacing(with: 0, where: rgb .> 0), light = rgb - below
        let lms = Self.toLMS * light
        var lab = Oklab.m2 * SIMD3(Oklab.cbrt(lms.x), Oklab.cbrt(lms.y), Oklab.cbrt(lms.z))
        let c = (lab.y * lab.y + lab.z * lab.z).squareRoot()
        guard c > 1e-6 else { return rgb }
        let w = thresholdWeight(c)
        guard w > 0 else { return rgb }
        var h = atan2f(lab.z, lab.y) * 180 / .pi
        if h < 0 { h += 360 }
        let n = Self.lutSize
        let x = h * Float(Self.lutPerDegree)
        let i0 = min(Int(x), n - 1), f = x - Float(i0), i1 = (i0 + 1) % n
        func at(_ curve: Int) -> Float { lut[curve * n + i0] + (lut[curve * n + i1] - lut[curve * n + i0]) * f }
        let gain = 1 + (at(0) - 1) * w
        let newHue = (h + at(1) * w) * .pi / 180
        let stops = at(2) * min(11.2 * c / max(lab.x, 0.05), 3) * w
        let k = exp2f(stops / 3)   // scaling light by 2^stops scales every Oklab coordinate by its cube root
        let newC = max(c * gain, 0) * k
        lab = SIMD3(lab.x * k, newC * cosf(newHue), newC * sinf(newHue))
        let l = Oklab.m2Inv * lab
        return Self.fromLMS * (l * l * l) + Self.adjusted(below, light: light, saturation: gain, brightness: k * k * k)
    }

    /// What's below black, which loses its color and changes in brightness as the pixel's light
    /// does, but less the more it outweighs the light: next to none, that has no color to go by.
    private static func adjusted(_ below: SIMD3<Float>, light: SIMD3<Float>, saturation: Float, brightness: Float) -> SIMD3<Float> {
        let gray = SIMD3(repeating: (RGBSpace.rec2020.luminance * below).sum())
        let all = (gray + (below - gray) * min(saturation, 1)) * brightness
        return below + (all - below) * (light.max() / (light.max() - below.min()))
    }
}
