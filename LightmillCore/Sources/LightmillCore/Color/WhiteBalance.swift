import Foundation

/// The color of a light as photographers set it: a temperature, and a tint from green to
/// magenta.
///
/// - **Temperature** is the light's correlated color temperature: that of the black body
///   nearest to it in the CIE 1960 (u, v) diagram (CIE 15).
/// - **Tint** is how far the light is from white light of that temperature, across the
///   curve: its Duv, the signed distance from the black body in CIE 1960 (u, v), positive
///   on the green side (Ohno, "Practical Use and Calculation of CCT and Duv", LEUKOS 10,
///   2014; ANSI C78.377), less the Duv of white light there. 3000 to a unit of Duv gives
///   the numbers people know from Lightroom and DNG. A photo is corrected for its light,
///   so a positive tint (a greenish light) makes it more magenta.
///
/// White light (tint 0) is the black body up to 4000 K and CIE daylight from 5000 K, which
/// is a little greener (Duv 0.003). CIE daylight starts at 4000 K, off the black body, so
/// between the two the curve eases from one to the other: a slider crossing 4000 K doesn't
/// make the picture jump.
public struct WhiteBalance: Equatable, Sendable {
    public var kelvin: Double
    public var tint: Double

    public init(kelvin: Double, tint: Double) {
        self.kelvin = kelvin; self.tint = tint
    }

    public static let tintPerDuv = 3000.0

    /// The temperature and tint of a light (physical CIE 1931 xy). Lights bluer than any
    /// black body read as 100,000 K.
    public init(xy: SIMD2<Double>) {
        let uv = Self.uv(xy: xy)
        // The nearest point of the black body curve: where the way to the light is square
        // to the curve. Halving the interval is safe for any light, and exact.
        var low = 1e6 / 100_000, high = 1e6 / 1000
        for _ in 0..<42 {
            let mid = (low + high) / 2
            let (point, tangent) = Self.blackBody(mired: mid)
            if ((uv - point) * tangent).sum() > 0 { low = mid } else { high = mid }
        }
        let mired = (low + high) / 2
        let (point, tangent) = Self.blackBody(mired: mired)
        kelvin = 1e6 / mired
        tint = (((uv - point) * Self.green(tangent)).sum() - Self.whiteDuv(kelvin: kelvin)) * Self.tintPerDuv
    }

    /// The light, as physical CIE 1931 xy. A very warm light can only be so green before no
    /// such light exists (it would need less than no blue); the tint stops there.
    public var xy: SIMD2<Double> {
        let (point, tangent) = Self.blackBody(mired: 1e6 / kelvin)
        let green = Self.green(tangent)
        var duv = Self.whiteDuv(kelvin: kelvin) + tint / Self.tintPerDuv
        // The light's blue (Z / Y) is (4 − u − 10v) / 2v, so it's gone where 4 − u − 10v = 0.
        let left = 4 - point.x - 10 * point.y, slope = green.x + 10 * green.y
        if slope > 0 { duv = min(duv, left / slope) }
        let uv = point + green * duv
        let d = 2 * uv.x - 8 * uv.y + 4
        return SIMD2(3 * uv.x / d, 2 * uv.y / d)
    }

    /// CIE 1931 xy → CIE 1960 (u, v).
    static func uv(xy: SIMD2<Double>) -> SIMD2<Double> {
        let d = -2 * xy.x + 12 * xy.y + 3
        return SIMD2(4 * xy.x / d, 6 * xy.y / d)
    }

    /// The direction square to the curve on its green side, one unit of Duv long.
    static func green(_ tangent: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(-tangent.y, tangent.x) / (tangent * tangent).sum().squareRoot()
    }

    /// The Duv of white light (tint 0) at a temperature.
    static func whiteDuv(kelvin: Double) -> Double {
        let t = min(max((kelvin - 4000) / 1000, 0), 1), ease = t * t * (3 - 2 * t)
        guard ease > 0 else { return 0 }
        // The CIE daylight formula ends at 25,000 K.
        let k = min(kelvin, 25000)
        let (point, tangent) = blackBody(mired: 1e6 / k)
        return ease * ((uv(xy: Chromaticity.daylight(kelvin: k)) - point) * green(tangent)).sum()
    }

