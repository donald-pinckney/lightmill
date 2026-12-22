import XCTest
@testable import LightmillCore

/// Color Grading's wheel: the color under the puck is the one the module adds.
final class GradingWheelTests: XCTestCase {
    typealias Wheel = ColorBalanceRGBModule.Wheel

    func oklabHue(_ rgb: SIMD3<Float>, in space: RGBSpace) -> Float {
        let lab = Oklab.fromXYZ(space.toXYZ * rgb)
        return atan2f(lab.z, lab.y) * 180 / .pi
    }

    /// The angle between two hues, 0…180 degrees.
    func apart(_ a: Float, _ b: Float) -> Float { abs((a - b).remainder(dividingBy: 360)) }

    /// The hue on screen at a point of the wheel, from the bytes the app shows.
    func drawnHue(at point: SIMD2<Float>, size: Int, bytes: [UInt8]) -> Float {
        let p = (point + 1) * Float(size) / 2
        let i = 4 * (min(Int(p.y), size - 1) * size + min(Int(p.x), size - 1))
        func linear(_ k: Int) -> Float { Transfer.srgbDecode(Float(bytes[i + k]) / 255) }
        return oklabHue(SIMD3(linear(0), linear(1), linear(2)), in: .sRGB)
    }

    /// Dragging the puck to a color on the wheel gives a gray patch that color, for each
    /// wheel, all the way round. (The module adds a straight line in linear light, so its
    /// hue bends a little from Oklab's: up to 13° here, for weak orange highlights.)
    func testAGrayPatchTurnsTheColorUnderThePuck() {
        let size = 256
        let bytes = OutputEncoder.rgba8(GradingWheel.image(size: size), space: .sRGB)
        let wheels: [(String, WritableKeyPath<ColorBalanceRGBModule, Wheel>, gray: Float)] = [
            ("shadows", \.shadows, 0.05), ("midtones", \.midtones, 0.1845), ("highlights", \.highlights, 0.6),
        ]
        for degrees in stride(from: Float(0), to: 360, by: 10) {
            for distance in [Float(0.95), 0.5] {
                let angle = degrees * .pi / 180
                let point = SIMD2(cosf(angle), sinf(angle)) * distance     // where the pointer is
                let drawn = drawnHue(at: point, size: size, bytes: bytes)
                let (hue, strength) = GradingWheel.tint(at: point)
                for (name, wheel, gray) in wheels {
                    var m = ColorBalanceRGBModule()
                    m[keyPath: wheel] = Wheel(chroma: strength * 0.5, hue: hue)
                    var patch = ImageBuffer(width: 1, height: 1)
                    patch.setRGB(0, 0, SIMD3(repeating: gray))
                    m.process(&patch, context: RenderContext())
                    let added = oklabHue(patch.rgb(0, 0), in: .rec2020)
                    XCTAssertLessThan(apart(drawn, added), 15,
                                      "\(name) at \(degrees)° clockwise, \(distance) out: drawn \(drawn)°, added \(added)°")
                }
            }
        }
    }

    /// The puck is drawn where it was dragged to, and stays on the wheel outside it.
    func testThePuckStaysUnderThePointer() {
        for degrees in stride(from: Float(0), to: 360, by: 15) {
            let angle = degrees * .pi / 180, direction = SIMD2(cosf(angle), sinf(angle))
            for distance in [Float(0.1), 0.6, 1, 1.7] {
                let (hue, strength) = GradingWheel.tint(at: direction * distance)
                let puck = GradingWheel.point(hue: hue, strength: strength)
                XCTAssertClose(puck.x, direction.x * min(distance, 1), tolerance: 1e-4)
                XCTAssertClose(puck.y, direction.y * min(distance, 1), tolerance: 1e-4)
                XCTAssertTrue((0..<360).contains(hue))
            }
        }
        XCTAssertEqual(GradingWheel.tint(at: .zero).strength, 0)
        // An edit from darktable can be stronger than the wheel shows.
        XCTAssertClose(GradingWheel.point(hue: 0, strength: 2).x, 1, tolerance: 1e-6)
    }

    /// The arrangement photographers know from other editors: red to the right, then
    /// counterclockwise yellow, green, cyan, blue and magenta.
    func testTheWheelGoesTheFamiliarWayRound() {
        let size = 256
        let bytes = OutputEncoder.rgba8(GradingWheel.image(size: size), space: .sRGB)
        let primaries: [(String, SIMD3<Float>, SIMD2<Float>)] = [
            ("red", SIMD3(1, 0, 0), SIMD2(0.8, -0.45)), ("yellow", SIMD3(1, 1, 0), SIMD2(-0.3, -0.85)),
            ("green", SIMD3(0, 1, 0), SIMD2(-0.7, -0.55)), ("cyan", SIMD3(0, 1, 1), SIMD2(-0.9, 0.2)),
            ("blue", SIMD3(0, 0, 1), SIMD2(-0.1, 0.9)), ("magenta", SIMD3(1, 0, 1), SIMD2(0.75, 0.45)),
        ]
        for (name, rgb, point) in primaries {
            XCTAssertLessThan(apart(drawnHue(at: point, size: size, bytes: bytes), oklabHue(rgb, in: .sRGB)), 10, name)
        }
    }

    /// Yellow is only yellow when it's light (darker, it's olive), and blue when it's dark.
    /// The lightness changes gradually, so there's no edge between them.
    func testEachHueIsAsLightAsItsName() {
        func lightness(_ hue: Int) -> Float { GradingWheel.rim[hue % 360].lightness }
        XCTAssertGreaterThan(lightness(110), 0.8, "yellow")
        XCTAssertLessThan(lightness(264), 0.62, "blue")
        XCTAssertLessThan((0..<360).map(lightness).max()!, 0.9, "the white puck shows on every hue")
        for hue in 0..<360 { XCTAssertLessThan(abs(lightness(hue + 1) - lightness(hue)), 0.01, "\(hue)°") }
    }

    /// Every hue fits in sRGB, so none is clipped into another; the center is gray.
    func testTheWheelsColorsFitTheScreen() {
        let toSRGB = RGBSpace.rec2020.to(.sRGB)
        for hue in 0..<360 {
            for strength in stride(from: Float(0), through: 1, by: 0.1) {
                let c = toSRGB * GradingWheel.color(hue: Float(hue), strength: strength)
                XCTAssertGreaterThanOrEqual(c.min(), -1e-3, "\(hue)°, \(strength)")
                XCTAssertLessThanOrEqual(c.max(), 1 + 1e-3, "\(hue)°, \(strength)")
            }
        }
        let center = GradingWheel.color(hue: 0, strength: 0)
        XCTAssertClose(center, SIMD3(repeating: center.y), tolerance: 1e-3)
    }
}
