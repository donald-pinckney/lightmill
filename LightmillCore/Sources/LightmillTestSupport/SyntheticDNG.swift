import Foundation
import LightmillCore

/// Writes small, valid DNG files with known contents, so decoding can be checked against
/// the truth. The "camera" has linear-sRGB sensitivities (ColorMatrix1 = XYZ→sRGB, D65),
/// an RGGB Bayer pattern (or no color filters: `monochrome`), 14-bit values and no black
/// level unless given one. Shared by the test targets.
public struct SyntheticDNG {
    public var width = 128
    public var height = 96
    /// A sensor without color filters, as a Leica M Monochrom's: every photosite records
    /// the scene's green, and the file has one plain channel and no color matrix.
    public var monochrome = false
    public var whiteLevel: UInt32 = 16383
    /// The value the sensor gives without light: one, or a square pattern of them repeated
    /// over the sensor (4: 2 × 2, 36: 6 × 6 as Fujifilm's). The scene goes from there to white.
    public var blackLevel: [UInt32] = [0]
    /// Noise added to each photosite, in raw values (its argument: a running index).
    public var noise: ((Int) -> Double)?
    public var orientation: UInt16 = 1
    /// White balance the camera recorded, as the neutral's camera RGB (G = 1).
    public var asShotNeutral: SIMD3<Double> = SIMD3(1, 1, 1)
    /// The scene in camera (linear sRGB) terms, 0…1 of white, at each pixel.
    public var scene: (Int, Int) -> SIMD3<Double> = { _, _ in SIMD3(repeating: 0.18) }
    /// How strongly each channel responds (sRGB × this is what the sensor records), so
    /// channels can saturate at different levels, as real sensors' do: green first.
    public var sensitivity: SIMD3<Double> = SIMD3(1, 1, 1)
    /// The DNG's BaselineExposure (EV), when it has one: how much brighter than its values
    /// the picture is meant to be (Samsung's Galaxy Ultra DNGs: +3).
    public var baselineExposure: Double?
    /// The camera's exposure compensation (EXIF ExposureBiasValue, in the Exif IFD), as a
    /// fraction, when it recorded one: (-1, 2) is −½ EV.
    public var exposureBias: (Int32, Int32)?
    /// EXIF DateTimeOriginal and LensModel (in the Exif IFD), when set.
    public var dateTimeOriginal: String?
    public var lensModel: String?
    /// EXIF LensSpecification, in tenths, when set: the shortest and longest focal length,
    /// and the widest aperture at each.
    public var lensSpecification: [UInt32]?
    /// The Exif IFD's MakerNote (`SyntheticLensNotes`), when set.
    public var makerNote: Data?
    /// IFD0's Make and Model.
    public var make = "Lightmill"
    public var model = "Test Camera"
    /// Motorola byte order ("MM") instead of Intel's ("II").
    public var bigEndian = false

    public init() {}

    enum Value { case short([UInt16]), long([UInt32]), byte([UInt8]), undefined(Data), ascii(String), rational([(UInt32, UInt32)]), srational([(Int32, Int32)]) }

