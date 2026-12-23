import Foundation

/// What a step does to where pixels are, worked out for one image size: how the GPU
/// renderer runs Orientation, Crop, Lens Correction and Rotate & Perspective.
public enum PixelGeometry: Sendable {
    /// Everything stays where it is.
    case nothing
    case move(PixelMove)
    case warp(PixelWarp)

    /// Nil if it's the input's.
    package var outputSize: (width: Int, height: Int)? {
        switch self {
        case .nothing: return nil
        case .move(let move): return (move.width, move.height)
        case .warp(let warp): return (warp.width, warp.height)
        }
    }

    /// Where an output pixel comes from. (Green's place, where a lens splits the colors.)
    func input(_ p: (x: Double, y: Double)) -> (x: Double, y: Double) {
        switch self {
        case .nothing: return p
        case .move(let m):
            return (Double(m.origin.x) + p.x * Double(m.right.x) + p.y * Double(m.down.x),
                    Double(m.origin.y) + p.x * Double(m.right.y) + p.y * Double(m.down.y))
        case .warp(let warp): return warp.sample(p.x, p.y).green
        }
    }

    /// Where an input pixel ends up: the other way around. Not a number if it ends up nowhere.
    func output(_ p: (x: Double, y: Double)) -> (x: Double, y: Double) {
        switch self {
        case .nothing: return p
        case .move(let m):
            let x = p.x - Double(m.origin.x), y = p.y - Double(m.origin.y)
            return (x * Double(m.right.x) + y * Double(m.right.y), x * Double(m.down.x) + y * Double(m.down.y))
        case .warp(let warp):
            // Newton's method, from where it would be if the warp only shifted the picture.
            // The maps are smooth and close to that, so a few steps do.
            let middle = (x: Double(warp.width) / 2, y: Double(warp.height) / 2), from = input(middle)
            var q = (x: middle.x + p.x - from.x, y: middle.y + p.y - from.y)
            for _ in 0..<20 {
                let at = input(q), right = input((q.x + 1, q.y)), down = input((q.x, q.y + 1))
                let e = (x: p.x - at.x, y: p.y - at.y)
                if abs(e.x) < 1e-4, abs(e.y) < 1e-4 { return q }
                let a = right.x - at.x, b = down.x - at.x, c = right.y - at.y, d = down.y - at.y, det = a * d - b * c
                q = (q.x + (d * e.x - b * e.y) / det, q.y + (a * e.y - c * e.x) / det)
            }
            return (.nan, .nan)
        }
    }
}

public extension PipelineStep {
    /// This step's geometry on an image of this size; nil when the step isn't (only)
    /// geometry: any other module, or one blended with its input.
    func geometry(inputWidth w: Int, inputHeight h: Int, context: RenderContext) -> PixelGeometry? {
        guard opacity == nil else { return nil }
        switch module {
        case let m as FlipModule:
            return m.move(inputWidth: w, inputHeight: h, context: context).map(PixelGeometry.move) ?? .nothing
        case let m as CropModule:
            return m.move(inputWidth: w, inputHeight: h).map(PixelGeometry.move) ?? .nothing
        case let m as WarpChain:
            return .warp(WarpChain.pixelWarp(m.parts, inputWidth: w, inputHeight: h))
        case is any WarpModule:
            let parts = WarpChain.parts(self)
            return parts.isEmpty ? .nothing : .warp(WarpChain.pixelWarp(parts, inputWidth: w, inputHeight: h))
        case let step as PieceGeometry:
            return step.geometry
        default:
            return nil
        }
    }
}

/// Whole pixels moved: a flip, a quarter turn or a crop. Output (x, y) is the input's pixel
/// at `origin + x · right + y · down`.
public struct PixelMove: Hashable, Sendable {
    public struct Step: Hashable, Sendable { public var x, y: Int }
    public var width, height: Int
    public var origin, right, down: Step

    init(width: Int, height: Int, origin: (Int, Int) = (0, 0), right: (Int, Int) = (1, 0), down: (Int, Int) = (0, 1)) {
        (self.width, self.height) = (width, height)
        (self.origin, self.right, self.down) = (Step(x: origin.0, y: origin.1), Step(x: right.0, y: right.1), Step(x: down.0, y: down.1))
    }

