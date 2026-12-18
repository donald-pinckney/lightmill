import Foundation
@testable import LightmillCore

/// Writes small, valid DNG files with known contents, so decoding can be checked against
/// the truth. The "camera" has linear-sRGB sensitivities (ColorMatrix1 = XYZ→sRGB, D65),
/// an RGGB Bayer pattern, 14-bit values and no black level.
struct SyntheticDNG {
    var width = 128
    var height = 96
    var whiteLevel: UInt32 = 16383
    var orientation: UInt16 = 1
    /// White balance the camera recorded, as the neutral's camera RGB (G = 1).
    var asShotNeutral: SIMD3<Double> = SIMD3(1, 1, 1)
    /// The scene in camera (linear sRGB) terms, 0…1 of white, at each pixel.
    var scene: (Int, Int) -> SIMD3<Double> = { _, _ in SIMD3(repeating: 0.18) }
    /// How strongly each channel responds (sRGB × this is what the sensor records), so
    /// channels can saturate at different levels, as real sensors' do: green first.
    var sensitivity: SIMD3<Double> = SIMD3(1, 1, 1)
    /// The DNG's BaselineExposure (EV), when it has one: how much brighter than its values
    /// the picture is meant to be (Samsung's Galaxy Ultra DNGs: +3).
    var baselineExposure: Double?

    func data() -> Data {
        // Bayer mosaic, RGGB.
        var raw = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let c = scene(x, y) * sensitivity
                let channel = (y % 2 == 0) ? (x % 2 == 0 ? c.x : c.y) : (x % 2 == 0 ? c.y : c.z)
                raw[y * width + x] = UInt16(max(0, min(Double(whiteLevel), (channel * Double(whiteLevel)).rounded())))
            }
        }
        let pixelBytes = raw.withUnsafeBytes { Data($0) }  // little-endian on all our platforms

        enum Value { case short([UInt16]), long([UInt32]), byte([UInt8]), ascii(String), rational([(UInt32, UInt32)]), srational([(Int32, Int32)]) }
        let m = Mat3.diagonal(SIMD3<Float>(sensitivity)) * RGBSpace.sRGB.fromXYZ
        let colorMatrix = [m.r0.x, m.r0.y, m.r0.z, m.r1.x, m.r1.y, m.r1.z, m.r2.x, m.r2.y, m.r2.z]
            .map { (Int32(($0 * 1_000_000).rounded()), Int32(1_000_000)) }
        let neutral = [asShotNeutral.x, asShotNeutral.y, asShotNeutral.z].map { (UInt32(($0 * 1_000_000).rounded()), UInt32(1_000_000)) }
        var tags: [(UInt16, Value)] = [
            (254, .long([0])), (256, .long([UInt32(width)])), (257, .long([UInt32(height)])), (258, .short([16])),
            (259, .short([1])), (262, .short([32803])), (271, .ascii("Lightmill")), (272, .ascii("Test Camera")),
            (273, .long([0])), (274, .short([orientation])), (277, .short([1])), (278, .long([UInt32(height)])),
            (279, .long([UInt32(pixelBytes.count)])), (284, .short([1])), (33421, .short([2, 2])), (33422, .byte([0, 1, 1, 2])),
            (50706, .byte([1, 4, 0, 0])), (50707, .byte([1, 1, 0, 0])), (50708, .ascii("Lightmill Test Camera")),
            (50714, .long([0])), (50717, .long([whiteLevel])), (50721, .srational(colorMatrix)),
            (50728, .rational(neutral)), (50778, .short([21])),
        ]
        if let baselineExposure {
            tags.append((50730, .srational([(Int32((baselineExposure * 1000).rounded()), 1000)])))
        }
        tags.sort { $0.0 < $1.0 }

        func bytes(_ v: Value) -> (type: UInt16, count: UInt32, data: Data) {
            var d = Data()
            func le<T: FixedWidthInteger>(_ x: T) { withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } }
            switch v {
            case .short(let a): a.forEach(le); return (3, UInt32(a.count), d)
            case .long(let a): a.forEach(le); return (4, UInt32(a.count), d)
            case .byte(let a): d.append(contentsOf: a); return (1, UInt32(a.count), d)
            case .ascii(let s): d.append(contentsOf: Array(s.utf8) + [0]); return (2, UInt32(s.utf8.count + 1), d)
            case .rational(let a): a.forEach { le($0.0); le($0.1) }; return (5, UInt32(a.count), d)
            case .srational(let a): a.forEach { le($0.0); le($0.1) }; return (10, UInt32(a.count), d)
            }
        }

        // Layout: header (8) | IFD | out-of-line values | pixels.
        let ifdSize = 2 + tags.count * 12 + 4
        var extra = Data()
        var entries = Data()
        let extraStart = 8 + ifdSize
        var stripOffsetEntry = 0
        for (tag, value) in tags {
            let (type, count, payload) = bytes(value)
            var e = Data()
            func le<T: FixedWidthInteger>(_ x: T) { withUnsafeBytes(of: x.littleEndian) { e.append(contentsOf: $0) } }
            le(tag); le(type); le(count)
            if payload.count <= 4 {
                e.append(payload); e.append(Data(repeating: 0, count: 4 - payload.count))
            } else {
                le(UInt32(extraStart + extra.count))
                extra.append(payload)
                if extra.count % 2 == 1 { extra.append(0) }
            }
            if tag == 273 { stripOffsetEntry = entries.count }
            entries.append(e)
        }
        let pixelStart = UInt32(extraStart + extra.count)
        withUnsafeBytes(of: pixelStart.littleEndian) { entries.replaceSubrange((stripOffsetEntry + 8)..<(stripOffsetEntry + 12), with: $0) }

        var out = Data([0x49, 0x49, 42, 0])
        withUnsafeBytes(of: UInt32(8).littleEndian) { out.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(tags.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(entries)
        out.append(contentsOf: [0, 0, 0, 0])
        out.append(extra)
        out.append(pixelBytes)
        return out
    }
}