    public func data() -> Data {
        // Bayer mosaic, RGGB.
        var raw = [UInt16](repeating: 0, count: width * height)
        let repeats = Int(Double(blackLevel.count).squareRoot())
        for y in 0..<height {
            for x in 0..<width {
                let c = scene(x, y) * sensitivity
                let channel = monochrome ? c.y : (y % 2 == 0) ? (x % 2 == 0 ? c.x : c.y) : (x % 2 == 0 ? c.y : c.z)
                let black = Double(blackLevel[(y % repeats) * repeats + x % repeats])
                let value = black + channel * (Double(whiteLevel) - black) + (noise?(y * width + x) ?? 0)
                raw[y * width + x] = UInt16(max(0, min(Double(whiteLevel), value.rounded())))
            }
        }
        let big = bigEndian
        func put<T: FixedWidthInteger>(_ x: T, _ d: inout Data) {
            withUnsafeBytes(of: big ? x.bigEndian : x.littleEndian) { d.append(contentsOf: $0) }
        }
        var pixelBytes = Data(capacity: raw.count * 2)
        for v in raw { put(v, &pixelBytes) }

        let m = Mat3.diagonal(SIMD3<Float>(sensitivity)) * RGBSpace.sRGB.fromXYZ
        let colorMatrix = [m.r0.x, m.r0.y, m.r0.z, m.r1.x, m.r1.y, m.r1.z, m.r2.x, m.r2.y, m.r2.z]
            .map { (Int32(($0 * 1_000_000).rounded()), Int32(1_000_000)) }
        let neutral = [asShotNeutral.x, asShotNeutral.y, asShotNeutral.z].map { (UInt32(($0 * 1_000_000).rounded()), UInt32(1_000_000)) }
        var tags: [(UInt16, Value)] = [
            (254, .long([0])), (256, .long([UInt32(width)])), (257, .long([UInt32(height)])), (258, .short([16])),
            (259, .short([1])), (262, .short([32803])), (271, .ascii(make)), (272, .ascii(model)),
            (273, .long([0])), (274, .short([orientation])), (277, .short([1])), (278, .long([UInt32(height)])),
            (279, .long([UInt32(pixelBytes.count)])), (284, .short([1])), (33421, .short([2, 2])), (33422, .byte([0, 1, 1, 2])),
            (50706, .byte([1, 4, 0, 0])), (50707, .byte([1, 1, 0, 0])), (50708, .ascii("Lightmill Test Camera")),
            (50713, .short([UInt16(repeats), UInt16(repeats)])), (50714, .long(blackLevel)), (50717, .long([whiteLevel])), (50721, .srational(colorMatrix)),
            (50728, .rational(neutral)), (50778, .short([21])),
        ]
        if monochrome {
            // LinearRaw instead of a color filter array; nothing about color.
            tags.removeAll { [262, 33421, 33422, 50721, 50728, 50778].contains($0.0) }
            tags.append((262, .short([34892])))
        }
        if let baselineExposure {
            tags.append((50730, .srational([(Int32((baselineExposure * 1000).rounded()), 1000)])))
        }
        var exifTags: [(UInt16, Value)] = []
        if let dateTimeOriginal { exifTags.append((36867, .ascii(dateTimeOriginal))) }
        if let exposureBias { exifTags.append((37380, .srational([exposureBias]))) }
        if let makerNote { exifTags.append((37500, .undefined(makerNote))) }
        if let lensSpecification { exifTags.append((42034, .rational(lensSpecification.map { ($0, 10) }))) }
        if let lensModel { exifTags.append((42036, .ascii(lensModel))) }
        if !exifTags.isEmpty { tags.append((34665, .long([0]))) }  // the Exif IFD's offset, filled in below
        tags.sort { $0.0 < $1.0 }

        func bytes(_ v: Value) -> (type: UInt16, count: UInt32, data: Data) {
            var d = Data()
            switch v {
            case .short(let a): a.forEach { put($0, &d) }; return (3, UInt32(a.count), d)
            case .long(let a): a.forEach { put($0, &d) }; return (4, UInt32(a.count), d)
            case .byte(let a): d.append(contentsOf: a); return (1, UInt32(a.count), d)
            case .undefined(let a): d.append(a); return (7, UInt32(a.count), d)
            case .ascii(let s): d.append(contentsOf: Array(s.utf8) + [0]); return (2, UInt32(s.utf8.count + 1), d)
            case .rational(let a): a.forEach { put($0.0, &d); put($0.1, &d) }; return (5, UInt32(a.count), d)
            case .srational(let a): a.forEach { put($0.0, &d); put($0.1, &d) }; return (10, UInt32(a.count), d)
            }
        }

        // Layout: header (8) | IFD0 | Exif IFD | out-of-line values | pixels.
        func ifdSize(_ t: [(UInt16, Value)]) -> Int { t.isEmpty ? 0 : 2 + t.count * 12 + 4 }
        let ifd0Start = 8, exifStart = ifd0Start + ifdSize(tags)
        var extra = Data()
        let extraStart = exifStart + ifdSize(exifTags)
        // An IFD's bytes, with the offset of each entry's value field by tag.
        func ifd(_ t: [(UInt16, Value)]) -> (data: Data, valueField: [UInt16: Int]) {
            var d = Data()
            var fields: [UInt16: Int] = [:]
            put(UInt16(t.count), &d)
            for (tag, value) in t {
                let (type, count, payload) = bytes(value)
                put(tag, &d); put(type, &d); put(count, &d)
                fields[tag] = d.count
                if payload.count <= 4 {
                    d.append(payload); d.append(Data(repeating: 0, count: 4 - payload.count))
                } else {
                    put(UInt32(extraStart + extra.count), &d)
                    extra.append(payload)
                    if extra.count % 2 == 1 { extra.append(0) }
                }
            }
            put(UInt32(0), &d)  // no next IFD
            return (d, fields)
        }
        var (ifd0, fields0) = ifd(tags)
        let exif = exifTags.isEmpty ? Data() : ifd(exifTags).data
        func patch(_ tag: UInt16, _ value: UInt32) {
            guard let at = fields0[tag] else { return }
            var d = Data()
            put(value, &d)
            ifd0.replaceSubrange(at..<(at + 4), with: d)
        }
        patch(273, UInt32(extraStart + extra.count))
        if !exifTags.isEmpty { patch(34665, UInt32(exifStart)) }

        var out = Data(big ? [0x4d, 0x4d, 0, 42] : [0x49, 0x49, 42, 0])
        put(UInt32(ifd0Start), &out)
        out.append(ifd0)
        out.append(exif)
        out.append(extra)
        out.append(pixelBytes)
        return out
    }
}