    /// The input's pixels that these of the output are.
    func input(_ part: PixelRect) -> PixelRect {
        func at(_ x: Int, _ y: Int) -> (x: Int, y: Int) { (origin.x + x * right.x + y * down.x, origin.y + x * right.y + y * down.y) }
        return PixelRect(at(part.x0, part.y0), at(part.x1 - 1, part.y1 - 1))
    }

    /// Where these pixels of the input end up, which can be outside of the output.
    func output(_ part: PixelRect) -> PixelRect {
        func at(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
            let x = x - origin.x, y = y - origin.y
            return (x * right.x + y * right.y, x * down.x + y * down.y)
        }
        return PixelRect(at(part.x0, part.y0), at(part.x1 - 1, part.y1 - 1))
    }

    /// The same turn or flip, of only this part of an input.
    func on(x: Range<Int>, y: Range<Int>) -> PixelMove {
        PixelMove(width: right.x == 0 ? y.count : x.count, height: right.x == 0 ? x.count : y.count,
                  origin: (right.x + down.x < 0 ? x.upperBound - 1 : x.lowerBound, right.y + down.y < 0 ? y.upperBound - 1 : y.lowerBound),
                  right: (right.x, right.y), down: (down.x, down.y))
    }
}

/// Whole pixels of an image, from one corner up to the other.
struct PixelRect: Hashable, Sendable {
    var x0, y0, x1, y1: Int
    var width: Int { x1 - x0 }
    var height: Int { y1 - y0 }
    var longEdge: Int { max(width, height) }
}

extension PixelRect {
    /// From one corner's pixel to the other's, whichever way.
    init(_ a: (x: Int, y: Int), _ b: (x: Int, y: Int)) {
        self.init(x0: min(a.x, b.x), y0: min(a.y, b.y), x1: max(a.x, b.x) + 1, y1: max(a.y, b.y) + 1)
    }
}

extension ImageBuffer {
    func moved(_ move: PixelMove) -> ImageBuffer {
        var out = [Float](repeating: 0, count: move.width * move.height * 4)
        let w = width, step = 4 * (move.right.y * w + move.right.x)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: move.height, minChunk: 16) { rows in
                    for y in rows {
                        var p = s + 4 * ((move.origin.y + y * move.down.y) * w + move.origin.x + y * move.down.x), q = d + 4 * y * move.width
                        if step == 4 {
                            q.update(from: p, count: 4 * move.width)
                            continue
                        }
                        for x in 0..<move.width {
                            if x > 0 { p += step }
                            q[0] = p[0]; q[1] = p[1]; q[2] = p[2]; q[3] = p[3]
                            q += 4
                        }
                    }
                }
            }
        }
        return ImageBuffer(width: move.width, height: move.height, pixels: out)
    }
}

/// An image made by looking every output pixel up somewhere in the input, in between its
/// pixels (`ImageBuffer.warped`).
public struct PixelWarp: Sendable {
    public var width, height: Int
    /// Output pixel (index coordinates) → where its channels come from.
    public var sample: @Sendable (Double, Double) -> WarpSample

    public init(width: Int, height: Int, sample: @escaping @Sendable (Double, Double) -> WarpSample) {
        self.width = width; self.height = height; self.sample = sample
    }
}

/// A warp worked out at a grid of points, for the GPU to fill in between them.
///
/// Lens and perspective maps are smooth, so cubic interpolation from a grid is within a
/// few thousandths of a pixel of working each one out (WarpGridTests). That leaves one
/// definition of every warp, the CPU's, in double precision; the GPU has only floats,
/// which hold a position in a large photo to a thousandth of a pixel at best. For the same
/// reason a node holds how far away its source is, not where.
public struct WarpGrid: Sendable {
    /// Pixels between nodes: 16, or less so a small image still has at least 128 across. (A
    /// warp bends as much over a small image as over a large one, in fewer pixels.)
    public let spacing: Int
    /// Floats per node: green's offset from the output pixel (x, y), the gain, unused, then
    /// red's and blue's offsets from green's.
    public static let floatsPerNode = 8

    /// The nodes start one before the image's corner and end past its far edges, so every
    /// pixel has the four around it in each direction that the interpolation reads.
    public let columns, rows: Int
    public let values: [Float]
    /// Red and blue come from somewhere else than green (lateral chromatic aberration).
    public let splitsColors: Bool

