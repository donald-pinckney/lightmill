import XCTest
@testable import LightmillCore

final class ColorEqualizerTests: XCTestCase {
    /// An Oklab colour at lightness 0.62, chroma `c`, hue `h` degrees, in linear Rec.2020.
    func colour(_ c: Float, _ h: Float) -> SIMD3<Float> {
        let lab = SIMD3<Float>(0.62, c * cosf(h * .pi / 180), c * sinf(h * .pi / 180))
        let l = Oklab.m2Inv * lab
        return ColorEqualizerModule.fromLMS * (l * l * l)
    }

    func lch(_ rgb: SIMD3<Float>) -> (l: Float, c: Float, h: Float) {
        let lms = ColorEqualizerModule.toLMS * rgb
        let lab = Oklab.m2 * SIMD3(Oklab.cbrt(lms.x), Oklab.cbrt(lms.y), Oklab.cbrt(lms.z))
        var h = atan2f(lab.z, lab.y) * 180 / .pi
        if h < 0 { h += 360 }
        return (lab.x, (lab.y * lab.y + lab.z * lab.z).squareRoot(), h)
    }

    func render(_ m: ColorEqualizerModule, _ colours: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var img = ImageBuffer(width: colours.count, height: 1)
        for (x, c) in colours.enumerated() { img.setRGB(x, 0, c) }
        m.process(&img, context: RenderContext())
        return (0..<colours.count).map { img.rgb($0, 0) }
    }

    func testSettingsRoundTripThroughDarktablesFormat() throws {
        var m = ColorEqualizerModule()
        m.saturation[2] = 1.4; m.hue[5] = -12; m.brightness[0] = 0.8; m.hueShift = 5
        let blob = m.darktableBlob()
        XCTAssertEqual(blob.count, 128, "dt_iop_colorequal_params_t v4")
        XCTAssertEqual(try ColorEqualizerModule(darktable: blob, version: 4), m)
        XCTAssertTrue(ColorEqualizerModule().isNeutral)
        XCTAssertEqual(m.unsupportedFeatures, [], "Lightmill's own edits don't ask for darktable's spatial smoothing")
        var dt = m; dt.useFilter = true
        XCTAssertEqual(dt.unsupportedFeatures.count, 1)
    }

    func testNeutralDoesNothing() {
        let cols = (0..<24).map { colour(0.08, Float($0) * 15) }
        XCTAssertEqual(render(ColorEqualizerModule(), cols), cols)
    }

    /// What darktable 5.6 does on a hue wheel (Oklab chroma 0.04): red's saturation at 0
    /// greys reds out around 25° and leaves blues; overshoot nearby stays modest.
    func testTakingOneHuesSaturationOut() {
        var m = ColorEqualizerModule(); m.saturation[0] = 0
        let hues = stride(from: Float(0), to: 360, by: 5).map { $0 }
        let out = render(m, hues.map { colour(0.04, $0) })
        let ratio = zip(hues, out).map { (h, o) in lch(o).c / 0.04 }
        func at(_ h: Float) -> Float { ratio[Int(h / 5)] }
        XCTAssertLessThan(at(25), 0.01, "red node greyed")
        XCTAssertLessThan(at(10), 0.35); XCTAssertLessThan(at(40), 0.35)
        XCTAssertEqual(at(160), 1, accuracy: 0.03, "green untouched")
        XCTAssertEqual(at(250), 1, accuracy: 0.03, "blue untouched")
        XCTAssertLessThan(ratio.max()!, 1.3, "darktable overshoots to 1.25")
        XCTAssertGreaterThan(ratio.max()!, 1.05)
    }

