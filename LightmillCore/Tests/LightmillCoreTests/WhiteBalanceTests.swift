import XCTest
@testable import LightmillCore

/// White balance as people set it: a light's real temperature and tint, As Shot's too.
final class WhiteBalanceTests: XCTestCase {
    typealias M = ColorCalibrationModule
    let temperature = EditControls.temperature, tint = EditControls.tint

    /// As-shot lights off the curve and on it: an EOS R50's and a FZ83's as LibRaw reads
    /// them (a bit and very magenta), a greenish one, tungsten, daylight and blue shade.
    let lights: [SIMD2<Double>] = [SIMD2(0.3356, 0.3417), WhiteBalance(kelvin: 4390, tint: -57).xy, WhiteBalance(kelvin: 3437, tint: 24).xy,
                                   Chromaticity.planckian(kelvin: 2856), RGBSpace.d65, Chromaticity.daylight(kelvin: 11000)]

    func colors(_ history: EditHistory, _ context: RenderContext) -> [SIMD3<Float>] {
        let m = history.settings(M.self)!.matrix(context: context)
        return [SIMD3(0.4, 0.4, 0.4), SIMD3(0.8, 0.2, 0.1), SIMD3(0.1, 0.6, 0.2), SIMD3(0.1, 0.2, 0.9)].map { m * $0 }
    }

