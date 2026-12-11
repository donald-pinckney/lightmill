import XCTest
@testable import LightmillCore

final class ToneMappingConversionTests: XCTestCase {
    /// An AgX item as darktable 5.6 writes it (version 7): darktable's defaults, with
    /// `contrast` (the only setting the user's 259 AgX edits change).
    static func agx(contrast: Float = 3.0, toe: Float = 1.5, whiteEV: Float = 6.5, enabled: Bool = true) -> HistoryItem {
        var floats = [Float](repeating: 0, count: 36)
        let defaults: [Int: Float] = [1: 1, 2: 1, 3: 1, 4: 0.6, 5: -10, 6: whiteEV, 7: 0.1, 8: 0.606060606, 9: 0.18,
                                      10: contrast, 13: toe, 14: 3.3, 15: 2.2, 18: 1, 27: 1, 28: 1]
        for (i, v) in defaults { floats[i] = v }
        var w = BlobWriter()
        for (i, v) in floats.enumerated() { [16, 19, 20, 35].contains(i) ? w.i32(0) : w.f32(v) }
        return HistoryItem(operation: "agx", moduleVersion: 7, enabled: enabled, params: w.data)
    }

    func history(_ items: [HistoryItem]) -> EditHistory { EditHistory(items: items, order: .v50) }

    /// darktable 5.6's AgX output for a grey ramp (linear display values, contrast 3.0),
    /// measured with darktable-cli; the conversion is within 2.5 levels in 8-bit sRGB.
    func testConversionMatchesDarktablesAgX() {
        let measured: [(ev: Float, out: Float)] = [(-4, 0.0048), (-2, 0.028), (0, 0.1863), (2, 0.6174), (4, 0.913), (6, 0.9926)]
        let curve = ToneMappingConversion.sigmoid(fromAgX: Self.agx(contrast: 3.0)).module.curve
        func encode(_ v: Float) -> Float { v <= 0.0031308 ? 12.92 * v : 1.055 * powf(v, 1 / 2.4) - 0.055 }
        for (ev, out) in measured {
            XCTAssertEqual(encode(curve(0.1845 * powf(2, ev))) * 255, encode(out) * 255, accuracy: 2.5, "EV \(ev)")
        }
    }

    /// With a stronger toe (as 109 of the user's AgX edits have): darktable 5.6's output at
    /// contrast 3.5, toe power 2.1, measured the same way.
    func testConversionFollowsAgXsToe() {
        let measured: [(ev: Float, out: Float)] = [(-6, 0.00012), (-4, 0.00106), (-2, 0.01355), (0, 0.18732), (2, 0.68861),
                                                   (4, 0.94376), (6, 0.99554)]
        let curve = ToneMappingConversion.sigmoid(fromAgX: Self.agx(contrast: 3.5, toe: 2.1)).module.curve
        func encode(_ v: Float) -> Float { v <= 0.0031308 ? 12.92 * v : 1.055 * powf(v, 1 / 2.4) - 0.055 }
        for (ev, out) in measured {
            XCTAssertEqual(encode(curve(0.1845 * powf(2, ev))) * 255, encode(out) * 255, accuracy: 2.5, "EV \(ev)")
        }
        // Between measured settings: in between.
        let mid = ToneMappingConversion.fit(contrast: 3.25, toe: 1.65, shoulder: 3.3)
        XCTAssertEqual(mid.contrast, (1.44 + 1.54 + 1.68 + 1.81) / 4, accuracy: 1e-4)
        XCTAssertEqual(mid.skew, (-0.06 - 0.22 - 0.06 - 0.24) / 4, accuracy: 1e-4)
    }

    func testAgXRendersAsItsConversion() {
        let plan = Pipeline.plan(history([Self.agx(contrast: 3.5)]))
        let tone = plan.steps.compactMap { $0.module as? SigmoidModule }
        XCTAssertEqual(tone.count, 1, "one tone mapping, not the conversion plus a default")
        XCTAssertEqual(tone.first?.contrast ?? 0, 1.68, accuracy: 1e-4)
        XCTAssertEqual(plan.notes.map(\.kind), [.partial])
        XCTAssertTrue(plan.notes[0].detail.contains("AgX"), plan.notes[0].detail)
        // Settings the fit doesn't cover are named.
        XCTAssertTrue(Pipeline.plan(history([Self.agx(whiteEV: 4)])).notes[0].detail.contains("white relative exposure"))
        // Switched off in darktable: no tone mapping, as there.
        XCTAssertTrue(Pipeline.plan(history([Self.agx(enabled: false)])).steps.isEmpty)
    }

    func testEditingToneMappingTakesOverFromAgX() {
        var h = history([Self.agx(contrast: 3.5)])
        let tone = ModuleInstanceID(operation: SigmoidModule.operation)
        // The panel shows the conversion.
        XCTAssertTrue(h.isEnabled(tone))
        XCTAssertEqual(h.settings(SigmoidModule.self)?.contrast ?? 0, 1.68, accuracy: 1e-4)
        // A change records sigmoid, which replaces AgX in the render.
        var changed = h.settings(SigmoidModule.self)!
        changed.contrast = 2.5
        h.update(changed)
        let steps = Pipeline.plan(h).steps.compactMap { $0.module as? SigmoidModule }
        XCTAssertEqual(steps.map(\.contrast), [2.5])
        // darktable gets the sigmoid, and AgX switched off.
        let forDarktable = h.forDarktableRelease()
        XCTAssertEqual(forDarktable.current(ModuleInstanceID(operation: "agx"))?.enabled, false)
        XCTAssertEqual(history([Self.agx()]).forDarktableRelease(), history([Self.agx()]), "untouched: AgX as it was")
        // Undo brings the conversion back.
        h.end -= 1
        XCTAssertEqual(Pipeline.plan(h).steps.compactMap { $0.module as? SigmoidModule }.first?.contrast ?? 0, 1.68, accuracy: 1e-4)
    }

    func testTurningToneMappingOffInAnAgXEdit() {
        var h = history([Self.agx()])
        h.setEnabled(false, for: ModuleInstanceID(operation: SigmoidModule.operation))
        XCTAssertFalse(h.isEnabled(ModuleInstanceID(operation: SigmoidModule.operation)))
        XCTAssertTrue(Pipeline.plan(h).steps.isEmpty, "off means off, with no default added")
    }
}