    func testSaturationHueAndBrightness() {
        let names = 0..<8
        // Saturation 2 everywhere: chroma × 2.5 on a muted colour (darktable, without its
        // spatial smoothing: 2.45–2.47).
        var sat = ColorEqualizerModule(); for i in names { sat.saturation[i] = 2 }
        XCTAssertEqual(lch(render(sat, [colour(0.04, 160)])[0]).c / 0.04, 2.55, accuracy: 0.03)
        // Hue: the green node's colour turns by the setting.
        var hue = ColorEqualizerModule(); hue.hue[3] = 30
        XCTAssertEqual(lch(render(hue, [colour(0.08, 159.4)])[0]).h, 189.4, accuracy: 0.5)
        // Brightness 2 on red: about 0.7, 1.5 and 2.5 stops at chroma 0.04, 0.08, 0.13
        // (darktable: 0.72, 1.54, 2.52; its blues brighten a few % less); greys don't move.
        var br = ColorEqualizerModule(); br.brightness[0] = 2
        let base = [colour(0.04, 25), colour(0.08, 25), colour(0.13, 25), SIMD3<Float>(repeating: 0.2)]
        let out = render(br, base)
        let lumW = RGBSpace.rec2020.luminance
        let stops = zip(base, out).map { log2((lumW * $1).sum() / (lumW * $0).sum()) }
        XCTAssertEqual(stops[0], 0.77, accuracy: 0.1)
        XCTAssertEqual(stops[1], 1.54, accuracy: 0.1)
        XCTAssertEqual(stops[2], 2.5, accuracy: 0.25)
        XCTAssertEqual(stops[3], 0, accuracy: 1e-5)

        // Lighter colours of the same chroma change less (darktable, blue doubled, chroma
        // 0.04: 1.38 stops at Oklab lightness 0.35, 0.56 at 0.88).
        func colourAt(_ l: Float, _ c: Float, _ h: Float) -> SIMD3<Float> {
            let lab = SIMD3<Float>(l, c * cosf(h * .pi / 180), c * sinf(h * .pi / 180))
            let lms = Oklab.m2Inv * lab
            return ColorEqualizerModule.fromLMS * (lms * lms * lms)
        }
        var blue = ColorEqualizerModule(); blue.brightness[5] = 2
        for (l, expected) in [(Float(0.35), Float(1.38)), (0.88, 0.56)] {
            let c = colourAt(l, 0.04, 250), o = render(blue, [c])[0]
            XCTAssertEqual(log2((lumW * o).sum() / (lumW * c).sum()), expected, accuracy: 0.15, "lightness \(l)")
        }
    }

    /// Near-greys are protected by the saturation threshold (darktable's default 0.1).
    func testThresholdProtectsNeutrals() {
        var m = ColorEqualizerModule(); for i in 0..<8 { m.saturation[i] = 2 }
        let ratio = { (c: Float) in self.lch(self.render(m, [self.colour(c, 100)])[0]).c / c }
        XCTAssertLessThan(ratio(0.003), 1.5)
        XCTAssertGreaterThan(ratio(0.02), 2.5)
        m.threshold = 0
        XCTAssertGreaterThan(ratio(0.003), 2.5)
    }

    /// Node placement moves every node together.
    func testNodePlacement() {
        var m = ColorEqualizerModule(); m.saturation[0] = 0; m.hueShift = 20
        XCTAssertLessThan(lch(render(m, [colour(0.04, 45.2)])[0]).c, 0.001)
        XCTAssertGreaterThan(lch(render(m, [colour(0.04, 0)])[0]).c, 0.02)
    }

    /// A blue sky from one of the user's edits (cyan and blue at saturation 0.75 / 0.66,
    /// brightness 1.31 / 1.43), on a flat patch through darktable 5.6: Oklab L 0.558,
    /// C 0.114 at 259.4° became L 0.670, C 0.100.
    func testMatchesDarktableOnASky() {
        var m = ColorEqualizerModule()
        m.saturation[4] = 0.7486; m.saturation[5] = 0.6592
        m.brightness[4] = 1.3073; m.brightness[5] = 1.4302
        let lab = SIMD3<Float>(0.558, 0.114 * cosf(259.4 * .pi / 180), 0.114 * sinf(259.4 * .pi / 180))
        let l = Oklab.m2Inv * lab
        let out = lch(render(m, [ColorEqualizerModule.fromLMS * (l * l * l)])[0])
        // Close, not exact: darktable's curve leans a little further towards lavender's
        // untouched node here (Lightmill: L 0.69, C 0.085).
        XCTAssertEqual(out.l, 0.670, accuracy: 0.025)
        XCTAssertEqual(out.c, 0.100, accuracy: 0.02)
    }
}
