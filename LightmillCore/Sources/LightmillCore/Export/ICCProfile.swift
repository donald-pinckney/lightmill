import Foundation

/// ICC v4 display profiles for Lightmill's output spaces, generated from their published
/// definitions (primaries, white point, transfer function), so files Lightmill writes carry
/// an exact description of their colour without embedding anyone else's profile bytes.
///
/// A matrix/TRC display profile (ICC.1:2022, the "three-component matrix-based" model):
/// - `rXYZ`/`gXYZ`/`bXYZ`: the primaries in the profile connection space, i.e. adapted from
///   the space's D65 white to the PCS's D50 with the Bradford transform;
/// - `chad`: that adaptation, so readers can undo it;
/// - `rTRC`/`gTRC`/`bTRC`: the sRGB curve as an exact parametric curve (type 3), not a table;
/// - `wtpt`: D50, as version 4 requires when `chad` is present.
public enum ICCProfile {
    /// Display P3: DCI-P3 primaries, D65 white, the sRGB transfer curve. What Apple's
    /// displays use, and what Lightmill exports in by default.
    public static let displayP3: Data = make(
        description: "Display P3",
        red: SIMD2(0.680, 0.320), green: SIMD2(0.265, 0.690), blue: SIMD2(0.150, 0.060),
        white: SIMD2(0.3127, 0.3290))

    /// The ICC profile connection space illuminant (D50), as the spec gives it.
    static let pcsWhite = SIMD3<Double>(0.9642, 1.0, 0.8249)

    /// sRGB's curve as ICC parametric function type 3: Y = (aX + b)^g for X ≥ d, else cX.
    static let srgbCurve: [Double] = [2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045]

    static let bradford: [[Double]] = [[0.8951, 0.2664, -0.1614],
                                       [-0.7502, 1.7135, 0.0367],
                                       [0.0389, -0.0685, 1.0296]]

    /// The RGB → XYZ matrix (columns are the primaries, white has Y = 1) adapted to D50,
    /// and the adaptation itself.
    static func colorants(red: SIMD2<Double>, green: SIMD2<Double>, blue: SIMD2<Double>,
                          white: SIMD2<Double>) -> (rgbToXYZ: [[Double]], adaptation: [[Double]]) {
        func xyz(_ c: SIMD2<Double>) -> SIMD3<Double> { SIMD3(c.x / c.y, 1, (1 - c.x - c.y) / c.y) }
        let r = xyz(red), g = xyz(green), b = xyz(blue), w = xyz(white)
        let primaries = [[r.x, g.x, b.x], [r.y, g.y, b.y], [r.z, g.z, b.z]]
        let s = multiply(inverse(primaries), [w.x, w.y, w.z])
        let m = primaries.map { row in (0..<3).map { row[$0] * s[$0] } }
        // Bradford: into cone space, scale by the ratio of the whites, back out.
        let src = multiply(bradford, [w.x, w.y, w.z])
        let dst = multiply(bradford, [pcsWhite.x, pcsWhite.y, pcsWhite.z])
        let scale = (0..<3).map { i in (0..<3).map { j in i == j ? dst[i] / src[i] : 0 } }
        let adaptation = multiply(inverse(bradford), multiply(scale, bradford))
        return (multiply(adaptation, m), adaptation)
    }

