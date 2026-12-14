import Foundation
import CZlib

/// Converts display-referred working-space pixels to an output colour space.
public enum OutputEncoder {
    public enum Space: String, Sendable, CaseIterable {
        case sRGB, displayP3
        var rgb: RGBSpace { self == .sRGB ? .sRGB : .displayP3 }

        /// The Rec.2020 → this space matrix (row-major) followed by this space's luminance
        /// weights: the parameters of the GPU's `encode8` kernel, which mirrors `rgba8`.
        public var encodeParameters: [Float] {
            let m = RGBSpace.rec2020.to(rgb), l = rgb.luminance
            return [m.r0.x, m.r0.y, m.r0.z, m.r1.x, m.r1.y, m.r1.z, m.r2.x, m.r2.y, m.r2.z, l.x, l.y, l.z]
        }
    }

    /// Brings a colour into [0, 1]: negative channels (out of gamut) are fixed by
    /// desaturating towards the colour's luminance, then highlights are clipped.
    static func fitGamut(_ v: SIMD3<Float>, luminance: SIMD3<Float>) -> SIMD3<Float> {
        var c = v
        let y = max((luminance * c).sum(), 0)
        let lo = c.min()
        if lo < 0 {
            let t = y / max(y - lo, 1e-9)
            c = SIMD3(repeating: y) + (c - SIMD3(repeating: y)) * t
        }
        return simd_clamp01(c)
    }

    /// 8-bit RGBA, gamma-encoded.
    public static func rgba8(_ image: ImageBuffer, space: Space = .sRGB) -> [UInt8] {
        let m = RGBSpace.rec2020.to(space.rgb), lum = space.rgb.luminance
        var out = [UInt8](repeating: 255, count: image.pixelCount * 4)
        image.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: image.pixelCount) { range in
                    for i in range {
                        let c = fitGamut(m * SIMD3(s[4 * i], s[4 * i + 1], s[4 * i + 2]), luminance: lum)
                        d[4 * i] = UInt8(Transfer.srgbEncode(c.x) * 255 + 0.5)
                        d[4 * i + 1] = UInt8(Transfer.srgbEncode(c.y) * 255 + 0.5)
                        d[4 * i + 2] = UInt8(Transfer.srgbEncode(c.z) * 255 + 0.5)
                    }
                }
            }
        }
        return out
    }

    /// Linear RGBA in the display space for an extended-range (HDR) screen: out-of-gamut
    /// colours pulled toward their luminance as in `rgba8`, but not clipped at SDR white,
    /// only at `peak`. The CPU reference for the GPU's `encode_half` kernel.
    public static func extendedLinear(_ image: ImageBuffer, space: Space = .displayP3, peak: Float) -> [Float] {
        let m = RGBSpace.rec2020.to(space.rgb), lum = space.rgb.luminance
        var out = [Float](repeating: 1, count: image.pixelCount * 4)
        for i in 0..<image.pixelCount {
            var c = m * SIMD3(image.pixels[4 * i], image.pixels[4 * i + 1], image.pixels[4 * i + 2])
            let y = max((lum * c).sum(), 0)
            let lo = c.min()
            if lo < 0 {
                let t = y / max(y - lo, 1e-9)
                c = SIMD3(repeating: y) + (c - SIMD3(repeating: y)) * t
            }
            out[4 * i] = clamp(c.x, 0, peak)
            out[4 * i + 1] = clamp(c.y, 0, peak)
            out[4 * i + 2] = clamp(c.z, 0, peak)
        }
        return out
    }

    /// 16-bit RGB, gamma-encoded, big-endian (for PNG/TIFF).
    public static func rgb16BigEndian(_ image: ImageBuffer, space: Space = .sRGB) -> [UInt8] {
        let m = RGBSpace.rec2020.to(space.rgb), lum = space.rgb.luminance
        var out = [UInt8](repeating: 0, count: image.pixelCount * 6)
        for i in 0..<image.pixelCount {
            let p = 4 * i
            let c = fitGamut(m * SIMD3(image.pixels[p], image.pixels[p + 1], image.pixels[p + 2]), luminance: lum)
            for (k, v) in [c.x, c.y, c.z].enumerated() {
                let q = UInt16(Transfer.srgbEncode(v) * 65535 + 0.5)
                out[6 * i + 2 * k] = UInt8(q >> 8)
                out[6 * i + 2 * k + 1] = UInt8(q & 0xFF)
            }
        }
        return out
    }
}

