import Foundation

/// Portable Float Map (.pfm), the simplest lossless HDR format. Used by the command-line
/// tool and tests to feed scene-referred images in without a raw decoder.
public enum PFM {
    public struct Failure: Error, CustomStringConvertible { public let description: String }

    public static func read(_ data: Data) throws -> ImageBuffer {
        let bytes = [UInt8](data)
        var pos = 0
        func token() throws -> String {
            while pos < bytes.count, bytes[pos] == 0x20 || bytes[pos] == 0x0A || bytes[pos] == 0x0D || bytes[pos] == 0x09 { pos += 1 }
            let start = pos
            while pos < bytes.count, !(bytes[pos] == 0x20 || bytes[pos] == 0x0A || bytes[pos] == 0x0D || bytes[pos] == 0x09) { pos += 1 }
            guard pos > start else { throw Failure(description: "truncated PFM header") }
            return String(decoding: bytes[start..<pos], as: UTF8.self)
        }
        let magic = try token()
        guard magic == "PF" || magic == "Pf" else { throw Failure(description: "not a PFM file") }
        guard let w = Int(try token()), let h = Int(try token()), let scale = Float(try token()), w > 0, h > 0 else {
            throw Failure(description: "bad PFM header")
        }
        pos += 1 // single whitespace after the scale
        let channels = magic == "PF" ? 3 : 1
        let littleEndian = scale < 0
        guard bytes.count - pos >= w * h * channels * 4 else { throw Failure(description: "truncated PFM data") }
        var px = [Float](repeating: 1, count: w * h * 4)
        for row in 0..<h {
            let y = h - 1 - row // PFM rows run bottom to top
            for x in 0..<w {
                for c in 0..<channels {
                    let o = pos + ((row * w + x) * channels + c) * 4
                    var bits = UInt32(bytes[o]) | UInt32(bytes[o + 1]) << 8 | UInt32(bytes[o + 2]) << 16 | UInt32(bytes[o + 3]) << 24
                    if !littleEndian { bits = bits.byteSwapped }
                    let v = Float(bitPattern: bits)
                    if channels == 1 {
                        for k in 0..<3 { px[4 * (y * w + x) + k] = v }
                    } else {
                        px[4 * (y * w + x) + c] = v
                    }
                }
            }
        }
        return ImageBuffer(width: w, height: h, pixels: px)
    }

    public static func write(_ image: ImageBuffer) -> Data {
        var d = Data("PF\n\(image.width) \(image.height)\n-1.0\n".utf8)
        d.reserveCapacity(d.count + image.pixelCount * 12)
        for row in 0..<image.height {
            let y = image.height - 1 - row
            for x in 0..<image.width {
                let i = 4 * (y * image.width + x)
                for c in 0..<3 { withUnsafeBytes(of: image.pixels[i + c].bitPattern.littleEndian) { d.append(contentsOf: $0) } }
            }
        }
        return d
    }
}

/// A synthetic high-dynamic-range test scene in the working space: a sky gradient
/// several stops above middle grey, a sun, a shadowed foreground, colour patches and a
/// grey ramp. Good for checking tone mapping and colour modules without a camera file.
public enum TestScene {
    public static func make(width: Int = 1200, height: Int = 800, illuminantKelvin: Double = 6504) -> ImageBuffer {
        var img = ImageBuffer(width: width, height: height)
        // Light the scene with a coloured illuminant so white balance has work to do.
        let space = RGBSpace.rec2020
        let ill = Chromaticity.xyToXYZ(illuminantKelvin < 4000 ? Chromaticity.planckian(kelvin: illuminantKelvin)
                                                               : Chromaticity.daylight(kelvin: illuminantKelvin))
        let d65 = Chromaticity.xyToXYZ(RGBSpace.d65)
        let cast = space.fromXYZ * Chromaticity.cat16Adaptation(from: d65, to: ill) * space.toXYZ

        let patches: [SIMD3<Float>] = [
            SIMD3(0.45, 0.06, 0.05), SIMD3(0.50, 0.22, 0.03), SIMD3(0.42, 0.40, 0.04), SIMD3(0.08, 0.30, 0.07),
            SIMD3(0.04, 0.20, 0.30), SIMD3(0.05, 0.07, 0.38), SIMD3(0.22, 0.06, 0.30), SIMD3(0.40, 0.25, 0.18),
        ]
        let horizon = Float(height) * 0.55
        for y in 0..<height {
            for x in 0..<width {
                let fx = Float(x) / Float(width), fy = Float(y)
                var c: SIMD3<Float>
                if fy < horizon {
                    // Sky: bright, bluish, brighter towards the horizon and the sun.
                    let t = fy / horizon
                    c = SIMD3(0.55, 0.85, 1.6) * (1.5 + 2.5 * t)
                    let dx = fx - 0.72, dy = (fy / Float(height)) - 0.22
                    let d2 = dx * dx + dy * dy
                    c += SIMD3(60, 52, 40) * expf(-d2 / 0.0006) + SIMD3(3, 2.4, 1.6) * expf(-d2 / 0.02)
                } else {
                    // Foreground in shade: dark, with texture.
                    let t = (fy - horizon) / (Float(height) - horizon)
                    let tex = 0.8 + 0.2 * sinf(Float(x) * 0.31) * sinf(Float(y) * 0.27)
                    c = SIMD3(0.05, 0.045, 0.03) * (1 - 0.6 * t) * tex
                    // Colour patches lit by a little sun.
                    let row = Float(height) * 0.62, ph = Float(height) * 0.12
                    if fy > row && fy < row + ph {
                        let slot = Int(fx * 10) - 1
                        if slot >= 0 && slot < patches.count && (fx * 10).truncatingRemainder(dividingBy: 1) > 0.1 {
                            c = patches[slot] * 0.9
                        }
                    }
                    // Grey ramp, -10 EV … +3 EV around middle grey.
                    if fy > Float(height) * 0.85 {
                        c = SIMD3(repeating: 0.1845 * exp2f(fx * 13 - 10))
                    }
                }
                img.setRGB(x, y, cast * c)
            }
        }
        return img
    }
}
