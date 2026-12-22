import Foundation

/// The metadata cameras name a lens in when the EXIF has no LensModel, built from scratch:
/// Nikon's maker note, and a Panasonic RW2's preview.
public enum SyntheticLensNotes {
    enum Value { case ascii(String), short(UInt16), long(UInt32), rational([(UInt32, UInt32)]), bytes(Data) }

    /// A little-endian IFD that starts `at` bytes into its TIFF, then its longer values.
    static func ifd(_ entries: [(UInt16, Value)], at: Int) -> Data {
        func le<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
        var table = le(UInt16(entries.count)), extra = Data()
        let extraAt = at + 2 + entries.count * 12 + 4
        for (tag, value) in entries.sorted(by: { $0.0 < $1.0 }) {
            let (type, count, data): (UInt16, Int, Data) = switch value {
            case .ascii(let s): (2, s.utf8.count + 1, Data(s.utf8) + [0])
            case .short(let v): (3, 1, le(v))
            case .long(let v): (4, 1, le(v))
            case .rational(let v): (5, v.count, v.reduce(into: Data()) { $0 += le($1.0) + le($1.1) })
            case .bytes(let d): (7, d.count, d)
            }
            table += le(tag) + le(type) + le(UInt32(count))
            if data.count <= 4 {
                table += data + Data(count: 4 - data.count)
            } else {
                table += le(UInt32(extraAt + extra.count))
                extra += data + Data(count: data.count % 2)
            }
        }
        return table + le(UInt32(0)) + extra
    }

    static let header = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])

    /// Nikon's maker note with its Lens tag: the focal and aperture range, in tenths.
    public static func nikon(minFocal: UInt32, maxFocal: UInt32, wide: UInt32, tele: UInt32) -> Data {
        let range: [(UInt32, UInt32)] = [minFocal, maxFocal, wide, tele].map { ($0, 10) }
        let tags: [(UInt16, Value)] = [(0x0083, .bytes(Data([0x0e]))),  // LensType: G, VR
                                       (0x0084, .rational(range))]
        return Data("Nikon".utf8) + [0, 2, 0x10, 0, 0] + header + ifd(tags, at: 8)
    }

    /// The headers of a Panasonic RW2 (no pixels: enough to identify it), whose preview's
    /// maker note says `lensType`.
    public static func rw2(model: String, lensType: String) -> Data {
        // The preview's EXIF: IFD0, then the Exif IFD with only the maker note, whose own
        // offsets count from the same start.
        let ifd0: (UInt32) -> Data = { ifd([(0x010f, .ascii("Panasonic")), (0x0110, .ascii(model)), (0x8769, .long($0))], at: 8) }
        let exifAt = 8 + ifd0(0).count
        let noteAt = exifAt + 2 + 12 + 4
        let note = Data("Panasonic".utf8) + [0, 0, 0] + ifd([(0x0051, .ascii(lensType))], at: noteAt + 12)
        let exif = Data("Exif".utf8) + [0, 0] + header + ifd0(UInt32(exifAt)) + ifd([(0x927c, .bytes(note))], at: exifAt)
        let length = UInt16(exif.count + 2)
        let preview = Data([0xff, 0xd8, 0xff, 0xe1, UInt8(length >> 8), UInt8(length & 0xff)]) + exif + [0xff, 0xd9]
        let raw = ifd([
            (0x0001, .bytes(Data("0350".utf8))), (0x0002, .short(128)), (0x0003, .short(96)), (0x0004, .short(0)), (0x0005, .short(0)), (0x0006, .short(96)),
            (0x0007, .short(128)), (0x0009, .short(1)), (0x000a, .short(12)), (0x000b, .short(34316)),
            (0x002d, .short(4)), (0x002e, .bytes(preview)),
            (0x010f, .ascii("Panasonic")), (0x0110, .ascii(model)), (0x0112, .short(1)), (0x0118, .long(4096)),
        ], at: 8)
        let file = Data([0x49, 0x49, 0x55, 0, 8, 0, 0, 0]) + raw
        return file + Data(count: max(0, 4096 + 128 * 96 * 2 - file.count))
    }
}
