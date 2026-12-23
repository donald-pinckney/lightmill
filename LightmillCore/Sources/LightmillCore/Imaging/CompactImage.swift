import Foundation

/// An image held compactly: RGB as 16-bit floats, 6 bytes a pixel instead of
/// `ImageBuffer`'s 16. For keeping a large decode in memory, such as the full-resolution
/// original the editor zooms into (a 24 MP raw: about 145 MB instead of 385 MB).
///
/// Half floats, not 16-bit integers, because the data is scene-referred: values above 1
/// (highlights) and slightly below 0 (colours outside the gamut) survive. Precision is
/// 11 significant bits, about 0.05% relative, far finer than any edit or display shows.
/// Alpha isn't kept; it comes back as 1.
///
/// Conversions use the hardware (`Float16`) where Swift has it: Apple silicon, iOS and
/// Linux. Intel Macs, where it doesn't exist, use an exact software version.
public struct CompactImage: Sendable {
    public let width: Int
    public let height: Int
    /// R, G, B half floats per pixel.
    private var halves: [UInt16]

    public init(_ image: ImageBuffer) {
        width = image.width
        height = image.height
        let count = image.pixelCount
        var out = [UInt16](repeating: 0, count: count * 3)
        image.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: count) { range in
                    for i in range {
                        d[3 * i] = Half.from(s[4 * i])
                        d[3 * i + 1] = Half.from(s[4 * i + 1])
                        d[3 * i + 2] = Half.from(s[4 * i + 2])
                    }
                }
            }
        }
        halves = out
    }

    public var byteCount: Int { halves.count * 2 }

    /// A rectangle, back as floats: what a zoomed-in region is cut from.
    public func cropped(x: Int, y: Int, width w: Int, height h: Int) -> ImageBuffer {
        var out = [Float](repeating: 1, count: w * h * 4)
        halves.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                let width = self.width
                Parallel.forChunks(count: h, minChunk: 8) { rows in
                    for row in rows {
                        let from = s + 3 * ((y + row) * width + x), to = d + 4 * row * w
                        for i in 0..<w {
                            to[4 * i] = Half.toFloat(from[3 * i])
                            to[4 * i + 1] = Half.toFloat(from[3 * i + 1])
                            to[4 * i + 2] = Half.toFloat(from[3 * i + 2])
                        }
                    }
                }
            }
        }
        return ImageBuffer(width: w, height: h, pixels: out)
    }

    /// One pixel, back as floats.
    @inline(__always) func rgb(_ x: Int, _ y: Int) -> SIMD3<Float> {
        let i = 3 * (y * width + x)
        return SIMD3(Half.toFloat(halves[i]), Half.toFloat(halves[i + 1]), Half.toFloat(halves[i + 2]))
    }

    /// The whole image, back as floats.
    public func expanded() -> ImageBuffer { cropped(x: 0, y: 0, width: width, height: height) }
}

/// IEEE 754 half-precision conversions.
enum Half {
    #if os(macOS) && arch(x86_64)
    static func from(_ value: Float) -> UInt16 { software(value) }
    static func toFloat(_ half: UInt16) -> Float { softwareToFloat(half) }
    #else
    @inline(__always) static func from(_ value: Float) -> UInt16 { Float16(value).bitPattern }
    @inline(__always) static func toFloat(_ half: UInt16) -> Float { Float(Float16(bitPattern: half)) }
    #endif

    /// Rounds to the nearest half (ties to even), as the hardware does. Overflow becomes
    /// ±infinity, and values too small for a half become subnormals or zero.
    static func software(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF)
        let mantissa = bits & 0x7F_FFFF

        if exponent == 0xFF {                                   // infinity or NaN
            return sign | 0x7C00 | (mantissa != 0 ? 0x200 : 0)
        }
        let e = exponent - 127 + 15
        if e >= 0x1F { return sign | 0x7C00 }                   // too big: infinity
        if e <= 0 {                                             // subnormal or zero
            guard e >= -10 else { return sign }
            let m = mantissa | 0x80_0000                        // the implicit 1
            let shift = UInt32(14 - e)
            var half = m >> shift
            let rest = m & ((1 << shift) - 1), halfway = UInt32(1) << (shift - 1)
            if rest > halfway || (rest == halfway && (half & 1) != 0) { half += 1 }
            return sign | UInt16(half)
        }
        var half = UInt32(e) << 10 | (mantissa >> 13)
        let rest = mantissa & 0x1FFF
        if rest > 0x1000 || (rest == 0x1000 && (half & 1) != 0) { half += 1 }  // may carry into the exponent: fine
        return sign | UInt16(half)
    }

    static func softwareToFloat(_ half: UInt16) -> Float {
        let sign = UInt32(half & 0x8000) << 16
        let exponent = UInt32((half >> 10) & 0x1F)
        let mantissa = UInt32(half & 0x3FF)
        if exponent == 0 {
            if mantissa == 0 { return Float(bitPattern: sign) }
            // Subnormal: value = mantissa · 2⁻²⁴.
            let v = Float(mantissa) * 0x1p-24
            return sign != 0 ? -v : v
        }
        if exponent == 0x1F { return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13)) }
        return Float(bitPattern: sign | ((exponent + 112) << 23) | (mantissa << 13))
    }
}
