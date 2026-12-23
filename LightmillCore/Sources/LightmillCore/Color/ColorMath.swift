import Foundation

/// A 3×3 matrix, row-major. Small and explicit on purpose: colour code is easier to
/// check against published matrices when it reads like them.
public struct Mat3: Equatable, Sendable {
    public var r0, r1, r2: SIMD3<Float>

    public init(_ r0: SIMD3<Float>, _ r1: SIMD3<Float>, _ r2: SIMD3<Float>) {
        self.r0 = r0; self.r1 = r1; self.r2 = r2
    }

    public init(rows: [[Double]]) {
        r0 = SIMD3(Float(rows[0][0]), Float(rows[0][1]), Float(rows[0][2]))
        r1 = SIMD3(Float(rows[1][0]), Float(rows[1][1]), Float(rows[1][2]))
        r2 = SIMD3(Float(rows[2][0]), Float(rows[2][1]), Float(rows[2][2]))
    }

    public static let identity = Mat3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1))

    public static func diagonal(_ d: SIMD3<Float>) -> Mat3 {
        Mat3(SIMD3(d.x, 0, 0), SIMD3(0, d.y, 0), SIMD3(0, 0, d.z))
    }

    public static func * (m: Mat3, v: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3((m.r0 * v).sum(), (m.r1 * v).sum(), (m.r2 * v).sum())
    }

    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        let bt = b.transposed
        return Mat3(SIMD3((a.r0 * bt.r0).sum(), (a.r0 * bt.r1).sum(), (a.r0 * bt.r2).sum()),
                    SIMD3((a.r1 * bt.r0).sum(), (a.r1 * bt.r1).sum(), (a.r1 * bt.r2).sum()),
                    SIMD3((a.r2 * bt.r0).sum(), (a.r2 * bt.r1).sum(), (a.r2 * bt.r2).sum()))
    }

    public var transposed: Mat3 {
        Mat3(SIMD3(r0.x, r1.x, r2.x), SIMD3(r0.y, r1.y, r2.y), SIMD3(r0.z, r1.z, r2.z))
    }

    public var inverse: Mat3 {
        // Computed in Double for accuracy.
        let a = [r0, r1, r2].map { [Double($0.x), Double($0.y), Double($0.z)] }
        let det = a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
            - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
            + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        let inv = 1 / det
        return Mat3(rows: [
            [(a[1][1] * a[2][2] - a[1][2] * a[2][1]) * inv, (a[0][2] * a[2][1] - a[0][1] * a[2][2]) * inv, (a[0][1] * a[1][2] - a[0][2] * a[1][1]) * inv],
            [(a[1][2] * a[2][0] - a[1][0] * a[2][2]) * inv, (a[0][0] * a[2][2] - a[0][2] * a[2][0]) * inv, (a[0][2] * a[1][0] - a[0][0] * a[1][2]) * inv],
            [(a[1][0] * a[2][1] - a[1][1] * a[2][0]) * inv, (a[0][1] * a[2][0] - a[0][0] * a[2][1]) * inv, (a[0][0] * a[1][1] - a[0][1] * a[1][0]) * inv],
        ])
    }
}

/// RGB colour spaces Lightmill uses, defined by primaries and white point (CIE 1931 xy).
public struct RGBSpace: Sendable {
    public let name: String
    public let toXYZ: Mat3
    public let fromXYZ: Mat3

    public init(name: String, red: SIMD2<Double>, green: SIMD2<Double>, blue: SIMD2<Double>, white: SIMD2<Double>) {
        self.name = name
        func xyz(_ c: SIMD2<Double>) -> SIMD3<Double> { SIMD3(c.x / c.y, 1, (1 - c.x - c.y) / c.y) }
        let R = xyz(red), G = xyz(green), B = xyz(blue), W = xyz(white)
        let P = Mat3(rows: [[R.x, G.x, B.x], [R.y, G.y, B.y], [R.z, G.z, B.z]])
        let S = P.inverse * SIMD3(Float(W.x), Float(W.y), Float(W.z))
        toXYZ = P * Mat3.diagonal(S)
        fromXYZ = toXYZ.inverse
    }

    public static let d65 = SIMD2<Double>(0.3127, 0.3290)

    /// The working space: linear Rec.2020 (ITU-R BT.2020 primaries), D65.
    public static let rec2020 = RGBSpace(name: "Rec.2020", red: SIMD2(0.708, 0.292), green: SIMD2(0.170, 0.797),
                                         blue: SIMD2(0.131, 0.046), white: d65)
    public static let sRGB = RGBSpace(name: "sRGB", red: SIMD2(0.64, 0.33), green: SIMD2(0.30, 0.60),
                                      blue: SIMD2(0.15, 0.06), white: d65)
    public static let displayP3 = RGBSpace(name: "Display P3", red: SIMD2(0.680, 0.320), green: SIMD2(0.265, 0.690),
                                           blue: SIMD2(0.150, 0.060), white: d65)
    public static let adobeRGB = RGBSpace(name: "Adobe RGB (1998)", red: SIMD2(0.64, 0.33), green: SIMD2(0.21, 0.71),
                                          blue: SIMD2(0.15, 0.06), white: d65)

    /// Luminance weights (the Y row of `toXYZ`).
    public var luminance: SIMD3<Float> { toXYZ.r1 }

