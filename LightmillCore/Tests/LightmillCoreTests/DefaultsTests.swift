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
        let out = Pipeline.render(input, history: .displayReferredDefaults(), context: RenderContext()).image
        XCTAssertEqual(out.width, w)
        XCTAssertEqual(out.height, h)
        for i in 0..<(w * h) {
            for c in 0..<3 { XCTAssertEqual(out.pixels[i * 4 + c], pixels[i * 4 + c], accuracy: 1e-5) }
        }
        // The raw defaults change the same image, which is the point of the split.
        let developed = Pipeline.render(input, history: .sceneReferredDefaults(), context: RenderContext()).image
        XCTAssertNotEqual(developed.pixels, out.pixels)
    }

    /// Saving a photo's own defaults isn't an edit; the other kind's defaults are.
    func testEditedMeansDifferentFromThisPhotosDefaults() throws {
        let store = try LightmillStore(path: try temporaryDirectory(self).appendingPathComponent("d.db").path, device: "d")
        let heic = PhotoInfo(key: PhotoKey(contentHash: "00000000000000a1"), filename: "IMG_0089.HEIC")
        let raw = PhotoInfo(key: PhotoKey(contentHash: "00000000000000b2"), filename: "DSCF2.RAF")
        try store.addPhoto(heic)
        try store.addPhoto(raw)

        XCTAssertEqual(try store.defaultEdit(for: heic.id), .displayReferredDefaults())
        XCTAssertEqual(try store.defaultEdit(for: raw.id), .sceneReferredDefaults())

        try store.saveEdit(.displayReferredDefaults(), for: heic.id)
        try store.saveEdit(.sceneReferredDefaults(), for: raw.id)
        XCTAssertNil(try store.editTime(for: heic.id))
        XCTAssertNil(try store.editTime(for: raw.id))

        try store.saveEdit(.sceneReferredDefaults(), for: heic.id)
        XCTAssertNotNil(try store.editTime(for: heic.id), "raw defaults on a HEIC are an edit")
        try store.saveEdit(.displayReferredDefaults(), for: heic.id)
        XCTAssertNil(try store.editTime(for: heic.id), "resetting to its own defaults clears it")
    }

    /// Switching tone mapping off is respected; an edit with none at all (as some
    /// darktable edits have) still gets the default so it's viewable.
    func testToneMappingOffStaysOff() {
        var raw = EditHistory.sceneReferredDefaults()
        raw.setEnabled(false, for: ModuleInstanceID(operation: SigmoidModule.operation))
        XCTAssertFalse(Pipeline.plan(raw).steps.contains { $0.instance.operation == SigmoidModule.operation })

        let none = EditHistory(items: [ExposureModule().historyItem()], order: .v50)
        XCTAssertTrue(Pipeline.plan(none).steps.contains { $0.instance.operation == SigmoidModule.operation })
    }

    /// New raws get sigmoid at its plain defaults, as darktable's scene-referred workflow
    /// does. darktable's "smooth" preset attenuates every primary without recovering
    /// purity, which washes out colors across the photo (#17).
    func testDefaultToneMappingIsPlainSigmoid() {
        let raw = EditHistory.sceneReferredDefaults()
        XCTAssertEqual(raw.settings(SigmoidModule.self), SigmoidModule())
        XCTAssertNotEqual(raw.settings(SigmoidModule.self), SigmoidModule.smooth)
        XCTAssertNil(raw.settings(SigmoidModule.self)?.primaries)

        // A raw edit with no tone mapping gets the same default.
        let plan = Pipeline.plan(EditHistory(items: [ExposureModule().historyItem()], order: .v50))
        XCTAssertEqual(plan.steps.compactMap { $0.module as? SigmoidModule }, [SigmoidModule()])

        // JPEGs and HEICs start with it switched off, at the same settings.
        let display = EditHistory.displayReferredDefaults()
        XCTAssertEqual(display.settings(SigmoidModule.self), SigmoidModule())
        XCTAssertFalse(display.current(ModuleInstanceID(operation: SigmoidModule.operation))?.enabled ?? true)
    }

    /// The default develop keeps a saturated color's chroma, where smooth leaves it paler.
    func testDefaultDevelopKeepsMoreColorThanSmooth() {
        let colors: [SIMD3<Float>] = [SIMD3(0.5, 0.2, 0.1), SIMD3(0.8, 0.3, 0.1), SIMD3(0.1, 0.2, 0.8)]
        for color in colors {
            let w = 16, h = 16
            let pixels = (0..<(w * h)).flatMap { _ -> [Float] in [color.x, color.y, color.z, 1] }
            let input = ImageBuffer(width: w, height: h, pixels: pixels)
            let plain = Pipeline.render(input, history: .sceneReferredDefaults(), context: RenderContext()).image
            var smoothHistory = EditHistory.sceneReferredDefaults()
            smoothHistory.update(SigmoidModule.smooth)
            let smooth = Pipeline.render(input, history: smoothHistory, context: RenderContext()).image
            func chroma(_ image: ImageBuffer) -> Float {
                let p = image.rgb(w / 2, h / 2)
                return p.max() - p.min()
            }
            XCTAssertGreaterThan(chroma(plain), chroma(smooth) * 1.15, "\(color)")
        }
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
            return Pipeline.plan(h).steps.first?.module
        }
        let balance = first(1) as? ColorCalibrationModule
        XCTAssertEqual(balance?.illuminant, ColorCalibrationModule.Illuminant.asShot.rawValue)
        XCTAssertFalse(first(0) is ColorCalibrationModule, "without it, nothing is added")
    }

    /// Resetting one module puts it where Reset All would: on a JPEG that's off, on a raw
    /// it's the starting develop (exposure back to +0.7 EV, still on).
    func testModuleResetMatchesResetAll() throws {
        let exposureID = ModuleInstanceID(operation: ExposureModule.operation)
        let sigmoidID = ModuleInstanceID(operation: SigmoidModule.operation)
        var bright = ExposureModule()
        bright.exposure = 1.5

        // A HEIC: exposure isn't in its defaults, so reset switches it off.
        let heicStart = EditHistory.displayReferredDefaults()
        var heic = heicStart
        heic.update(bright)
        heic.reset(exposureID, to: heicStart)
        XCTAssertEqual(heic.current(exposureID)?.enabled, false)
        XCTAssertEqual(heic.settings(ExposureModule.self)?.exposure, ExposureModule().exposure)
        XCTAssertEqual(Pipeline.plan(heic).steps.map(\.instance), Pipeline.plan(heicStart).steps.map(\.instance))

        // Tone mapping switched on and changed, then reset: off again, as it started.
        var sigmoid = SigmoidModule()
        sigmoid.contrast = 2.5
        heic.update(sigmoid)
        heic.reset(sigmoidID, to: heicStart)
        XCTAssertEqual(heic.current(sigmoidID), heicStart.current(sigmoidID))

        // A raw: reset brings back the starting +0.7 EV, still on.
        let rawStart = EditHistory.sceneReferredDefaults()
        var raw = rawStart
        raw.update(bright)
        raw.setEnabled(false, for: exposureID)
        raw.reset(exposureID, to: rawStart)
        XCTAssertEqual(raw.current(exposureID), rawStart.current(exposureID))

        // Already at the start: nothing is recorded.
        let count = raw.items.count
        raw.reset(exposureID, to: rawStart)
        raw.reset(ModuleInstanceID(operation: ToneEqualizerModule.operation), to: rawStart)
        XCTAssertEqual(raw.items.count, count)
    }
}

/// HDR: a brighter display lifts highlights, not the picture.
final class DisplayPeakTests: XCTestCase {
    func testMidGreyStaysAndHighlightsExtend() {
        let sigmoid = SigmoidModule()
        var hdr = RenderContext()
        hdr.displayPeak = 4
        let sdr = sigmoid.curve(RenderContext()), bright = sigmoid.curve(hdr)
        XCTAssertEqual(sdr(0.1845), 0.1845, accuracy: 2e-3)
        XCTAssertEqual(bright(0.1845), 0.1845, accuracy: 2e-3)
        XCTAssertLessThanOrEqual(sdr(64), 1)
        XCTAssertGreaterThan(bright(64), 2.5)
        XCTAssertLessThanOrEqual(bright(64), 4)
        // Exports use a peak of 1: unchanged from before.
        XCTAssertEqual(sdr(3), sigmoid.curve(3), accuracy: 1e-6)
    }
}