    public init(_ warp: PixelWarp) {
        var g = 16
        while g > 1, max(warp.width, warp.height) < 128 * g { g /= 2 }
        let columns = (warp.width - 1) / g + 4, rows = (warp.height - 1) / g + 4
        var values = [Float](repeating: 0, count: columns * rows * Self.floatsPerNode)
        values.withUnsafeMutableBufferPointer { out in
            let base = out.baseAddress!
            Parallel.forChunks(count: rows, minChunk: 4) { range in
                for j in range {
                    for i in 0..<columns {
                        let x = Double((i - 1) * g), y = Double((j - 1) * g)
                        let s = warp.sample(x, y)
                        let v = base + (j * columns + i) * Self.floatsPerNode
                        v[0] = Float(s.green.x - x); v[1] = Float(s.green.y - y); v[2] = s.gain
                        v[4] = Float(s.red.x - s.green.x); v[5] = Float(s.red.y - s.green.y)
                        v[6] = Float(s.blue.x - s.green.x); v[7] = Float(s.blue.y - s.green.y)
                    }
                }
            }
        }
        spacing = g; self.columns = columns; self.rows = rows; self.values = values
        splitsColors = stride(from: 0, to: values.count, by: Self.floatsPerNode).contains { i in
            values[i + 4] != 0 || values[i + 5] != 0 || values[i + 6] != 0 || values[i + 7] != 0
        }
    }

    /// The map as the GPU's `warp` kernel works it out, for one output pixel.
    public func sample(_ x: Int, _ y: Int) -> WarpSample {
        let g = spacing
        func weights(_ t: Double) -> [Double] { let w = ImageBuffer.cubicWeights(t); return [w.0, w.1, w.2, w.3] }
        let wx = weights(Double(x % g) / Double(g)), wy = weights(Double(y % g) / Double(g))
        var v = [Double](repeating: 0, count: Self.floatsPerNode)
        for j in 0..<4 {
            for i in 0..<4 {
                let node = ((y / g + j) * columns + x / g + i) * Self.floatsPerNode
                for k in 0..<Self.floatsPerNode { v[k] += wx[i] * wy[j] * Double(values[node + k]) }
            }
        }
        let green = (x: Double(x) + v[0], y: Double(y) + v[1])
        return WarpSample(red: (green.x + v[4], green.y + v[5]), green: green, blue: (green.x + v[6], green.y + v[7]),
                          gain: Float(v[2]))
    }
}

/// Where points of the finished photo are on the photo as decoded, and the other way: a mask is
/// drawn on the one, and its handles are on the other.
///
/// Points are fractions of each one's width and height, from the top left corner, and can be
/// outside of it.
public struct PointMap: Sendable {
    private let steps: [PixelGeometry]
    /// The two pictures' sizes, in pixels.
    let photo, finished: SIMD2<Double>

    /// - Parameters:
    ///   - width, height: the photo's as decoded, at any scale.
    public init(_ graph: EditGraph, width: Int, height: Int, context: RenderContext) {
        let plan = Pipeline.plan(graph, for: context)
        var size = (width: width, height: height)
        steps = plan.through(plan.steps.last?.type.frame ?? [], size: &size, context: context)
        (photo, finished) = (SIMD2(Double(width), Double(height)), SIMD2(Double(size.width), Double(size.height)))
    }

    /// Where a point of the finished photo comes from.
    public func onPhoto(_ point: SIMD2<Double>) -> SIMD2<Double> {
        let pixel = point * finished - 0.5
        let p = steps.reversed().reduce((x: pixel.x, y: pixel.y)) { $1.input($0) }
        return (SIMD2(p.x, p.y) + 0.5) / photo
    }

    /// Where a point of the photo as decoded ends up. Nil if that's nowhere: too far outside for
    /// a perspective that's corrected, say.
    public func onFinished(_ point: SIMD2<Double>) -> SIMD2<Double>? {
        let pixel = point * photo - 0.5
        let p = steps.reduce((x: pixel.x, y: pixel.y)) { $1.output($0) }
        return p.x.isFinite && p.y.isFinite ? (SIMD2(p.x, p.y) + 0.5) / finished : nil
    }
}
