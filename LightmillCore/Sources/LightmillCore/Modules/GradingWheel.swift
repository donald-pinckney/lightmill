import Foundation

/// Color Grading's wheel: where a tint sits on it, and the colors it's drawn in.
///
/// Hues are Oklab's, as in `ColorBalanceRGBModule.Wheel`, and go counterclockwise from the
/// right: red just above it, then yellow, green, cyan, blue and magenta. The distance from
/// the center is the strength. The drag, the puck and the drawing all go through here, so
/// the hue under the puck is the one the module adds.
///
/// Points are measured from the wheel's center in radii, x right and y down.
public enum GradingWheel {
    /// The gray in the middle (Oklab lightness).
    static let centerLightness: Float = 0.65

    /// The rim's lightness and chroma at each degree. Lightness goes most of the way from
    /// the center's to where sRGB shows the hue most vividly, so yellow is light enough to
    /// look yellow and blue dark enough to look blue; it stops short so the white puck shows
    /// on yellow. Both are smoothed round the circle, so no hue has a hard edge, and chroma
    /// stays within what sRGB shows, so no hue is clipped into another.
    static let rim: [(lightness: Float, chroma: Float)] = {
        let vivid = smoothed((0..<360).map(mostVividLightness), degrees: 15)
        let lightness = vivid.map { mix(centerLightness, $0, 0.8) }
        let room = (0..<360).map { hue in
            most(upTo: 0.22) { chroma in
                let rgb = sRGB(lightness: lightness[hue], chroma: chroma, hue: Float(hue))
                return rgb.min() >= 0 && rgb.max() <= 1
            }
        }
        let chroma = zip(room, smoothed(room, degrees: 6)).map { min($0, $1) }
        return Array(zip(lightness, chroma))
    }()

    /// The lightness at which sRGB has the most chroma for a hue: there one channel is 0 and
    /// another 1.
    private static func mostVividLightness(hue: Int) -> Float {
        // How much chroma for its lightness before a channel goes negative; the same at any
        // lightness, since light scales with lightness cubed.
        let saturation = most(upTo: 1) { sRGB(lightness: 1, chroma: $0, hue: Float(hue)).min() >= 0 }
        return 1 / cbrtf(sRGB(lightness: 1, chroma: saturation, hue: Float(hue)).max())
    }

    /// The largest value from 0 to `limit` that fits, by halving.
    private static func most(upTo limit: Float, fits: (Float) -> Bool) -> Float {
        var low: Float = 0, high = limit
        for _ in 0..<16 {
            let mid = (low + high) / 2
            if fits(mid) { low = mid } else { high = mid }
        }
        return low
    }

    /// A value per degree, blurred round the circle (Gaussian, `degrees` its deviation).
    private static func smoothed(_ values: [Float], degrees: Float) -> [Float] {
        let reach = Int(3 * degrees), n = values.count
        let weights = (-reach...reach).map { expf(-Float($0 * $0) / (2 * degrees * degrees)) }
        let total = weights.reduce(0, +)
        return (0..<n).map { i in
            zip(-reach...reach, weights).reduce(0) { $0 + values[(i + $1.0 + n) % n] * $1.1 } / total
        }
    }

    private static func xyz(lightness: Float, chroma: Float, hue: Float) -> SIMD3<Float> {
        let angle = hue * .pi / 180
        return Oklab.toXYZ(SIMD3(lightness, chroma * cosf(angle), chroma * sinf(angle)))
    }

    private static func sRGB(lightness: Float, chroma: Float, hue: Float) -> SIMD3<Float> {
        RGBSpace.sRGB.fromXYZ * xyz(lightness: lightness, chroma: chroma, hue: hue)
    }

    /// Where the puck sits for a hue (degrees) and strength (0…1; more stays on the rim).
    public static func point(hue: Float, strength: Float) -> SIMD2<Float> {
        let angle = hue * .pi / 180, distance = clamp(strength, 0, 1)
        return SIMD2(cosf(angle), -sinf(angle)) * distance
    }

    /// The hue (0..<360 degrees) and strength (0…1) at a point; outside is the rim.
    public static func tint(at point: SIMD2<Float>) -> (hue: Float, strength: Float) {
        var hue = atan2f(-point.y, point.x) * 180 / .pi
        if hue < 0 { hue += 360 }
        return (hue >= 360 ? 0 : hue, min((point * point).sum().squareRoot(), 1))
    }

    /// The color drawn for a hue (0..<360 degrees) and strength (0…1), in the working space
    /// (linear Rec.2020).
    static func color(hue: Float, strength: Float) -> SIMD3<Float> {
        let degree = Int(hue), t = hue - Float(degree)
        let a = rim[degree % 360], b = rim[(degree + 1) % 360]
        let lightness = mix(centerLightness, mix(a.lightness, b.lightness, t), strength)
        let chroma = mix(a.chroma, b.chroma, t) * strength
        return RGBSpace.rec2020.fromXYZ * xyz(lightness: lightness, chroma: chroma, hue: hue)
    }

    /// The wheel drawn in a square `size` pixels wide, to be cut to a circle. The corners
    /// have the rim's colors, so the cut edge is clean.
    public static func image(size: Int) -> ImageBuffer {
        var image = ImageBuffer(width: size, height: size)
        let radius = Float(size) / 2
        for y in 0..<size {
            for x in 0..<size {
                let (hue, strength) = tint(at: (SIMD2(Float(x), Float(y)) + 0.5 - radius) / radius)
                image.setRGB(x, y, color(hue: hue, strength: strength))
            }
        }
        return image
    }
}