    static func make(description: String, red: SIMD2<Double>, green: SIMD2<Double>, blue: SIMD2<Double>,
                     white: SIMD2<Double>) -> Data {
        let (m, chad) = colorants(red: red, green: green, blue: blue, white: white)
        let column = { (i: Int) in [m[0][i], m[1][i], m[2][i]] }
        let trc = tag("para", Data([0, 3, 0, 0]) + fixed(srgbCurve))
        // Tags in table order; the three curves share one copy of their data.
        let tags: [(String, Data)] = [
            ("desc", mluc(description)),
            ("cprt", mluc("No copyright, use freely")),
            ("wtpt", tag("XYZ ", fixed([pcsWhite.x, pcsWhite.y, pcsWhite.z]))),
            ("chad", tag("sf32", fixed(chad.flatMap { $0 }))),
            ("rXYZ", tag("XYZ ", fixed(column(0)))),
            ("gXYZ", tag("XYZ ", fixed(column(1)))),
            ("bXYZ", tag("XYZ ", fixed(column(2)))),
            ("rTRC", trc), ("gTRC", trc), ("bTRC", trc),
        ]
        var table = Data(), body = Data()
        var offsets: [Data: Int] = [:]
        let dataStart = 128 + 4 + 12 * tags.count
        for (signature, data) in tags {
            let offset: Int
            if let shared = offsets[data] {
                offset = shared
            } else {
                offset = dataStart + body.count
                offsets[data] = offset
                body += data
                while body.count % 4 != 0 { body.append(0) }
            }
            table += ascii(signature) + be32(offset) + be32(data.count)
        }
        let size = dataStart + body.count
        var header = Data()
        header += be32(size)
        header += be32(0)                                   // preferred CMM
        header += be32(0x0430_0000)                         // version 4.3
        header += ascii("mntr") + ascii("RGB ") + ascii("XYZ ")
        header += be16s([2026, 11, 25, 0, 0, 0])            // fixed date: identical bytes every time
        header += ascii("acsp")
        header += be32(0) + be32(0) + be32(0) + be32(0)     // platform, flags, manufacturer, model
        header += Data(count: 8)                            // attributes
        header += be32(0)                                   // perceptual intent
        header += fixed([pcsWhite.x, pcsWhite.y, pcsWhite.z])
        header += be32(0)                                   // creator
        header += Data(count: 16 + 28)                      // profile ID (optional), reserved
        precondition(header.count == 128)
        return header + be32(tags.count) + table + body
    }

    // MARK: Encoding

    static func tag(_ type: String, _ payload: Data) -> Data { ascii(type) + Data(count: 4) + payload }

    /// multiLocalizedUnicodeType with one en-US record.
    static func mluc(_ text: String) -> Data {
        var utf16 = Data()
        for unit in text.utf16 { utf16 += Data([UInt8(unit >> 8), UInt8(unit & 0xFF)]) }
        return tag("mluc", be32(1) + be32(12) + ascii("enUS") + be32(utf16.count) + be32(28) + utf16)
    }

    /// s15Fixed16Number values.
    static func fixed(_ values: [Double]) -> Data {
        values.reduce(into: Data()) { $0 += be32(Int(Int32((($1 * 65536).rounded())))) }
    }

    static func be32(_ v: Int) -> Data {
        let u = UInt32(bitPattern: Int32(truncatingIfNeeded: v))
        return Data([UInt8(u >> 24), UInt8((u >> 16) & 0xFF), UInt8((u >> 8) & 0xFF), UInt8(u & 0xFF)])
    }

    static func be16s(_ values: [Int]) -> Data {
        values.reduce(into: Data()) { $0 += Data([UInt8(($1 >> 8) & 0xFF), UInt8($1 & 0xFF)]) }
    }

    static func ascii(_ s: String) -> Data { Data(s.utf8) }

    // MARK: 3×3 maths in double precision (s15Fixed16 needs better than Float)

    static func multiply(_ a: [[Double]], _ b: [[Double]]) -> [[Double]] {
        (0..<3).map { i in (0..<3).map { j in (0..<3).reduce(0) { $0 + a[i][$1] * b[$1][j] } } }
    }

    static func multiply(_ a: [[Double]], _ v: [Double]) -> [Double] {
        (0..<3).map { i in (0..<3).reduce(0) { $0 + a[i][$1] * v[$1] } }
    }

    static func inverse(_ m: [[Double]]) -> [[Double]] {
        let a = m[0][0], b = m[0][1], c = m[0][2], d = m[1][0], e = m[1][1], f = m[1][2]
        let g = m[2][0], h = m[2][1], i = m[2][2]
        let A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g
        let det = a * A + b * B + c * C
        return [[A / det, -(b * i - c * h) / det, (b * f - c * e) / det],
                [B / det, (a * i - c * g) / det, -(a * f - c * d) / det],
                [C / det, -(a * h - b * g) / det, (a * e - b * d) / det]]
    }
}