    /// The black body at a temperature in mired (10⁶ / K) in CIE 1960 (u, v), and which way
    /// the curve goes as the light gets warmer: Planck's law seen by the CIE 1931 observer.
    /// `Chromaticity.planckian` is a fit to it in pieces that ends at 25,000 K; this one is
    /// smooth, so the directions across it are too.
    static func blackBody(mired: Double) -> (uv: SIMD2<Double>, tangent: SIMD2<Double>) {
        var xyz = SIMD3<Double>.zero, slope = SIMD3<Double>.zero
        for (i, observer) in observer.enumerated() {
            let micrometers = 0.38 + 0.01 * Double(i)
            // c₂ = 1.4388 cm·K, so c₂ / λT is 0.014388 · mired / λ in µm.
            let c = 0.014388 / micrometers
            let e = exp(c * mired)
            let power = pow(micrometers, -5) / (e - 1)
            xyz += observer * power
            slope -= observer * (power * c * e / (e - 1))
        }
        let weights = SIMD3<Double>(1, 15, 3)
        let d = (xyz * weights).sum(), dSlope = (slope * weights).sum()
        let uv = SIMD2(4 * xyz.x, 6 * xyz.y) / d
        return (uv, (SIMD2(4 * slope.x, 6 * slope.y) - uv * dSlope) / d)
    }

    /// The CIE 1931 2° standard observer (x̄, ȳ, z̄), every 10 nm from 380 to 770 nm (CIE 15).
    static let observer: [SIMD3<Double>] = [
        SIMD3(0.0014, 0.0000, 0.0065), SIMD3(0.0042, 0.0001, 0.0201), SIMD3(0.0143, 0.0004, 0.0679), SIMD3(0.0435, 0.0012, 0.2074),
        SIMD3(0.1344, 0.0040, 0.6456), SIMD3(0.2839, 0.0116, 1.3856), SIMD3(0.3483, 0.0230, 1.7471), SIMD3(0.3362, 0.0380, 1.7721),
        SIMD3(0.2908, 0.0600, 1.6692), SIMD3(0.1954, 0.0910, 1.2876), SIMD3(0.0956, 0.1390, 0.8130), SIMD3(0.0320, 0.2080, 0.4652),
        SIMD3(0.0049, 0.3230, 0.2720), SIMD3(0.0093, 0.5030, 0.1582), SIMD3(0.0633, 0.7100, 0.0782), SIMD3(0.1655, 0.8620, 0.0422),
        SIMD3(0.2904, 0.9540, 0.0203), SIMD3(0.4334, 0.9950, 0.0087), SIMD3(0.5945, 0.9950, 0.0039), SIMD3(0.7621, 0.9520, 0.0021),
        SIMD3(0.9163, 0.8700, 0.0017), SIMD3(1.0263, 0.7570, 0.0011), SIMD3(1.0622, 0.6310, 0.0008), SIMD3(1.0026, 0.5030, 0.0003),
        SIMD3(0.8544, 0.3810, 0.0002), SIMD3(0.6424, 0.2650, 0.0000), SIMD3(0.4479, 0.1750, 0.0000), SIMD3(0.2835, 0.1070, 0.0000),
        SIMD3(0.1649, 0.0610, 0.0000), SIMD3(0.0874, 0.0320, 0.0000), SIMD3(0.0468, 0.0170, 0.0000), SIMD3(0.0227, 0.0082, 0.0000),
        SIMD3(0.0114, 0.0041, 0.0000), SIMD3(0.0058, 0.0021, 0.0000), SIMD3(0.0029, 0.0010, 0.0000), SIMD3(0.0014, 0.0005, 0.0000),
        SIMD3(0.0007, 0.0003, 0.0000), SIMD3(0.0003, 0.0001, 0.0000), SIMD3(0.0002, 0.0001, 0.0000), SIMD3(0.0001, 0.0000, 0.0000),
    ]
}