    /// Matrix converting from this space to `other`.
    public func to(_ other: RGBSpace) -> Mat3 { other.fromXYZ * toXYZ }
}

public enum Transfer {
    /// sRGB / Display P3 encoding (IEC 61966-2-1).
    public static func srgbEncode(_ v: Float) -> Float {
        v <= 0.0031308 ? 12.92 * max(v, 0) : 1.055 * powf(v, 1 / 2.4) - 0.055
    }

    public static func srgbDecode(_ v: Float) -> Float {
        v <= 0.04045 ? v / 12.92 : powf((v + 0.055) / 1.055, 2.4)
    }
}

/// Illuminants and chromatic adaptation.
public enum Chromaticity {
    /// xy → XYZ with Y = 1.
    public static func xyToXYZ(_ xy: SIMD2<Double>) -> SIMD3<Float> {
        SIMD3(Float(xy.x / xy.y), 1, Float((1 - xy.x - xy.y) / xy.y))
    }

    /// CIE daylight locus, valid for 4000–25000 K (CIE 15).
    public static func daylight(kelvin t: Double) -> SIMD2<Double> {
        let t = min(max(t, 4000), 25000)
        let x: Double
        if t <= 7000 {
            x = -4.6070e9 / (t * t * t) + 2.9678e6 / (t * t) + 0.09911e3 / t + 0.244063
        } else {
            x = -2.0064e9 / (t * t * t) + 1.9018e6 / (t * t) + 0.24748e3 / t + 0.237040
        }
        return SIMD2(x, -3 * x * x + 2.870 * x - 0.275)
    }

    /// Planckian (black body) locus, cubic spline approximation (Kim et al. 2002),
    /// valid for 1667–25000 K.
    public static func planckian(kelvin t: Double) -> SIMD2<Double> {
        let t = min(max(t, 1667), 25000)
        let x: Double
        if t <= 4000 {
            x = -0.2661239e9 / (t * t * t) - 0.2343589e6 / (t * t) + 0.8776956e3 / t + 0.179910
        } else {
            x = -3.0258469e9 / (t * t * t) + 2.1070379e6 / (t * t) + 0.2226347e3 / t + 0.240390
        }
        let y: Double
        if t <= 2222 {
            y = -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
        } else if t <= 4000 {
            y = -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
        } else {
            y = 3.0817580 * x * x * x - 5.87338670 * x * x + 3.75112997 * x - 0.37001483
        }
        return SIMD2(x, y)
    }

    /// CAT16 cone response matrix (Li et al. 2017).
    public static let cat16 = Mat3(rows: [
        [0.401288, 0.650173, -0.051461],
        [-0.250268, 1.204414, 0.045854],
        [-0.002079, 0.048952, 0.953127],
    ])

    /// Full von Kries adaptation in CAT16 space from `source` white to `target` white
    /// (both XYZ, Y = 1). Returns an XYZ→XYZ matrix.
    public static func cat16Adaptation(from source: SIMD3<Float>, to target: SIMD3<Float>) -> Mat3 {
        let ls = cat16 * source, lt = cat16 * target
        return cat16.inverse * Mat3.diagonal(lt / ls) * cat16
    }
}

/// Oklab (Björn Ottosson, 2020), used for perceptual hue and chroma operations.
/// Input is linear sRGB-gamut-agnostic XYZ (D65).
public enum Oklab {
    public static let m1 = Mat3(rows: [
        [0.8189330101, 0.3618667424, -0.1288597137],
        [0.0329845436, 0.9293118715, 0.0361456387],
        [0.0482003018, 0.2643662691, 0.6338517070],
    ])
    public static let m2 = Mat3(rows: [
        [0.2104542553, 0.7936177850, -0.0040720468],
        [1.9779984951, -2.4285922050, 0.4505937099],
        [0.0259040371, 0.7827717662, -0.8086757660],
    ])
    public static let m1Inv = m1.inverse
    public static let m2Inv = m2.inverse

    static func cbrt(_ v: Float) -> Float { v < 0 ? -powf(-v, 1 / 3) : powf(v, 1 / 3) }

    public static func fromXYZ(_ xyz: SIMD3<Float>) -> SIMD3<Float> {
        let lms = m1 * xyz
        return m2 * SIMD3(cbrt(lms.x), cbrt(lms.y), cbrt(lms.z))
    }

    public static func toXYZ(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let l = m2Inv * lab
        return m1Inv * (l * l * l)
    }
}

func clamp<T: Comparable>(_ v: T, _ lo: T, _ hi: T) -> T { min(max(v, lo), hi) }

extension Int {
    /// A setting or what's worked out from one as a whole number, whatever it is: held to what
    /// fits in 32 bits, more than any picture's size, and 0 if it isn't a number. (`Int(_:)`
    /// stops the app for one that's too large, and a damaged sidecar can have any.)
    public init<Value: BinaryFloatingPoint>(clamping value: Value) {
        self = value.isNaN ? 0 : Int(LightmillCore.clamp(value, Value(Int32.min), Value(Int32.max)))
    }
}

/// From 0 at `a` to 1 at `b`, level at both ends.
func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = clamp((x - a) / (b - a), 0, 1)
    return t * t * (3 - 2 * t)
}

func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
