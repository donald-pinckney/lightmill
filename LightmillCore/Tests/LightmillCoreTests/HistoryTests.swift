import XCTest
@testable import LightmillCore

final class HistoryTests: XCTestCase {
    func exposure(_ ev: Float) -> ExposureModule { var m = ExposureModule(); m.exposure = ev; return m }

    func testDraggingASliderMakesOneHistoryItem() {
        var h = EditHistory()
        for ev in stride(from: Float(0), through: 1, by: 0.1) { h.update(exposure(ev)) }
        XCTAssertEqual(h.items.count, 1)
        XCTAssertEqual(h.settings(ExposureModule.self)?.exposure ?? 0, 1, accuracy: 1e-6)
    }

    func testChangingAnotherModuleAppends() {
        var h = EditHistory()
        h.update(exposure(1))
        h.update(SigmoidModule())
        h.update(exposure(2))
        XCTAssertEqual(h.items.map(\.operation), ["exposure", "sigmoid", "exposure"])
        XCTAssertEqual(h.resolved.count, 2)
        XCTAssertEqual(h.settings(ExposureModule.self)?.exposure, 2)
    }

    func testUndoThenEditDiscardsRedoStack() {
        var h = EditHistory()
        h.update(exposure(1))
        h.update(SigmoidModule())
        h.end = 1  // undo the sigmoid
        XCTAssertNil(h.current(ModuleInstanceID(operation: "sigmoid")))
        h.update(ToneEqualizerModule())
        XCTAssertEqual(h.items.map(\.operation), ["exposure", "toneequal"])
        XCTAssertEqual(h.end, 2)
    }

    func testPipeFollowsDarktableOrderNotHistoryOrder() {
        var h = EditHistory()
        h.update(SigmoidModule())
        h.update(ColorBalanceRGBModule())
        h.update(exposure(1))
        h.update(CropModule())
        h.update(FlipModule())
        XCTAssertEqual(h.pipe.map(\.operation), ["flip", "exposure", "crop", "colorbalancergb", "sigmoid"])
    }

    func testExtraInstancesSitAfterTheBaseInstance() {
        var h = EditHistory()
        h.update(exposure(1), multiPriority: 1)
        h.update(exposure(-1))
        h.update(ToneEqualizerModule())
        XCTAssertEqual(h.pipe.map(\.instance.description), ["exposure", "exposure #1", "toneequal"])
    }

    func testCustomOrderListWins() {
        var h = EditHistory(order: ModuleOrder(version: 0, iopList: "sigmoid,0,exposure,0"))
        h.update(exposure(1))
        h.update(SigmoidModule())
        XCTAssertEqual(h.pipe.map(\.operation), ["sigmoid", "exposure"])
    }

    func testUpdateKeepsBlendParamsAndName() {
        var h = EditHistory()
        var item = exposure(1).historyItem()
        item.blendParams = Data([1, 2, 3, 4])
        item.multiName = "shadows lift"
        h.record(item)
        h.update(exposure(2))
        XCTAssertEqual(h.items.last?.blendParams, Data([1, 2, 3, 4]))
        XCTAssertEqual(h.items.last?.multiName, "shadows lift")
    }

    func testSetEnabled() {
        var h = EditHistory()
        h.update(exposure(1))
        h.update(SigmoidModule())
        h.setEnabled(false, for: ModuleInstanceID(operation: "exposure"))
        XCTAssertEqual(h.items.count, 3)
        XCTAssertFalse(h.current(ModuleInstanceID(operation: "exposure"))!.enabled)
        XCTAssertEqual(h.settings(ExposureModule.self)?.exposure, 1)
    }
}

final class PipeOrderTests: XCTestCase {
    func testUnlistedInstanceGoesAfterItsListedSibling() {
        let order = ModuleOrder(version: 0, iopList: "exposure,0,toneequal,0,sigmoid,0")
        let ids = [ModuleInstanceID(operation: "exposure", multiPriority: 1), ModuleInstanceID(operation: "exposure"),
                   ModuleInstanceID(operation: "sigmoid"), ModuleInstanceID(operation: "toneequal")]
        let pos = PipeOrder.positions(for: order, instances: ids)
        XCTAssertEqual(ids.sorted { pos[$0]! < pos[$1]! }.map(\.description), ["exposure", "exposure #1", "toneequal", "sigmoid"])
    }

    func testUnlistedModuleKeepsItsV50Neighbourhood() {
        let order = ModuleOrder(version: 0, iopList: "exposure,0,sigmoid,0")
        let ids = [ModuleInstanceID(operation: "colorbalancergb"), ModuleInstanceID(operation: "exposure"),
                   ModuleInstanceID(operation: "sigmoid")]
        let pos = PipeOrder.positions(for: order, instances: ids)
        XCTAssertEqual(ids.sorted { pos[$0]! < pos[$1]! }.map(\.operation), ["exposure", "colorbalancergb", "sigmoid"])
    }
}
