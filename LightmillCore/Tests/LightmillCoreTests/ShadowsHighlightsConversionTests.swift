import XCTest
@testable import LightmillCore

/// darktable's shadows & highlights as a Tone Equalizer, from its response measured on
/// flat grey patches with darktable 5.6.
final class ShadowsHighlightsConversionTests: XCTestCase {
    func item(shadows: Float, highlights: Float, white: Float = 0) -> HistoryItem {
        var d = Data()
        func i32(_ v: Int32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func f(_ v: Float) { withUnsafeBytes(of: v.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        i32(0); f(100); f(shadows); f(white); f(highlights); f(0); f(50); f(100); f(50); i32(0); f(0.000001); i32(1)
        return HistoryItem(operation: "shadhi", moduleVersion: 5, params: d)
    }

    func testMeasuredResponse() {
        typealias C = ShadowsHighlightsConversion
        // Measured points: shadows +50 lifts L* 18 by 7.37; highlights mirror it.
        XCTAssertEqual(C.lightness(18, shadows: 50, highlights: 0, whitePoint: 0), 25.37, accuracy: 0.01)
        XCTAssertEqual(C.lightness(82, shadows: 0, highlights: -50, whitePoint: 0), 74.63, accuracy: 0.01)
        XCTAssertEqual(C.lightness(50, shadows: 0, highlights: 0, whitePoint: 0), 50, accuracy: 0.01)
        // Combined settings, from a separate darktable render (not in the tables).
        XCTAssertEqual(C.lightness(70, shadows: 0, highlights: 63, whitePoint: 4.4), 78.81, accuracy: 0.3)
    }

    func testBecomesToneEqualizerBeforeToneMapping() throws {
        let h = EditHistory(items: EditHistory.defaults(isRaw: true).items + [item(shadows: 50, highlights: -50)], order: .v50)
        let plan = Pipeline.plan(EditGraph(darktable: h, isRaw: true))
        let te = try XCTUnwrap(plan.steps.firstIndex { $0.instance.operation == "shadhi" })
        let tm = try XCTUnwrap(plan.steps.firstIndex { $0.module is SigmoidModule })
        XCTAssertLessThan(te, tm, "before tone mapping, where Tone Equalizer works")
        let module = try XCTUnwrap(plan.steps[te].module as? ToneEqualizerModule)
        XCTAssertGreaterThan(module.gains[1], 0.2, "deep shadows lifted")
        XCTAssertLessThan(module.gains[7], -0.05, "highlights held back")
        XCTAssertTrue(plan.notes.contains { $0.detail.contains("shadows & highlights converted") })
        // Nothing set: nothing added.
        let neutral = EditHistory(items: EditHistory.defaults(isRaw: true).items + [item(shadows: 0, highlights: 0)], order: .v50)
        XCTAssertFalse(Pipeline.plan(EditGraph(darktable: neutral, isRaw: true)).steps.contains { $0.instance.operation == "shadhi" })
    }
}
