import Foundation

/// Rebuilds the channels a sensor clipped, before the raw is converted out of the
/// camera's RGB.
///
/// Where a highlight blows, each colour channel saturates at its own level, the most
/// sensitive (usually green) first. Clipping everything at the first channel's level
/// turns blown areas a flat white that the white balance then tints (blue under tungsten,
/// magenta where only green clipped). Instead, a clipped channel is estimated from the
/// channels at the same pixel that didn't clip (the "opposed" ones), assuming the light
/// there has the colour of the unclipped surroundings of the clipped areas.
///
/// The method is Lightmill's own, written from the idea darktable's "inpaint opposed" mode
/// describes in its manual (clipped photosites filled from the opposite colours, with a
/// colour correction taken from around the clipped areas), not from its code:
///
/// 1. A channel is clipped at a pixel when it's within 1% of its saturation level
///    (demosaicing softens the edge a little).
/// 2. The colour of the light: summed over the unclipped pixels within a small radius
///    of a clipped one (0.15% of the long edge, so a proxy and the full raw agree), each
///    channel's share of the total, `ratio` (1 for neutral).
/// 3. At a pixel with clipped channels, the level of light, L, is what the unclipped
///    channels say (the mean of value/ratio over them); where all three clipped, the
///    lowest level consistent with all three (the largest value/ratio). Each clipped
///    channel becomes at least L × its ratio. Unclipped channels are never changed.
///
/// Pixels are camera RGB with camera-reference white balance (neutral = equal values),
/// as LibRaw delivers them unclipped; `clip` is each channel's saturation level there.
public enum HighlightReconstruction {
    public struct Result: Equatable, Sendable {
        /// Fraction of pixels with at least one channel clipped.
        public var clippedFraction: Double
        /// The light's colour around the clipped areas, per channel (mean 1).
        public var ratio: SIMD3<Float>
    }

    /// Channels within this fraction of their saturation level count as clipped.
    public static let threshold: Float = 0.99

    @discardableResult
    public static func reconstruct(_ image: inout ImageBuffer, clip: SIMD3<Float>) -> Result {
        let w = image.width, h = image.height, n = w * h
        let limit = clip * threshold
        guard n > 0, limit.min() > 0 else { return Result(clippedFraction: 0, ratio: SIMD3(repeating: 1)) }

        // 1. Which pixels have a clipped channel.
        var clipped = [UInt8](repeating: 0, count: n)
        var count = 0
        image.pixels.withUnsafeBufferPointer { px in
            for i in 0..<n {
                let p = 4 * i
                if px[p] >= limit.x || px[p + 1] >= limit.y || px[p + 2] >= limit.z { clipped[i] = 1; count += 1 }
            }
        }
        guard count > 0 else { return Result(clippedFraction: 0, ratio: SIMD3(repeating: 1)) }

        // 2. The light's colour, from the unclipped pixels near clipped ones.
        let radius = max(1, Int((Float(max(w, h)) * 0.0015).rounded()))
        let near = dilate(clipped, width: w, height: h, radius: radius)
        var sum = SIMD3<Double>(repeating: 0)
        image.pixels.withUnsafeBufferPointer { px in
            for i in 0..<n where near[i] != 0 && clipped[i] == 0 {
                let p = 4 * i
                sum += SIMD3(Double(max(px[p], 0)), Double(max(px[p + 1], 0)), Double(max(px[p + 2], 0)))
            }
        }
        var ratio = SIMD3<Float>(repeating: 1)
        if sum.min() > 0 { ratio = SIMD3<Float>(sum / (sum.sum() / 3)) }

        // 3. Rebuild the clipped channels.
        image.pixels.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            clipped.withUnsafeBufferPointer { mask in
                Parallel.forChunks(count: n) { range in
                    for i in range where mask[i] != 0 {
                        let p = base + 4 * i
                        let v = SIMD3(p[0], p[1], p[2])
                        let isClipped = v .>= limit
                        let level = v / ratio
                        var L: Float = 0
                        var unclipped: Float = 0
                        for k in 0..<3 where !isClipped[k] { L += level[k]; unclipped += 1 }
                        L = unclipped > 0 ? L / unclipped : level.max()
                        let rebuilt = SIMD3<Float>(repeating: max(L, 0)) * ratio
                        for k in 0..<3 where isClipped[k] { p[k] = max(v[k], rebuilt[k]) }
                    }
                }
            }
        }
        return Result(clippedFraction: Double(count) / Double(n), ratio: ratio)
    }

    /// Marks every pixel within `radius` (a square) of a marked one.
    static func dilate(_ mask: [UInt8], width w: Int, height h: Int, radius r: Int) -> [UInt8] {
        // Rows: distance to the nearest mark along the row, as a running count over a window.
        var rows = [UInt8](repeating: 0, count: mask.count)
        for y in 0..<h {
            var inWindow = 0
            let row = y * w
            for x in 0..<min(r, w) { inWindow += Int(mask[row + x]) }
            for x in 0..<w {
                if x + r < w { inWindow += Int(mask[row + x + r]) }
                if x - r - 1 >= 0 { inWindow -= Int(mask[row + x - r - 1]) }
                rows[row + x] = inWindow > 0 ? 1 : 0
            }
        }
        var out = [UInt8](repeating: 0, count: mask.count)
        for x in 0..<w {
            var inWindow = 0
            for y in 0..<min(r, h) { inWindow += Int(rows[y * w + x]) }
            for y in 0..<h {
                if y + r < h { inWindow += Int(rows[(y + r) * w + x]) }
                if y - r - 1 >= 0 { inWindow -= Int(rows[(y - r - 1) * w + x]) }
                out[y * w + x] = inWindow > 0 ? 1 : 0
            }
        }
        return out
    }
}
