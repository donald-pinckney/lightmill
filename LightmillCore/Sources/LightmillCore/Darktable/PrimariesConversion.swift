import Foundation

/// darktable's "rgb primaries" (`primaries` v1), rendered as Lightmill's Color Calibration
/// mixer: changing the colours of the primaries is that module's job, so Lightmill has no
/// module of its own for it.
///
/// Measured with darktable-cli (raw stages and the module only, linear Rec.2020 out):
/// every setting is an exact linear map of the photo that keeps grey grey (a 3×3 matrix
/// fits to 2·10⁻⁷). For purity that map is: the working space's primaries (the input
/// profile's choice), Bradford-adapted from D65 to D50, each moved away from (or
/// towards) the D50 white in CIE xy by its purity factor, and the photo re-expressed
/// from the moved primaries to the original ones. At green purity 1.153 and 2 this
/// matches darktable's matrices to 10⁻⁵ with a linear Rec.709 working space and to
/// 0.003 with Rec.2020. Its hue rotations
/// fit no rotation in xy (red at 0.3 rad was 0.16 off at best) and its achromatic tint
/// wasn't measured, so neither is carried over; none of the user's edits use them.
public enum PrimariesConversion {
    public static let operation = "primaries"

    public struct Result: Equatable, Sendable {
        public var module: ColorCalibrationModule
        /// For the render note.
        public var detail: String
    }

    /// The settings: tint hue and purity, then hue and purity for red, green and blue.
    static func settings(_ item: HistoryItem) -> [Float]? {
        guard item.operation == operation, item.moduleVersion == 1, item.params.count == 32 else { return nil }
        return (0..<8).map { i in
            Float(bitPattern: UInt32(littleEndian: item.params.subdata(in: 4 * i..<4 * i + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        }
    }

    /// Nil when there's nothing to convert (an unreadable version, or no change).
    public static func convert(_ item: HistoryItem, workingSpace: RGBSpace = .rec2020) -> Result? {
        guard let s = settings(item) else { return nil }
        let purities = [s[3], s[5], s[7]]
        guard purities.contains(where: { $0 != 1 }) || s[1] != 0 || [s[2], s[4], s[6]].contains(where: { $0 != 0 }) else { return nil }
        var module = ColorCalibrationModule()
        module.illuminant = ColorCalibrationModule.Illuminant.pipeline.rawValue
        module.adaptation = ColorCalibrationModule.Adaptation.none.rawValue
        let m = matrix(purities: purities.map { max($0, 0.01) }, base: workingSpace)
        module.red = [m.r0.x, m.r0.y, m.r0.z, 0]
        module.green = [m.r1.x, m.r1.y, m.r1.z, 0]
        module.blue = [m.r2.x, m.r2.y, m.r2.z, 0]
        let (r, g, b) = (String(format: "%.2f", purities[0]), String(format: "%.2f", purities[1]), String(format: "%.2f", purities[2]))
        var detail = localized("rgb primaries converted to a color mix (purity red \(r), green \(g), blue \(b))")
        var left: [String] = []
        if [s[2], s[4], s[6]].contains(where: { $0 != 0 }) { left.append(localized("hue shifts")) }
        if s[1] != 0 { left.append(localized("tint")) }
        if !left.isEmpty { detail += localized("; its \(left.joined(separator: localized(" and "))) not carried over") }
        return Result(module: module, detail: detail)
    }

    /// The matrix for these primary purities, in Lightmill's working space (Rec.2020), for
    /// darktable's working space `base`.
    public static func matrix(purities: [Float], base: RGBSpace = .rec2020) -> Mat3 {
        typealias P = PrimariesMath
        let d65 = P.xyz(RGBSpace.d65), d50: [Double] = [0.9642, 1, 0.8249]
        let b = P.bradford
        let cone = (0..<3).map { P.mul(b, d50)[$0] / P.mul(b, d65)[$0] }
        let adapt = P.mul(P.inv(b), P.mul((0..<3).map { r in (0..<3).map { c in r == c ? cone[r] : 0 } }, b))
        let baseToXYZ = P.toXYZ(base)
        let white = P.xy(d50)
        let prims: [SIMD2<Double>] = (0..<3).map { c in P.xy(P.mul(adapt, (0..<3).map { r in baseToXYZ[r][c] })) }
        let moved = (0..<3).map { i in white + (prims[i] - white) * Double(purities[i]) }
        let original = P.rgbToXYZ(prims, white: white), shifted = P.rgbToXYZ(moved, white: white)
        let inBase = P.mul(P.inv(original), shifted)
        let workToBase = P.mul(P.baseFromXYZ(base), P.toXYZ(.rec2020))
        return P.toMat3(P.mul(P.inv(workToBase), P.mul(inBase, workToBase)))
    }
}

extension Pipeline {
    /// The input profile's `blue_mapping` (v7: after the profile type, its 512-byte file
    /// name, the intent and the gamut clipping).
    static func colorinBlueMapping(_ item: HistoryItem) -> Bool {
        guard item.moduleVersion == 7, item.params.count >= 528 else { return false }
        return item.params.subdata(in: 524..<528).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) } != 0
    }

    /// darktable's working space for an edit, from its input profile (`type_work`, after
    /// the profile type, its file name, intent, gamut clipping and blue mapping):
    /// linear Rec.2020 unless it chose another.
    static func darktableWorkingSpace(_ pipe: [HistoryItem]) -> RGBSpace {
        guard let colorin = pipe.last(where: { $0.operation == "colorin" }), colorin.moduleVersion == 7,
              colorin.params.count >= 532 else { return .rec2020 }
        let type = colorin.params.subdata(in: 528..<532).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        switch type {
        case 2: return .adobeRGB
        case 3: return .sRGB   // linear Rec.709: the same primaries
        case 26: return .displayP3
        default: return .rec2020
        }
    }
}
