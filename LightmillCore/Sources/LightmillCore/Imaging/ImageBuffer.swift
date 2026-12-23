import Foundation

/// A floating-point RGBA image in Lightmill's working space: linear Rec.2020, D65 white,
/// scene-referred (values above 1 are normal and are not clipped).
///
/// Pixels are stored interleaved, four floats per pixel. Alpha is carried along but
/// modules treat it as opaque.
public struct ImageBuffer: Sendable, Equatable {
    public private(set) var width: Int
    public private(set) var height: Int
    public var pixels: [Float]

    public init(width: Int, height: Int, pixels: [Float]) {
        precondition(pixels.count == width * height * 4, "pixel count does not match size")
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    public init(width: Int, height: Int, fill: SIMD4<Float> = SIMD4(0, 0, 0, 1)) {
        self.width = width
        self.height = height
        var px = [Float](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            px[4 * i] = fill.x; px[4 * i + 1] = fill.y; px[4 * i + 2] = fill.z; px[4 * i + 3] = fill.w
        }
        self.pixels = px
    }

    public var pixelCount: Int { width * height }

    /// Whether red, green and blue are the same number in every pixel. In a color photo the
    /// first few aren't.
    var hasEqualChannels: Bool {
        pixels.withUnsafeBufferPointer { px in
            stride(from: 0, to: px.count, by: 4).allSatisfy { px[$0] == px[$0 + 1] && px[$0] == px[$0 + 2] }
        }
    }

    public func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
        let i = 4 * (y * width + x)
        return SIMD3(pixels[i], pixels[i + 1], pixels[i + 2])
    }

    public mutating func setRGB(_ x: Int, _ y: Int, _ v: SIMD3<Float>) {
        let i = 4 * (y * width + x)
        pixels[i] = v.x; pixels[i + 1] = v.y; pixels[i + 2] = v.z
    }

    /// Applies `transform` to every pixel's RGB, in parallel.
    public mutating func mapRGB(_ transform: (SIMD3<Float>) -> SIMD3<Float>) {
        let n = pixelCount
        pixels.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            Parallel.forChunks(count: n) { range in
                for i in range {
                    let p = base + 4 * i
                    let out = transform(SIMD3(p[0], p[1], p[2]))
                    p[0] = out.x; p[1] = out.y; p[2] = out.z
                }
            }
        }
    }

    /// Box-filter downscale by an integer factor. Used to build previews.
    public func downscaled(by factor: Int) -> ImageBuffer {
        guard factor > 1 else { return self }
        let w = max(1, width / factor), h = max(1, height / factor)
        var out = [Float](repeating: 0, count: w * h * 4)
        let inv = 1 / Float(factor * factor)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: h) { rows in
                    for y in rows {
                        for x in 0..<w {
                            var acc = SIMD4<Float>(repeating: 0)
                            for dy in 0..<factor {
                                let row = (y * factor + dy) * width
                                for dx in 0..<factor {
                                    let p = s + 4 * (row + x * factor + dx)
                                    acc += SIMD4(p[0], p[1], p[2], p[3])
                                }
                            }
                            acc *= inv
                            let q = d + 4 * (y * w + x)
                            q[0] = acc.x; q[1] = acc.y; q[2] = acc.z; q[3] = acc.w
                        }
                    }
                }
            }
        }
        return ImageBuffer(width: w, height: h, pixels: out)
    }

    /// Downscales so that the long edge is at most `maxEdge` pixels.
    public func fitting(maxEdge: Int) -> ImageBuffer {
        let factor = Int((Double(max(width, height)) / Double(maxEdge)).rounded(.up))
        return downscaled(by: factor)
    }
}

/// Small helpers for data-parallel loops.
public enum Parallel {
    /// Splits `0..<count` into chunks and runs `body` on them concurrently.
    public static func forChunks(count: Int, minChunk: Int = 2048, _ body: (Range<Int>) -> Void) {
        guard count > 0 else { return }
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let chunks = max(1, min(cores * 4, count / max(1, minChunk)))
        if chunks == 1 { body(0..<count); return }
        let size = (count + chunks - 1) / chunks
        DispatchQueue.concurrentPerform(iterations: chunks) { c in
            let lo = c * size
            let hi = min(count, lo + size)
            if lo < hi { body(lo..<hi) }
        }
    }
}
