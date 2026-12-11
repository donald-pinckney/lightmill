#if canImport(CoreImage) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import LightmillCore
import UniformTypeIdentifiers
import XCTest

/// Test photos made on the fly, and the reference every test compares against: the file
/// as Apple's ImageIO decodes it, colour-managed into 8-bit Display P3 by ColorSync and
/// turned upright. That's how Photos, Preview and every other app show the file, and it
/// shares no code with Lightmill's decoder or pipeline.
enum TestPhotos {
    /// 8-bit RGBA, top row first.
    struct Bytes {
        var width: Int
        var height: Int
        var rgba: [UInt8]
    }

    /// A chart in 16 px patches (aligned with JPEG and HEIC blocks, so lossy formats keep
    /// them clean): a grey ramp, saturated primaries and secondaries (full and 60%), skin,
    /// sky and foliage tones, then smooth gradients. Values are encoded (0…1) in whatever
    /// space the file is tagged with, so a Display P3 file holds colours sRGB can't show.
    static func chart(width: Int = 192, height: Int = 128) -> [SIMD3<Float>] {
        let patches: [SIMD3<Float>] = [
            [1, 0, 0], [0, 1, 0], [0, 0, 1], [0, 1, 1], [1, 0, 1], [1, 1, 0],
            [0.6, 0, 0], [0, 0.6, 0], [0, 0, 0.6], [0, 0.6, 0.6], [0.6, 0, 0.6], [0.6, 0.6, 0],
            [0.87, 0.67, 0.55], [0.55, 0.38, 0.28], [0.36, 0.55, 0.85], [0.33, 0.45, 0.2],
            [0.95, 0.9, 0.8], [0.15, 0.12, 0.1], [0.7, 0.75, 0.8], [0.9, 0.5, 0.15],
        ]
        var out = [SIMD3<Float>](repeating: .zero, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let px = x / 16, py = y / 16
                let v: SIMD3<Float>
                switch py {
                case 0, 1: v = SIMD3(repeating: Float(px) / Float(width / 16 - 1))           // grey steps
                case 2, 3: v = patches[((py - 2) * (width / 16) + px) % patches.count]
                case 4, 5: v = patches[(px + 6) % patches.count]
                default:                                                                    // smooth
                    let fx = Float(x) / Float(width - 1), fy = Float(y - 96) / Float(max(height - 97, 1))
                    v = SIMD3(fx, 0.5 * (1 - fy) + 0.25, 1 - fx)
                }
                out[y * width + x] = v
            }
        }
        return out
    }

    /// One flat colour: for paths that resample (thumbnails, proxies), where only an
    /// unchanged colour is a fair expectation.
    static func flat(_ colour: SIMD3<Float>, width: Int = 64, height: Int = 48) -> [SIMD3<Float>] {
        [SIMD3<Float>](repeating: colour, count: width * height)
    }

    enum Container {
        case jpeg, heic, png, tiff
        var type: UTType { switch self { case .jpeg: .jpeg; case .heic: .heic; case .png: .png; case .tiff: .tiff } }
        var lossy: Bool { self == .jpeg || self == .heic }
    }

    /// Writes `pixels` (encoded values in `space`) as a file, tagged with `space` and the
    /// EXIF `orientation` (1…8; the pixels are stored as given).
    static func write(_ pixels: [SIMD3<Float>], width: Int, height: Int, space: CFString, bits: Int,
                      as container: Container, orientation: Int = 1, to url: URL) throws {
        let colorSpace = CGColorSpace(name: space)!
        let data: Data
        let info: CGBitmapInfo
        if bits == 16 {
            var values = [UInt16](repeating: 65535, count: width * height * 4)
            for (i, p) in pixels.enumerated() {
                values[4 * i] = UInt16((p.x * 65535).rounded())
                values[4 * i + 1] = UInt16((p.y * 65535).rounded())
                values[4 * i + 2] = UInt16((p.z * 65535).rounded())
            }
            data = values.withUnsafeBufferPointer { Data(buffer: $0) }
            info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        } else {
            var values = [UInt8](repeating: 255, count: width * height * 4)
            for (i, p) in pixels.enumerated() {
                values[4 * i] = UInt8((p.x * 255).rounded())
                values[4 * i + 1] = UInt8((p.y * 255).rounded())
                values[4 * i + 2] = UInt8((p.z * 255).rounded())
            }
            data = Data(values)
            info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * 4,
                                  bytesPerRow: width * bits / 2, space: colorSpace, bitmapInfo: info, provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure("couldn't make the test image")
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, container.type.identifier as CFString, 1, nil) else {
            throw Failure("this Mac can't write \(container.type.identifier)")
        }
        let props: [CFString: Any] = [kCGImagePropertyOrientation: orientation,
                                      kCGImageDestinationLossyCompressionQuality: 0.95]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure("couldn't write \(url.lastPathComponent)") }
    }

    /// Writes 8-bit Display P3 bytes (a reference) as `type`, for comparing a lossy
    /// export with the same encoder's output.
    static func write(_ b: Bytes, as type: UTType, quality: Double, to url: URL) throws {
        guard let provider = CGDataProvider(data: Data(b.rgba) as CFData),
              let image = CGImage(width: b.width, height: b.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: b.width * 4, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure("couldn't write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw Failure("couldn't write \(url.lastPathComponent)") }
    }

    /// The file as ImageIO decodes it, in 8-bit Display P3 (or `space`), upright.
    static func reference(_ url: URL, space: CFString = CGColorSpace.displayP3) throws -> Bytes {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Failure("ImageIO can't read \(url.lastPathComponent)") }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let w = image.width, h = image.height
        var stored = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = stored.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: space)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw Failure("couldn't draw the reference") }
        return upright(Bytes(width: w, height: h, rgba: stored), exif: orientation)
    }

    /// Applies an EXIF orientation (how the stored pixels are turned to be shown).
    static func upright(_ b: Bytes, exif: Int) -> Bytes {
        guard exif > 1 && exif <= 8 else { return b }
        let W = b.width, H = b.height
        let swap = exif >= 5
        let dw = swap ? H : W, dh = swap ? W : H
        var out = [UInt8](repeating: 0, count: dw * dh * 4)
        for dy in 0..<dh {
            for dx in 0..<dw {
                let (sx, sy): (Int, Int)
                switch exif {
                case 2: (sx, sy) = (W - 1 - dx, dy)
                case 3: (sx, sy) = (W - 1 - dx, H - 1 - dy)
                case 4: (sx, sy) = (dx, H - 1 - dy)
                case 5: (sx, sy) = (dy, dx)
                case 6: (sx, sy) = (dy, H - 1 - dx)
                case 7: (sx, sy) = (W - 1 - dy, H - 1 - dx)
                default: (sx, sy) = (W - 1 - dy, dx)   // 8
                }
                for c in 0..<4 { out[4 * (dy * dw + dx) + c] = b.rgba[4 * (sy * W + sx) + c] }
            }
        }
        return Bytes(width: dw, height: dh, rgba: out)
    }

    /// How two 8-bit images differ, over R, G and B.
    struct Difference: CustomStringConvertible {
        var maximum: Int
        var meanAbsolute: Double
        /// Mean of (actual − reference) per channel: a colour cast shows up here even when
        /// it's too small to see in any one pixel.
        var bias: SIMD3<Double>

        var description: String {
            String(format: "max %d, mean |Δ| %.3f, bias R %+.3f G %+.3f B %+.3f levels",
                   maximum, meanAbsolute, bias.x, bias.y, bias.z)
        }
    }

    static func difference(_ actual: Bytes, _ reference: Bytes) -> Difference {
        precondition(actual.width == reference.width && actual.height == reference.height)
        var maximum = 0, total = 0
        var bias = SIMD3<Double>(repeating: 0)
        let n = actual.width * actual.height
        for i in 0..<n {
            for c in 0..<3 {
                let d = Int(actual.rgba[4 * i + c]) - Int(reference.rgba[4 * i + c])
                maximum = max(maximum, abs(d))
                total += abs(d)
                bias[c] += Double(d)
            }
        }
        return Difference(maximum: maximum, meanAbsolute: Double(total) / Double(3 * n), bias: bias / Double(n))
    }

    /// Mean colour, per channel, in levels.
    static func mean(_ b: Bytes) -> SIMD3<Double> {
        var sum = SIMD3<Double>(repeating: 0)
        for i in 0..<(b.width * b.height) {
            sum += SIMD3(Double(b.rgba[4 * i]), Double(b.rgba[4 * i + 1]), Double(b.rgba[4 * i + 2]))
        }
        return sum / Double(b.width * b.height)
    }

    struct Failure: Error, CustomStringConvertible {
        var description: String
        init(_ d: String) { description = d }
    }

    static func temporaryFile(_ name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("LightmillAppleTests", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }
}
#endif
