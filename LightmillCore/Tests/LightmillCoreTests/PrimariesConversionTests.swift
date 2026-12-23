import XCTest
@testable import LightmillCore

/// darktable's rgb primaries as a Color Calibration mix, against matrices measured from
/// darktable 5.6 (raw stages and the module only, linear Rec.2020 out), with linear
/// Rec.709 and Rec.2020 as darktable's working space.
final class PrimariesConversionTests: XCTestCase {
    func item(_ v: [Float]) -> HistoryItem {
        var d = Data()
        for x in v { withUnsafeBytes(of: x.bitPattern.littleEndian) { d.append(contentsOf: $0) } }
        return HistoryItem(operation: "primaries", moduleVersion: 1, params: d)
    }

    func assertClose(_ m: Mat3, _ rows: [[Float]], accuracy: Float, file: StaticString = #filePath, line: UInt = #line) {
        for (got, want) in zip([m.r0, m.r1, m.r2], rows) {
            for c in 0..<3 { XCTAssertEqual(got[c], want[c], accuracy: accuracy, file: file, line: line) }
        }
    }

    func testPurityMatchesDarktable() {
        // Working in linear Rec.709.
        assertClose(PrimariesConversion.matrix(purities: [1, 1.153, 1], base: .sRGB),
                    [[1.06804, -0.06854, 0.00051], [0.00754, 0.99196, 0.00051], [0.00754, -0.06854, 1.06101]], accuracy: 1e-4)
        assertClose(PrimariesConversion.matrix(purities: [1, 2, 1], base: .sRGB),
                    [[1.30793, -0.31022, 0.00229], [0.0341, 0.96361, 0.00229], [0.0341, -0.31022, 1.27611]], accuracy: 1e-4)
        // Working in linear Rec.2020 (darktable's default).
        assertClose(PrimariesConversion.matrix(purities: [1, 2, 1]),
                    [[1.18503, -0.18503, 0], [0.00003, 0.99997, 0], [0.00287, -0.18503, 1.18216]], accuracy: 0.004)
        assertClose(PrimariesConversion.matrix(purities: [1, 1, 1]), [[1, 0, 0], [0, 1, 0], [0, 0, 1]], accuracy: 1e-5)
    }

    func testPlannedAsColorCalibration() {
        let h = EditHistory(items: [item([0, 0, 0, 1, 0, 1.153, 0, 1])], order: .v50)
        let plan = Pipeline.plan(EditGraph(darktable: h, isRaw: false), sceneReferred: false)
        let mix = plan.steps.first { $0.instance.operation == "primaries" }?.module as? ColorCalibrationModule
        XCTAssertNotNil(mix)
        XCTAssertEqual(mix?.blue[1] ?? 0, -0.04323, accuracy: 1e-3, "Rec.2020, with no input profile saying otherwise")
        XCTAssertTrue(plan.notes.contains { $0.detail.contains("rgb primaries converted") })
        // Neutral settings: nothing to do.
        let neutral = Pipeline.plan(EditGraph(darktable: EditHistory(items: [item([0, 0, 0, 1, 0, 1, 0, 1])], order: .v50), isRaw: false), sceneReferred: false)
        XCTAssertFalse(neutral.steps.contains { $0.instance.operation == "primaries" })
        // Hue isn't carried over, and the note says so.
        let hue = PrimariesConversion.convert(item([0, 0, 0.3, 1, 0, 1, 0, 1]))
        XCTAssertTrue(hue?.detail.contains("hue shifts not carried over") ?? false)
    }
}
