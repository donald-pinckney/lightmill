import Foundation

/// Local contrast: brings out detail and texture without halos around strong edges.
///
/// A local Laplacian filter (`LocalLaplacian`) on lightness (CIE L*, from the pixel's
/// luminance). Around each reference lightness, differences smaller than about `sigma` are
/// amplified by 1 + `detailGain` × detail, and larger ones (edges) pass unchanged; that's
/// what keeps halos away. The coarsest level is the input's own. The new lightness scales
/// the pixel's RGB (hue and saturation kept).
///
/// Only darktable's default mode (local Laplacian) is rendered; its highlights, shadows
/// and midtone range at their defaults (all 213 of the user's local contrast edits but
/// one), and the detail amount at any setting.
public struct LocalContrastModule: Tool, PyramidTool {
    public static let displayName = localized("Local Contrast", comment: "A module (editing tool)")

    /// 0 bilateral grid, 1 local Laplacian (darktable's default).
    public var mode: Int32 = 1
    /// Highlights (local Laplacian mode); darktable stores it in `sigma_r`.
    public var highlights: Float = 0.5
    /// Shadows (local Laplacian mode); darktable stores it in `sigma_s`.
    public var shadows: Float = 0.5
    /// Extra local contrast: 0.25 shows as 125% in darktable.
    public var detail: Float = 0.25
    /// Midtone range.
    public var midtoneRange: Float = 0.5

    public init() {}

    public static let tool = ToolID.localContrast
    /// Not stored: darktable's mode, highlights, shadows and midtone range, which Lightmill
    /// doesn't render.
    public static let format: [ToolSetting<Self>] = [.number("detail", \.detail)]
    public static var maskStart: Self { var m = Self(); m.detail = 0; return m }

    public var unsupportedFeatures: [String] {
        var out: [String] = []
        if mode != 1 { out.append(localized("bilateral grid mode (rendered as local Laplacian)", comment: "Part of a note about a darktable edit")) }
        if abs(highlights - 0.5) > 0.005 || abs(shadows - 0.5) > 0.005 { out.append(localized("highlights and shadows other than 50%", comment: "Part of a note about a darktable edit")) }
        if abs(midtoneRange - 0.5) > 0.005 { out.append(localized("midtone range other than 0.5", comment: "Part of a note about a darktable edit")) }
        return out
    }

    // MARK: - Filter constants

    /// How much detail is multiplied by: 1 + detailGain × detail for small differences.
    /// Measured against darktable 5.6 on nine of the user's local contrast edits: the
    /// spread of L* in two detail bands (about 2–6 and 6–24 px at 1200 px) matches
    /// darktable's at 1.63 and 1.73.
    public static let detailGain: Float = 1.7
    /// Differences in L* (0…1) below about this are detail; above it, edges.
    public static let sigma: Float = 0.12
    package static let filter = LocalLaplacian(from: 0, to: 1, count: 10, coarsest: 1.0 / 24)

    public func reach(longEdge: Float) -> Int { detail == 0 ? 0 : Self.filter.reach(longEdge: longEdge) }

    /// What `LocalLaplacian.levels` goes by. It runs after Crop.
    package static func longEdge(width: Int, height: Int, context: RenderContext) -> Float {
        context.wholeCroppedLongEdge ?? context.wholeImageLongEdge ?? Float(max(width, height))
    }

    // MARK: - Processing

    public func process(_ image: inout ImageBuffer, context: RenderContext) { _ = process(&image, context: context, coarse: nil) }

    func process(_ image: inout ImageBuffer, context: RenderContext, coarse: CoarseLevels?) -> Plane? {
        guard detail != 0, image.width > 1, image.height > 1 else { return nil }
        let w = image.width, h = image.height, n = w * h
        let space = RGBSpace.rec2020
        let lum = space.luminance

        // Lightness, 0…1.
        var lightness = [Float](repeating: 0, count: n)
        image.pixels.withUnsafeBufferPointer { px in
            lightness.withUnsafeMutableBufferPointer { out in
                Parallel.forChunks(count: n) { range in
                    for i in range {
                        let y = max(px[4 * i] * lum.x + px[4 * i + 1] * lum.y + px[4 * i + 2] * lum.z, 0)
                        out[i] = Self.lightness(y)
                    }
                }
            }
        }

        let gain = 1 + Self.detailGain * detail
        let levels = Self.filter.levels(longEdge: Self.longEdge(width: w, height: h, context: context))
        let (filtered, change) = Self.filter.apply(to: lightness, width: w, height: h, levels: levels, coarse: coarse) { g in
            lightness.mappedInParallel { Self.remap($0, g, gain: gain) }
        }

        // Scale RGB by the change in luminance.
        image.pixels.withUnsafeMutableBufferPointer { px in
            filtered.withUnsafeBufferPointer { l in
                lightness.withUnsafeBufferPointer { l0 in
                    Parallel.forChunks(count: n) { range in
                        for i in range {
                            let before = Self.luminance(l0[i]), after = Self.luminance(max(l[i], 0))
                            guard before > 1e-6 else { continue }
                            let k = after / before
                            px[4 * i] *= k; px[4 * i + 1] *= k; px[4 * i + 2] *= k
                        }
                    }
                }
            }
        }
        return change
    }

    /// CIE L* / 100 from luminance (1 = white), and back.
    static func lightness(_ y: Float) -> Float {
        y > 216.0 / 24389 ? 1.16 * cbrtf(y) - 0.16 : y * (24389.0 / 27) / 100
    }

    static func luminance(_ l: Float) -> Float {
        l > 0.08 ? powf((l + 0.16) / 1.16, 3) : l * 100 * 27 / 24389
    }

    /// The remapping for reference lightness `g`: differences up to about sigma
    /// multiplied by `gain`, fading to unchanged for edges.
    @inline(__always) static func remap(_ i: Float, _ g: Float, gain: Float) -> Float {
        let d = i - g
        return g + d * (1 + (gain - 1) * expf(-d * d / (2 * sigma * sigma)))
    }
}
