import XCTest
@testable import LightmillCore

/// Where a develop starts: raws get the scene-referred defaults, while JPEG, HEIC and
/// TIFF photos are left as they are.
final class DefaultsTests: XCTestCase {
    func testRawIsDecidedByExtension() {
        for name in ["DSCF1.RAF", "IMG_1.CR3", "a.nef", "IMG_2.DNG", "x.ARW", "y.rw2"] {
            XCTAssertTrue(PhotoInfo.isRaw(filename: name), name)
        }
        for name in ["IMG_0089.HEIC", "a.jpg", "b.JPEG", "c.tif", "d.png", "noextension"] {
            XCTAssertFalse(PhotoInfo.isRaw(filename: name), name)
        }
    }

    /// An untouched JPEG or HEIC comes out exactly as it went in (before the output
    /// encoding): no exposure lift, no tone curve, no white balance.
    func testDisplayReferredDefaultsLeaveThePhotoAlone() {
        let w = 16, h = 8
        var pixels = [Float](repeating: 1, count: w * h * 4)
        for i in 0..<(w * h) {
            pixels[i * 4] = Float(i % 7) / 7
            pixels[i * 4 + 1] = Float(i % 5) / 5
            pixels[i * 4 + 2] = Float(i % 3) / 3
        }
        let input = ImageBuffer(width: w, height: h, pixels: pixels)
        let out = Pipeline.render(input, graph: .defaults(isRaw: false), context: RenderContext()).image
        XCTAssertEqual(out.width, w)
        XCTAssertEqual(out.height, h)
        for i in 0..<(w * h) {
            for c in 0..<3 { XCTAssertEqual(out.pixels[i * 4 + c], pixels[i * 4 + c], accuracy: 1e-5) }
        }
        // The raw defaults change the same image, which is the point of the split.
        let developed = Pipeline.render(input, graph: .defaults(isRaw: true), context: RenderContext()).image
        XCTAssertNotEqual(developed.pixels, out.pixels)
    }

    /// Saving a photo's own defaults isn't an edit; the other kind's defaults are.
    func testEditedMeansDifferentFromThisPhotosDefaults() throws {
        let store = try LightmillStore(path: try temporaryDirectory(self).appendingPathComponent("d.db").path, device: "d")
        let heic = PhotoInfo(key: PhotoKey(contentHash: "00000000000000a1"), filename: "IMG_0089.HEIC")
        let raw = PhotoInfo(key: PhotoKey(contentHash: "00000000000000b2"), filename: "DSCF2.RAF")
        try store.addPhoto(heic)
        try store.addPhoto(raw)

        XCTAssertEqual(try store.defaultEdit(for: heic.id), .defaults(isRaw: false))
        XCTAssertEqual(try store.defaultEdit(for: raw.id), .defaults(isRaw: true))

        try store.saveEdit(.defaults(isRaw: false), for: heic.id)
        try store.saveEdit(.defaults(isRaw: true), for: raw.id)
        XCTAssertNil(try store.editTime(for: heic.id))
        XCTAssertNil(try store.editTime(for: raw.id))

        try store.saveEdit(.defaults(isRaw: true), for: heic.id)
        XCTAssertNotNil(try store.editTime(for: heic.id), "raw defaults on a HEIC are an edit")
        try store.saveEdit(.defaults(isRaw: false), for: heic.id)
        XCTAssertNil(try store.editTime(for: heic.id), "resetting to its own defaults clears it")
    }

    /// Switching tone mapping off is respected; an edit with none at all (as some
    /// darktable edits have) still gets the default so it's viewable.
    func testToneMappingOffStaysOff() {
        var raw = EditGraph.defaults(isRaw: true)
        raw.setEnabled(false, NodeID(.toneMapping))
        XCTAssertFalse(Pipeline.plan(raw).steps.contains { $0.instance.operation == SigmoidModule.operation })

        let none = EditHistory(items: [ExposureModule().historyItem()], order: .v50)
        XCTAssertTrue(Pipeline.plan(EditGraph(darktable: none, isRaw: true)).steps.contains { $0.instance.operation == SigmoidModule.operation })
    }

    /// darktable's input profile with "blue mapping" keeps the camera's as-shot balance:
    /// Lightmill balances to the as-shot light before anything else.
    func testBlueMappingBalancesAsShotFirst() {
        func colorin(blueMapping: Int32) -> HistoryItem {
            var p = Data(count: 1044)
            p.withUnsafeMutableBytes { b in
                b.storeBytes(of: Int32(11), toByteOffset: 0, as: Int32.self)          // standard matrix
                b.storeBytes(of: blueMapping, toByteOffset: 524, as: Int32.self)
                b.storeBytes(of: Int32(3), toByteOffset: 528, as: Int32.self)         // linear Rec.709
            }
            return HistoryItem(operation: "colorin", moduleVersion: 7, params: p)
        }
        func first(_ blue: Int32) -> (any EditModule)? {
            let h = EditHistory(items: [colorin(blueMapping: blue), ExposureModule().historyItem()], order: .v50)
            return Pipeline.plan(EditGraph(darktable: h, isRaw: true)).steps.first?.module
        }
        let balance = first(1) as? ColorCalibrationModule
        XCTAssertEqual(balance?.illuminant, ColorCalibrationModule.Illuminant.asShot.rawValue)
        XCTAssertFalse(first(0) is ColorCalibrationModule, "without it, nothing is added")
    }

    /// Resetting one module puts it where Reset All would: on a JPEG that's off, on a raw
    /// it's the starting develop (exposure back to +0.7 EV, still on).
    func testModuleResetMatchesResetAll() throws {
        let exposure = NodeID(.exposure), toneMapping = NodeID(.toneMapping)
        var bright = ExposureModule()
        bright.exposure = 1.5

        // A HEIC: exposure isn't in its defaults, so reset switches it off.
        var heic = EditDocument(isRaw: false)
        let heicStart = heic.graph
        heic.change(exposure) { $0.update(bright) }
        heic.reset([exposure])
        XCTAssertEqual(heic.graph.nodes[exposure]?.enabled, false)
        XCTAssertEqual(heic.graph.settings(ExposureModule.self).exposure, ExposureModule().exposure)
        XCTAssertEqual(Pipeline.plan(heic.graph).steps.map(\.instance), Pipeline.plan(heicStart).steps.map(\.instance))

        // Tone mapping switched on and changed, then reset: off again, as it started.
        var sigmoid = SigmoidModule()
        sigmoid.contrast = 2.5
        heic.change(toneMapping) { $0.update(sigmoid) }
        heic.reset([toneMapping])
        XCTAssertEqual(heic.graph.nodes[toneMapping]?.settings, heicStart.nodes[toneMapping]?.settings)
        XCTAssertEqual(heic.graph.nodes[toneMapping]?.enabled, false)

        // A raw: reset brings back the starting +0.7 EV, still on.
        var raw = EditDocument(isRaw: true)
        let rawStart = raw.graph
        raw.change { $0.update(bright) }
        raw.change { $0.setEnabled(false, exposure) }
        raw.reset([exposure])
        XCTAssertEqual(raw.graph, rawStart)

        // Already at the start: nothing is recorded.
        let steps = raw.steps
        raw.reset([exposure])
        raw.reset([NodeID(.toneEqualizer)])
        XCTAssertEqual(raw.steps, steps)
    }
}