    func assertSame(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>], within tolerance: Float, _ message: String, line: UInt = #line) {
        for (p, q) in zip(a, b) { XCTAssertClose(p, q, tolerance: tolerance, message, line: line) }
    }

    func read(_ history: EditHistory, _ context: RenderContext) -> (Float, Float) {
        (temperature.value(in: history, context: context), tint.value(in: history, context: context))
    }

    // MARK: The scale

    func testKnownIlluminants() {
        // CIE 15's chromaticities, and what they're known as.
        for (name, xy, kelvin) in [("A", SIMD2(0.44757, 0.40745), 2856.0), ("D50", SIMD2(0.34567, 0.35850), 5003),
                                   ("D55", SIMD2(0.33242, 0.34743), 5503), ("D65", SIMD2(0.31271, 0.32902), 6504),
                                   ("D75", SIMD2(0.29902, 0.31485), 7504)] {
            let light = WhiteBalance(xy: xy)
            XCTAssertEqual(light.kelvin, kelvin, accuracy: kelvin * 0.0015, name)
            XCTAssertEqual(light.tint, 0, accuracy: 0.25, name)
        }
        // Off the curve: F2 (cool white fluorescent) is 4230 K and greenish, equal energy
        // 5454 K and magenta.
        let f2 = WhiteBalance(xy: SIMD2(0.37208, 0.37529)), e = WhiteBalance(xy: SIMD2(1.0 / 3, 1.0 / 3))
        XCTAssertEqual(f2.kelvin, 4230, accuracy: 10)
        XCTAssertGreaterThan(f2.tint, 3)
        XCTAssertEqual(e.kelvin, 5454, accuracy: 10)
        XCTAssertLessThan(e.tint, -20)
        // The photo in #88.
        XCTAssertEqual(WhiteBalance(xy: SIMD2(0.3356, 0.3417)).kelvin, 5360, accuracy: 10)
    }

    func testEveryTemperatureAndTintReadsBack() {
        for kelvin in [2000.0, 2222, 2856, 3500, 3999, 4001, 4500, 5000, 5360, 6504, 8000, 12000, 15000, 24000] {
            for t in stride(from: -150.0, through: 150, by: 25) {
                let light = WhiteBalance(kelvin: kelvin, tint: t), xy = light.xy
                XCTAssertGreaterThan(min(xy.x, xy.y), 0, "\(light)")
                XCTAssertLessThanOrEqual(xy.x + xy.y, 1 + 1e-9, "\(light) is a light that can't be")
                let back = WhiteBalance(xy: xy)
                XCTAssertEqual(back.kelvin, kelvin, accuracy: kelvin * 1e-6, "\(light)")
                // Very warm and very green stops at the greenest light there is.
                if xy.x + xy.y < 1 - 1e-9 { XCTAssertEqual(back.tint, t, accuracy: 1e-4, "\(light)") }
                else { XCTAssertTrue(back.tint < t && back.tint > 25, "\(light) stopped at \(back.tint)") }
            }
        }
        XCTAssertEqual(WhiteBalance(xy: WhiteBalance(kelvin: 4000, tint: 100).xy).tint, 100, accuracy: 1e-4, "no stop from 4000 K up")
        // Bluer than any black body.
        XCTAssertEqual(WhiteBalance(xy: SIMD2(0.2, 0.2)).kelvin, 100_000, accuracy: 1)
    }

    /// Dragging across 4000 K, where the CIE's daylight starts off the black body, changes
    /// the picture as smoothly as anywhere else.
    func testNoJumpAlongTheSlider() {
        let v = SIMD3<Float>(repeating: 0.4)
        func gray(_ kelvin: Double, _ tint: Double) -> SIMD3<Float> {
            var m = M(); m.setWhiteBalance(WhiteBalance(kelvin: kelvin, tint: tint))
            return m.matrix(context: RenderContext()) * v
        }
        for tint in [-100.0, 0, 30] {
            // The gray's change per mired, and how much that differs from the mired before.
            var last: SIMD3<Float>?, bend: Float = 0
            for mired in stride(from: 100.0, to: 400, by: 1) {
                let d = gray(1e6 / (mired + 1), tint) - gray(1e6 / mired, tint)
                if let last { bend = max(bend, abs(d.x - last.x), abs(d.y - last.y), abs(d.z - last.z)) }
                last = d
            }
            XCTAssertLessThan(bend, 0.001, "tint \(tint)")
            let across = gray(3995, tint) - gray(4005, tint)
            XCTAssertLessThan(max(abs(across.x), abs(across.y), abs(across.z)), 0.004)
        }
    }

    // MARK: As Shot

    func testAsShotReadsAsTheLight() {
        let h = EditHistory.sceneReferredDefaults()
        for xy in lights {
            let light = WhiteBalance(xy: xy), (k, t) = read(h, RenderContext(asShotIlluminant: xy))
            XCTAssertEqual(Double(k), light.kelvin, accuracy: 0.01)
            XCTAssertEqual(Double(t), light.tint, accuracy: 0.001)
        }
    }

    /// Typing the values As Shot shows gives the same picture, whichever is typed first.
    func testTypingAsShotsValuesChangesNothing() {
        let start = EditHistory.sceneReferredDefaults()
        for xy in lights {
            let context = RenderContext(asShotIlluminant: xy)
            let (k, t) = read(start, context)
            for order in [[(temperature, k), (tint, t)], [(tint, t), (temperature, k)]] {
                var exact = start, rounded = start
                for (control, value) in order {
                    control.set(value, in: &exact, context: context)
                    assertSame(colors(exact, context), colors(start, context), within: 2e-5, "\(k) K, \(t): touching \(control.title)")
                    control.set(value.rounded(), in: &rounded, context: context)
                }
                XCTAssertFalse(exact.settings(M.self)!.isAsShot, "a value someone set stays that value on other photos")
                for (p, q) in zip(colors(rounded, context), colors(start, context)) {
                    XCTAssertClose(p, q, tolerance: 0.004 * q.max(), "\(k) K, \(t), as shown")
                }
            }
        }
    }

    func testMovingOneKeepsTheOther() {
        let context = RenderContext(asShotIlluminant: lights[1])
        let start = EditHistory.sceneReferredDefaults(), (k, t) = read(start, context)
        var h = start
        temperature.set(5200, in: &h, context: context)
        XCTAssertEqual(read(h, context).0, 5200, accuracy: 0.05)
        XCTAssertEqual(read(h, context).1, t, accuracy: 0.01)
        XCTAssertEqual(h.changedControls(from: start, context: context).map(\.id), [temperature.id], "only what was moved is edited")
        h = start
        // A drag: many small changes, each from the last one's result.
        for step in 0...400 { tint.set(t + Float(step) / 10, in: &h, context: context) }
        XCTAssertEqual(read(h, context).0, k, accuracy: 0.1)
        XCTAssertEqual(read(h, context).1, t + 40, accuracy: 0.01)
        XCTAssertEqual(h.changedControls(from: start, context: context).map(\.id), [tint.id])
    }

    func testPositiveTintIsMoreMagentaAndHigherKelvinWarmer() {
        let context = RenderContext(asShotIlluminant: RGBSpace.d65), start = EditHistory.sceneReferredDefaults()
        var magenta = start, green = start, warm = start
        tint.set(40, in: &magenta, context: context)
        tint.set(-40, in: &green, context: context)
        temperature.set(8000, in: &warm, context: context)
        let m = colors(magenta, context)[0], g = colors(green, context)[0], w = colors(warm, context)[0]
        XCTAssertTrue(m.x > m.y && m.z > m.y, "\(m)")
        XCTAssertTrue(g.x < g.y && g.z < g.y, "\(g)")
        XCTAssertTrue(w.x > w.y && w.y > w.z, "\(w)")
    }

    /// Resetting both is As Shot again, so pasting the edit is As Shot on the next photo.
    func testResettingBothIsAsShotAgain() {
        let context = RenderContext(asShotIlluminant: lights[0]), start = EditHistory.sceneReferredDefaults()
        var h = start
        temperature.set(7000, in: &h, context: context)
        tint.set(20, in: &h, context: context)
        h.apply([.reset(control: temperature.id)], start: start, context: context)
        XCTAssertFalse(h.settings(M.self)!.isAsShot)
        XCTAssertEqual(read(h, context).1, 20, accuracy: 0.01)
        h.apply([.reset(control: tint.id)], start: start, context: context)
        XCTAssertEqual(h.current(ModuleInstanceID(operation: M.operation))?.params, start.current(ModuleInstanceID(operation: M.operation))?.params)
        XCTAssertTrue(h.changedControls(from: start, context: context).isEmpty)
    }

    func testPastingAsShotStaysAsShot() {
        let source = EditHistory.sceneReferredDefaults(), other = RenderContext(asShotIlluminant: lights[3])
        var target = source
        temperature.set(9000, in: &target, context: other)
        let pasted = target.pasting(source)
        XCTAssertTrue(pasted.settings(M.self)!.isAsShot)
        XCTAssertEqual(read(pasted, other).0, 2856, accuracy: 10)
        // Set values are the same light on every photo.
        var set = source
        temperature.set(4800, in: &set, context: RenderContext(asShotIlluminant: lights[0]))
        XCTAssertEqual(read(source.pasting(set), other).0, 4800, accuracy: 0.1)
    }

    // MARK: Photos without a known light

    /// A JPEG starts from D65, its own white, and isn't changed by going there.
    func testPhotosWithoutAnAsShotLight() {
        var context = RenderContext(); context.sceneReferred = false
        let start = EditHistory.defaults(isRaw: false)
        let (k, t) = read(start, context)
        XCTAssertEqual(k, 6504, accuracy: 10)
        XCTAssertEqual(t, 0, accuracy: 0.5)
        var h = start
        tint.set(t, in: &h, context: context)
        assertSame(colors(h, context), [SIMD3(0.4, 0.4, 0.4), SIMD3(0.8, 0.2, 0.1), SIMD3(0.1, 0.6, 0.2), SIMD3(0.1, 0.2, 0.9)],
                   within: 0.003, "unchanged")
        temperature.set(9000, in: &h, context: context)
        h.apply([.reset(control: temperature.id)], start: start, context: context)
        XCTAssertTrue(h.changedControls(from: start, context: context).isEmpty)
        // A raw whose light can't be read, or a monochrome one: As Shot develops as D65.
        let raw = read(.sceneReferredDefaults(), RenderContext())
        XCTAssertEqual(raw.0, 6504, accuracy: 10)
        XCTAssertEqual(raw.1, 0, accuracy: 0.5)
    }

    // MARK: Stored edits

    /// What darktable and earlier versions stored renders bit for bit as it did (these
    /// numbers are from 0.1.0-alpha.3), and reads as the light it is.
    func testStoredIlluminantsRenderAsBefore() throws {
        for (kind, kelvin, x, y, expected, reads) in Self.stored {
            var m = M()
            m.illuminant = kind.rawValue; m.temperature = kelvin; m.x = x; m.y = y
            let context = RenderContext(asShotIlluminant: SIMD2(0.3356, 0.3417))
            let out = m.matrix(context: context) * SIMD3(0.8, 0.4, 0.2)
            XCTAssertEqual([out.x, out.y, out.z].map(\.bitPattern), expected, "\(kind) \(kelvin)")
            let light = m.whiteBalance(context: context)
            XCTAssertEqual(light.kelvin, reads.0, accuracy: reads.0 * 0.002, "\(kind) \(kelvin)")
            XCTAssertEqual(light.tint, reads.1, accuracy: 0.3, "\(kind) \(kelvin)")
            // And through a darktable sidecar.
            let blob = try XCTUnwrap(m.darktableBlob(version: M.sidecarVersion))
            XCTAssertEqual(try M(darktable: blob, version: M.sidecarVersion).matrix(context: context), m.matrix(context: context))
        }
    }

    static let stored: [(M.Illuminant, Float, Float, Float, [UInt32], (Double, Double))] = [
        (.daylight, 5003, 0.333, 0.333, [1062001831, 1053605973, 1045223709], (6504, 0)),
        (.daylight, 4400, 0.333, 0.333, [1061504860, 1053908424, 1047961822], (5484, -1.9)),
        (.daylight, 3200, 0.333, 0.333, [1059829857, 1054918050, 1053118142], (3720, -3.6)),
        (.daylight, 8000, 0.333, 0.333, [1063192946, 1052834160, 1039136205], (13952, 4.3)),
        (.blackBody, 2500, 0.333, 0.333, [1058224289, 1055661536, 1059166387], (2782, -3.5)),
        (.custom, 5003, 0.38, 0.36, [1060455879, 1054755730, 1047296776], (4893, -38.1)),
        (.a, 5003, 0.333, 0.333, [1059123703, 1055273087, 1056303102], (3238, -3.9)),
        (.pipeline, 5003, 0.333, 0.333, [1061997773, 1053609165, 1045220557], (6504, 0)),
        (.asShot, 5003, 0.333, 0.333, [1061219226, 1054143248, 1047563804], (5365, -13.1)),
    ]

    /// New edits are darktable's own "custom" illuminant and survive its sidecar.
    func testNewEditsRoundTripThroughASidecar() throws {
        let context = RenderContext(asShotIlluminant: lights[0])
        var h = EditHistory.sceneReferredDefaults()
        temperature.set(4300, in: &h, context: context)
        tint.set(-35, in: &h, context: context)
        let m = try XCTUnwrap(h.settings(M.self))
        XCTAssertEqual(m.illuminant, M.Illuminant.custom.rawValue)
        var sidecar = XMPSidecar()
        sidecar.setHistory(h)
        let back = try XMPSidecar(data: sidecar.data()).history
        XCTAssertEqual(back.settings(M.self)?.matrix(context: context), m.matrix(context: context))
        XCTAssertEqual(read(back, context).0, 4300, accuracy: 0.05)
        XCTAssertEqual(read(back, context).1, -35, accuracy: 0.01)
    }

    /// An imported edit whose adaptation is off ("none (bypass)") starts from where it is
    /// and responds.
    func testAdaptationTurnedOffComesOn() {
        var m = M(); m.adaptation = M.Adaptation.none.rawValue; m.temperature = 3000
        var h = EditHistory(); h.update(m)
        let context = RenderContext()
        XCTAssertEqual(read(h, context).0, 6504, accuracy: 10)
        temperature.set(9000, in: &h, context: context)
        XCTAssertEqual(read(h, context).0, 9000, accuracy: 0.1)
    }

    // MARK: Typing

    func testTypedValues() {
        let us = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")
        let k = temperature.display, plain = ValueDisplay.ev
        XCTAssertEqual(k.typed(5359.7, locale: us), "5359.7")
        for locale in [us, german] { XCTAssertEqual(k.parse(k.typed(5359.7, locale: locale), locale: locale) ?? 0, 5359.7, accuracy: 0.01) }
        XCTAssertEqual(k.parse("5,360", locale: us), 5360)
        XCTAssertEqual(k.parse("5.360", locale: german), 5360)
        XCTAssertEqual(k.parse("5,360.5", locale: us), 5360.5)
        XCTAssertEqual(plain.parse("0,7", locale: us), 0.7)
        XCTAssertEqual(plain.parse("0,700", locale: us), 0.7)
        XCTAssertEqual(plain.parse("−1.25", locale: us), -1.25)
        XCTAssertEqual(plain.parse("1.250", locale: us), 1.25)
        XCTAssertNil(k.parse("warm", locale: us))
    }
}
