import Foundation

/// Highlights, Shadows, Whites and Blacks: four settings that brighten or darken the lighter
/// and darker parts of a photo.
///
/// They make one curve (`Curve`) from brightness to brightness, in EV from middle gray, which
/// always rises, whatever the settings, and leaves middle gray where it is. Applied to each
/// pixel alone, a curve that flattens the highlights would flatten the texture in them too. So
/// it goes through a local Laplacian filter (`LocalLaplacian`): differences smaller than
/// `keptWhole` stay as large as they are, at every scale, and larger ones follow the curve.
///
/// The filter's coarsest level is the average of the curved brightness, not the curve of the
/// average: that one is brighter where the curve flattens, and lifts the land under a bright
/// sky when Highlights goes down.
public struct HighlightsShadowsModule: Tool, PyramidTool {
    public static let displayName = localized("Highlights & Shadows", comment: "A module (editing tool)")

    /// Each −1…1; above 0 is brighter.
    public var highlights: Float = 0
    public var shadows: Float = 0
    public var whites: Float = 0
    public var blacks: Float = 0

    public init() {}

    public static let tool = ToolID.highlightsShadows
    public static let format: [ToolSetting<Self>] = [
        .number("highlights", \.highlights),
        .number("shadows", \.shadows),
        .number("whites", \.whites),
        .number("blacks", \.blacks),
    ]

    package var isNeutral: Bool { highlights == 0 && shadows == 0 && whites == 0 && blacks == 0 }

    // MARK: - The curve

    /// Where a setting changes the curve's slope, as distances from middle gray in EV (it fades
    /// in from `start` to `full` and out from `fade` to `end`), and what the slope becomes with
    /// the setting at either limit.
    private struct Band {
        var start, full, fade, end: Float
        var flattest, steepest: Float

        /// `flattening`: −1…1, below 0 for steeper.
        func logSlope(at distance: Float, flattening: Float) -> Float {
            let weight = smoothstep(start, full, distance) * (1 - smoothstep(fade, end, distance))
            let amount = clamp(flattening, -1, 1)
            return weight * abs(amount) * logf(amount > 0 ? flattest : steepest)
        }
    }

    private static let highlightsBand = Band(start: 0, full: 1.4, fade: 3.5, end: 5.5, flattest: 0.42, steepest: 1.5)
    private static let shadowsBand = Band(start: 0, full: 1.4, fade: 3.2, end: 5.2, flattest: 0.42, steepest: 1.5)
    private static let whitesBand = Band(start: 0.25, full: 2, fade: 6, end: 8, flattest: 0.6, steepest: 1.8)
    private static let blacksBand = Band(start: 0.75, full: 3, fade: 6, end: 8, flattest: 0.6, steepest: 1.8)

    /// How fast the curve rises at `x` EV from middle gray: a product of one positive factor for
    /// each setting, so it can't fall, and at its flattest it's 0.42 × 0.6.
    private func slope(at x: Float) -> Float {
        expf(x > 0
            ? Self.highlightsBand.logSlope(at: x, flattening: -highlights) + Self.whitesBand.logSlope(at: x, flattening: -whites)
            : Self.shadowsBand.logSlope(at: -x, flattening: shadows) + Self.blacksBand.logSlope(at: -x, flattening: blacks))
    }

    /// Brightness for brightness, in EV from middle gray.
    package struct Curve: Sendable {
        /// The table's ends, where the last of the bands end too: beyond them the slope is 1.
        package static let end: Float = 8
        package static let perEV: Float = 32
        package let table: [Float]

        fileprivate init(slope: (Float) -> Float) {
            let half = Int(Self.end * Self.perEV)
            var table = [Float](repeating: 0, count: 2 * half + 1)
            for i in 0..<half {
                let middle = (Float(i) + 0.5) / Self.perEV
                table[half + i + 1] = table[half + i] + slope(middle) / Self.perEV
                table[half - i - 1] = table[half - i] - slope(-middle) / Self.perEV
            }
            self.table = table
        }

        @inline(__always) package func callAsFunction(_ x: Float) -> Float {
            let inside = clamp(x, -Self.end, Self.end), t = (inside + Self.end) * Self.perEV
            let i = min(Int(t), table.count - 2)
            return table[i] + (table[i + 1] - table[i]) * (t - Float(i)) + (x - inside)
        }
    }

