import Foundation

/// Sharpening: an unsharp mask on lightness (CIE L*), the new lightness scaling each
/// pixel's RGB so colours keep their chroma. Binary compatible with darktable's `sharpen`
/// v1.
///
/// The unsharp mask is the classic one: detail `d = L − G_σ * L` (G a Gaussian of σ =
/// `radius` pixels), and `L' = L + amount · sign(d) · max(|d| − threshold, 0)` with L and
/// the threshold in L* units. Measured against darktable 5.6 on step edges, that is its
/// module to 0.06 L*.
///
/// `radius` is in pixels of the full-size photo, scaled with the render (`context.scale`),
/// so a proxy and the original sharpen alike.
public struct SharpenModule: EditModule {
    public static let operation = "sharpen"
    public static let version: Int32 = 1
    public static let displayName = localized("Sharpening", comment: "A module (editing tool)")

    public var radius: Float = 2
    public var amount: Float = 0.5
    public var threshold: Float = 0.5

    public init() {}

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        radius = try r.f32(); amount = try r.f32(); threshold = try r.f32()
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter(); w.f32(radius); w.f32(amount); w.f32(threshold); return w.data
    }

    /// The Gaussian's reach in pixels of a buffer at `scale`.
    public static func kernelRadius(sigma: Float) -> Int { max(1, Int((3 * sigma).rounded(.up))) }

    public func reach(longEdge: Float) -> Int {
        guard amount != 0, radius > 0 else { return 0 }
        return Self.kernelRadius(sigma: radius) + 1
    }

    /// The normalised Gaussian taps for σ (pixels), from −r to r.
    static func taps(sigma: Float) -> [Float] {
        let r = kernelRadius(sigma: sigma)
        var t = (-r...r).map { expf(-Float($0 * $0) / (2 * sigma * sigma)) }
        let sum = t.reduce(0, +)
        for i in t.indices { t[i] /= sum }
        return t
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        let sigma = radius * max(context.scale, 1e-3)
        guard amount != 0, sigma >= 0.05, image.width > 1, image.height > 1 else { return }
        let w = image.width, h = image.height, n = w * h
        let lum = RGBSpace.rec2020.luminance

        // L* (0…100) of each pixel.
        var l = [Float](repeating: 0, count: n)
        image.pixels.withUnsafeBufferPointer { px in
            l.withUnsafeMutableBufferPointer { out in
                Parallel.forChunks(count: n) { range in
                    for i in range {
                        let y = max(px[4 * i] * lum.x + px[4 * i + 1] * lum.y + px[4 * i + 2] * lum.z, 0)
                        out[i] = 100 * LocalContrastModule.lightness(y)
                    }
                }
            }
        }
        let blurred = Self.gaussian(l, width: w, height: h, taps: Self.taps(sigma: sigma))

        let a = amount, t = threshold
        image.pixels.withUnsafeMutableBufferPointer { px in
            l.withUnsafeBufferPointer { l0 in
                blurred.withUnsafeBufferPointer { b in
                    Parallel.forChunks(count: n) { range in
                        for i in range {
                            let d = l0[i] - b[i]
                            let excess = abs(d) - t
                            guard excess > 0 else { continue }
                            let sharpened = l0[i] + a * (d > 0 ? excess : -excess)
                            let before = LocalContrastModule.luminance(l0[i] / 100)
                            guard before > 1e-6 else { continue }
                            let k = LocalContrastModule.luminance(max(sharpened, 0) / 100) / before
                            px[4 * i] *= k; px[4 * i + 1] *= k; px[4 * i + 2] *= k
                        }
                    }
                }
            }
        }
    }

    /// A separable Gaussian blur of one channel, edges repeated.
    static func gaussian(_ input: [Float], width w: Int, height h: Int, taps: [Float]) -> [Float] {
        let r = taps.count / 2
        var tmp = [Float](repeating: 0, count: w * h)
        var out = [Float](repeating: 0, count: w * h)
        input.withUnsafeBufferPointer { src in
            tmp.withUnsafeMutableBufferPointer { dst in
                Parallel.forChunks(count: h, minChunk: 8) { rows in
                    for y in rows {
                        let row = y * w
                        for x in 0..<w {
                            var s: Float = 0
                            for k in -r...r { s += taps[k + r] * src[row + min(max(x + k, 0), w - 1)] }
                            dst[row + x] = s
                        }
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                Parallel.forChunks(count: h, minChunk: 8) { rows in
                    for y in rows {
                        for x in 0..<w {
                            var s: Float = 0
                            for k in -r...r { s += taps[k + r] * src[min(max(y + k, 0), h - 1) * w + x] }
                            dst[y * w + x] = s
                        }
                    }
                }
            }
        }
        return out
    }
}