func simd_clamp01(_ v: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(clamp(v.x, 0, 1), clamp(v.y, 0, 1), clamp(v.z, 0, 1))
}

/// Minimal PNG writer (8-bit RGBA or 16-bit RGB), tagged sRGB (the sRGB chunk) or Display
/// P3 (an embedded ICC profile, `ICCProfile.displayP3`).
public enum PNGWriter {
    public static func encode(_ image: ImageBuffer, space: OutputEncoder.Space = .sRGB, sixteenBit: Bool = false) -> Data {
        let pixels = sixteenBit ? OutputEncoder.rgb16BigEndian(image, space: space) : OutputEncoder.rgba8(image, space: space)
        return encode(pixels: pixels, width: image.width, height: image.height, space: space, sixteenBit: sixteenBit)
    }

    /// Pixels already encoded: 8-bit RGBA, or 16-bit big-endian RGB, top row first.
    public static func encode(pixels: [UInt8], width w: Int, height h: Int, space: OutputEncoder.Space = .sRGB,
                              sixteenBit: Bool = false) -> Data {
        let bytesPerPixel = sixteenBit ? 6 : 4
        precondition(pixels.count == w * h * bytesPerPixel)
        var raw = [UInt8]()
        raw.reserveCapacity((w * bytesPerPixel + 1) * h)
        for y in 0..<h {
            raw.append(0) // filter: none
            raw.append(contentsOf: pixels[(y * w * bytesPerPixel)..<((y + 1) * w * bytesPerPixel)])
        }
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        var ihdr = Data()
        ihdr.appendBE(UInt32(w)); ihdr.appendBE(UInt32(h))
        ihdr.append(contentsOf: [sixteenBit ? 16 : 8, sixteenBit ? 2 : 6, 0, 0, 0])
        png.appendChunk("IHDR", ihdr)
        if space == .sRGB {
            png.appendChunk("sRGB", Data([0]))
        } else {
            // Display P3 needs an ICC profile: PNG's cHRM + gAMA can only say "pure power
            // curve", and P3 uses sRGB's piecewise curve, so readers would get the shadows
            // wrong (up to 9 levels in 8-bit). iCCP: name, NUL, compression method 0, zlib.
            png.appendChunk("iCCP", Data("Display P3".utf8) + Data([0, 0]) + Zlib.compress(ICCProfile.displayP3))
        }
        png.appendChunk("IDAT", Zlib.compress(Data(raw)))
        png.appendChunk("IEND", Data())
        return png
    }
}

extension Data {
    mutating func appendBE(_ v: UInt32) { append(contentsOf: [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]) }

    mutating func appendChunk(_ type: String, _ body: Data) {
        appendBE(UInt32(body.count))
        let typeBytes = Data(type.utf8)
        append(typeBytes)
        append(body)
        appendBE(Zlib.crc32(typeBytes + body))
    }
}

/// zlib wrappers (system libz on both iOS and Linux).
public enum Zlib {
    public static func compress(_ input: Data, level: Int32 = 6) -> Data {
        var destLen = uLongf(compressBound(uLong(input.count)))
        var out = [UInt8](repeating: 0, count: Int(destLen))
        let status = input.withUnsafeBytes { src in
            compress2(&out, &destLen, src.bindMemory(to: Bytef.self).baseAddress, uLong(input.count), level)
        }
        precondition(status == Z_OK, "zlib compress failed: \(status)")
        return Data(out.prefix(Int(destLen)))
    }

    /// Inflates zlib-wrapped data. `sizeHint` is the expected output size, if known.
    public static func decompress(_ input: Data, sizeHint: Int = 0) -> Data? {
        var capacity = max(sizeHint, input.count * 4, 256)
        for _ in 0..<12 {
            var destLen = uLongf(capacity)
            var out = [UInt8](repeating: 0, count: capacity)
            let status = input.withUnsafeBytes { src in
                uncompress(&out, &destLen, src.bindMemory(to: Bytef.self).baseAddress, uLong(input.count))
            }
            if status == Z_OK { return Data(out.prefix(Int(destLen))) }
            if status != Z_BUF_ERROR { return nil }
            capacity *= 2
        }
        return nil
    }

    public static func crc32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { buf in
            UInt32(CZlib.crc32(0, buf.bindMemory(to: Bytef.self).baseAddress, uInt(data.count)))
        }
    }
}
