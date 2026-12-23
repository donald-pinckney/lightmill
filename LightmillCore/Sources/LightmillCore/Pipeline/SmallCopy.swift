import Foundation

/// A small copy of the whole photo, for a zoomed-in piece of it (`RegionRender`).
///
/// Local Contrast and Highlights & Shadows compare areas as large as an eighth of the photo,
/// so a piece on its own would need most of the photo around it, at full size. What they do to
/// such large areas is as clear from a small copy: the edit runs on that too, and the piece
/// takes only what its filters did to the coarsest levels from there (`CoarseLevels`).
///
/// Each of its pixels is a single one of the photo's, not an average. The filters work on
/// brightness as we see it, and an area's average light isn't its average brightness: with
/// averages, trees and other fine texture came out up to 13 levels (of 255) lighter or darker
/// than in a whole render. The pixel comes from a random place in the area it stands for, as
/// evenly spaced ones would all fall on the same part of a pattern of stripes.
public struct SmallCopy: Sendable {
    public struct Size: Hashable, Sendable {
        public let width, height: Int
        /// Its pixels are `1 << halvings` of the piece's apart.
        let halvings: Int
        /// The scale the piece is rendered at, in its pixels per pixel of the photo.
        let scale: Double

        /// For a piece rendered at `scale`. Nil if the photo itself isn't longer than `longest`
        /// there.
        init?(sourceWidth: Int, sourceHeight: Int, scale: Double, longest: Int) {
            let long = Double(max(sourceWidth, sourceHeight)) * scale
            var halvings = 0
            while long / Double(1 << halvings) > Double(longest) { halvings += 1 }
            guard halvings > 0 else { return nil }
            let shrink = scale / Double(1 << halvings)
            width = max(1, Int((Double(sourceWidth) * shrink).rounded()))
            height = max(1, Int((Double(sourceHeight) * shrink).rounded()))
            (self.halvings, self.scale) = (halvings, scale)
        }
    }

    /// The most pixels along its long edge, and more than half of them: 24 MB as floats.
    package static let longest = 1500
    /// The finest levels of its own pyramids aren't used: single pixels say little about an
    /// area until there are some of them.
    package static let unusedLevels = 4

    /// Where in one level of the copy's pyramids the samples of a piece's coarsest level are.
    package struct Place: Hashable, Sendable {
        package var stepX, firstX, stepY, firstY: Float
    }

    public let size: Size
    public let image: ImageBuffer

    public init(of source: ImageBuffer, size: Size) {
        self.init(size, sourceWidth: source.width, sourceHeight: source.height) { source.rgb($0, $1) }
    }

    /// From a compactly held photo, as the editor has it.
    public init(of source: CompactImage, size: Size) {
        self.init(size, sourceWidth: source.width, sourceHeight: source.height) { source.rgb($0, $1) }
    }

    private init(_ size: Size, sourceWidth sw: Int, sourceHeight sh: Int, pixel: (Int, Int) -> SIMD3<Float>) {
        self.size = size
        let kx = Double(sw) / Double(size.width), ky = Double(sh) / Double(size.height)
        // A piece at less than full size is made of averages, so these are averages of as much.
        let across = 1 / size.scale
        func span(_ center: Double, _ length: Int) -> Range<Int> {
            let from = min(max(Int((center - across / 2).rounded()), 0), length - 1)
            return from..<min(max(Int((center + across / 2).rounded()), from + 1), length)
        }
        var image = ImageBuffer(width: size.width, height: size.height)
        image.pixels.withUnsafeMutableBufferPointer { out in
            let out = out.baseAddress!
            Parallel.forChunks(count: size.height, minChunk: 8) { rows in
                for y in rows {
                    for x in 0..<size.width {
                        let place = Self.place(x, y)
                        let cx = (Double(x) + place.x) * kx, cy = (Double(y) + place.y) * ky
                        var sum = SIMD3<Float>()
                        if across == 1 {
                            sum = pixel(min(Int(cx), sw - 1), min(Int(cy), sh - 1))
                        } else {
                            let columns = span(cx, sw), lines = span(cy, sh)
                            for line in lines { for column in columns { sum += pixel(column, line) } }
                            sum /= Float(columns.count * lines.count)
                        }
                        let q = out + 4 * (y * size.width + x)
                        q[0] = sum.x; q[1] = sum.y; q[2] = sum.z; q[3] = 1
                    }
                }
            }
        }
        self.image = image
    }

    /// Where in the area it stands for a pixel comes from, 0..<1 each way: at random, but the
    /// same each time, so that a render can be repeated.
    static func place(_ x: Int, _ y: Int) -> (x: Double, y: Double) {
        var h = UInt32(truncatingIfNeeded: x) &* 73_856_093 ^ UInt32(truncatingIfNeeded: y) &* 19_349_663
        h ^= h >> 13
        h = h &* 0x5bd1_e995
        h ^= h >> 15
        return (Double(h & 0xffff) / 65536, Double(h >> 16) / 65536)
    }
}

/// How the pyramid of a filter ends when a piece of a photo is rendered with a small copy of the
/// whole one.
enum CoarseLevels {
    /// In the small copy: the filter also tells what it did, from this level on.
    case tell(level: Int)
    /// In the piece: its pyramid ends at this level, which gets what the filter did to the small
    /// copy there.
    case take(Plane, at: SmallCopy.Place, level: Int)
}

/// A tool made of a local Laplacian filter, whose coarsest levels can come from a small copy.
protocol PyramidTool: Tool {
    static var filter: LocalLaplacian { get }
    /// As `process(_:context:)`. Gives what the filter did, if `coarse` asks for it.
    func process(_ image: inout ImageBuffer, context: RenderContext, coarse: CoarseLevels?) -> Plane?
}

extension ImageBuffer {
    /// `warped`, but from the nearest pixel of this image, for a small copy: a mix of several
    /// would be an average again.
    func warpedToNearest(_ warp: PixelWarp) -> ImageBuffer {
        var out = ImageBuffer(width: warp.width, height: warp.height)
        let w = Double(width), h = Double(height), edge = Self.warpEdge
        out.pixels.withUnsafeMutableBufferPointer { dst in
            let dst = dst.baseAddress!
            pixels.withUnsafeBufferPointer { src in
                let src = src.baseAddress!
                Parallel.forChunks(count: warp.height, minChunk: 8) { rows in
                    for y in rows {
                        for x in 0..<warp.width {
                            let s = warp.sample(Double(x), Double(y)), q = dst + 4 * (y * warp.width + x)
                            func nearest(_ p: (x: Double, y: Double), _ c: Int) -> Float {
                                guard p.x > -edge, p.y > -edge, p.x < w - 1 + edge, p.y < h - 1 + edge else { return 0 }
                                let i = Int(min(max((p.y + 0.5).rounded(.down), 0), h - 1)) * width + Int(min(max((p.x + 0.5).rounded(.down), 0), w - 1))
                                return src[4 * i + c]
                            }
                            q[0] = nearest(s.red, 0) * s.gain
                            q[1] = nearest(s.green, 1) * s.gain
                            q[2] = nearest(s.blue, 2) * s.gain
                            q[3] = nearest(s.green, 3)
                        }
                    }
                }
            }
        }
        return out
    }
}