    package var curve: Curve { Curve(slope: slope) }

    // MARK: - The filter

    /// References 1 EV apart. Beyond the curve's ends there's nothing to tell apart. It works
    /// on areas up to an eighth of the photo: with a smaller limit, raised shadows look flat,
    /// because larger areas in them come closer together (the maintainer, 2026-12-23).
    package static let filter = LocalLaplacian(from: -Curve.end, to: Curve.end, count: 17, coarsest: 1.0 / 8)

    /// The largest differences that keep their size around a brightness of `x`, in EV. The light
    /// side of a photo spans only 2 to 3 EV, so with the dark side's 0.6 there would be little
    /// left for Highlights to change.
    static func keptWhole(at x: Float) -> Float { 0.6 - 0.3 * smoothstep(-1, 1, x) }

    /// The curve around a reference brightness: differences up to `kept` stay as they are, and
    /// the rest of a larger one follows the curve. It always rises, as the curve does.
    package struct Remap: Sendable {
        package let reference, kept: Float
        /// The curve at the reference, and what to add to it beyond `kept` on either side.
        package let center, above, below: Float
        let curve: Curve

        package init(_ curve: Curve, around reference: Float) {
            let kept = keptWhole(at: reference), center = curve(reference)
            (self.curve, self.reference, self.kept, self.center) = (curve, reference, kept, center)
            above = center + kept - curve(reference + kept)
            below = center - kept - curve(reference - kept)
        }

        @inline(__always) func callAsFunction(_ x: Float) -> Float {
            let d = x - reference
            return abs(d) <= kept ? center + d : curve(x) + (d > 0 ? above : below)
        }
    }

    public func reach(longEdge: Float) -> Int { isNeutral ? 0 : Self.filter.reach(longEdge: longEdge) }

    /// What `LocalLaplacian.levels` goes by. It runs before Crop.
    package static func longEdge(width: Int, height: Int, context: RenderContext) -> Float {
        context.wholeImageLongEdge ?? Float(max(width, height))
    }

    // MARK: - Processing

    package static let middleGray: Float = 0.1845
    /// Darker than this is all the same.
    package static let darkest: Float = 1e-6

    /// EV from middle gray, of each pixel's luminance.
    static func brightness(_ image: ImageBuffer) -> [Float] {
        let lum = RGBSpace.rec2020.luminance
        var out = [Float](repeating: 0, count: image.pixelCount)
        image.pixels.withUnsafeBufferPointer { px in
            out.withUnsafeMutableBufferPointer { out in
                Parallel.forChunks(count: out.count) { range in
                    for i in range {
                        let y = px[4 * i] * lum.x + px[4 * i + 1] * lum.y + px[4 * i + 2] * lum.z
                        out[i] = log2f(max(darkest, y) / middleGray) // In this order, `darkest` if y isn't a number.
                    }
                }
            }
        }
        return out
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) { _ = process(&image, context: context, coarse: nil) }

    func process(_ image: inout ImageBuffer, context: RenderContext, coarse: CoarseLevels?) -> Plane? {
        guard !isNeutral, image.width > 1, image.height > 1 else { return nil }
        let w = image.width, h = image.height
        let before = Self.brightness(image), curve = curve
        let levels = Self.filter.levels(longEdge: Self.longEdge(width: w, height: h, context: context))
        let (after, change) = Self.filter.apply(to: before, width: w, height: h, levels: levels, averages: before.mappedInParallel { curve($0) }, coarse: coarse) {
            let remap = Remap(curve, around: $0)
            return before.mappedInParallel { remap($0) }
        }
        // The change scales the pixel's RGB, so its color stays.
        image.pixels.withUnsafeMutableBufferPointer { px in
            Parallel.forChunks(count: before.count) { range in
                for i in range {
                    let k = exp2f(after[i] - before[i])
                    px[4 * i] *= k; px[4 * i + 1] *= k; px[4 * i + 2] *= k
                }
            }
        }
        return change
    }
}
