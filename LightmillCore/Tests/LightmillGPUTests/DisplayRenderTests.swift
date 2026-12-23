import XCTest
import LightmillCore
@testable import LightmillGPU

/// The editor's live preview path: 8-bit encoding on the GPU, and the source kept on the
/// GPU between renders.
final class DisplayRenderTests: XCTestCase {
    var renderer: GPURenderer!

    override func setUpWithError() throws {
        guard let backend = GPUBackends.makeDefault() else { throw XCTSkip("no GPU backend on this machine") }
        renderer = GPURenderer(backend: backend)
    }

    func image(width: Int = 64, height: Int = 40) -> ImageBuffer {
        var img = ImageBuffer(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let fx = Float(x) / Float(width - 1), fy = Float(y) / Float(height - 1)
                let base = 0.1845 * exp2f(fx * 12 - 8)
                let h = fy * 6.283
                var v = SIMD3<Float>(1 + 0.8 * cosf(h), 1 + 0.8 * cosf(h - 2.09), 1 + 0.8 * cosf(h + 2.09)) * base
                if x == 2 { v = SIMD3(-0.02, 0.05, 0.01) }   // out of gamut
                img.setRGB(x, y, v)
            }
        }
        return img
    }

    func edit(exposure: Float, orientation: Int32 = 0) -> EditHistory {
        var h = EditHistory.sceneReferredDefaults()
        var e = ExposureModule()
        e.exposure = exposure
        h.update(e)
        var f = FlipModule()
        f.orientation = orientation
        h.update(f)
        return h
    }

    /// Straightened by the dial (cropped to the photo) on a photo of `image()`'s size.
    func straightened(_ degrees: Float) -> EditHistory {
        var h = edit(exposure: 0.4)
        var m = RotatePerspectiveModule()
        m.rotation = degrees
        h.update(m.autoCropped(width: 64, height: 40))
        return h
    }

    /// A render that fails half-way leaves nothing behind for the next one with its key.
    func testAFailedRenderIsForgotten() throws {
        struct Failure: Error {}
        let src = image(), h = straightened(3)
        XCTAssertThrowsError(try renderer.renderDisplay(src, graph: Pipeline.graph(h, isRaw: true), space: .sRGB, sourceKey: "p") { _, _, _ in throw Failure() })
        assertMatchesCPU(try renderer.renderDisplay(src, history: h, space: .sRGB, sourceKey: "p"), src, h, space: .sRGB)
        XCTAssertFalse(renderer.lastStats.reusedSource)
    }

    /// Within one code value of the CPU's encoding of the CPU render, for every pixel.
    func assertMatchesCPU(_ display: GPURenderer.DisplayImage, _ source: ImageBuffer, _ history: EditHistory,
                          space: OutputEncoder.Space, file: StaticString = #filePath, line: UInt = #line) {
        let cpu = Pipeline.render(source, history: history)
        XCTAssertEqual(display.width, cpu.image.width, file: file, line: line)
        XCTAssertEqual(display.height, cpu.image.height, file: file, line: line)
        let expected = OutputEncoder.rgba8(cpu.image, space: space)
        XCTAssertEqual(display.rgba.count, expected.count, file: file, line: line)
        var worst = 0
        for i in 0..<min(display.rgba.count, expected.count) { worst = max(worst, abs(Int(display.rgba[i]) - Int(expected[i]))) }
        XCTAssertLessThanOrEqual(worst, 1, "largest difference \(worst) code values", file: file, line: line)
    }

    func testEncodingMatchesTheCPU() throws {
        let src = image()
        for space in OutputEncoder.Space.allCases {
            let h = edit(exposure: 0.5)
            assertMatchesCPU(try renderer.renderDisplay(src, history: h, space: space), src, h, space: space)
        }
    }

    func testSourceStaysOnTheGPUWhileEditing() throws {
        let src = image()
        _ = try renderer.renderDisplay(src, history: edit(exposure: 0.2), space: .displayP3, sourceKey: "photo@64")
        XCTAssertFalse(renderer.lastStats.reusedSource)

        // A slider moving: same photo, new settings. Nothing is uploaded.
        for ev in [0.4, 0.9, -0.3] as [Float] {
            let h = edit(exposure: ev)
            let out = try renderer.renderDisplay(src, history: h, space: .displayP3, sourceKey: "photo@64")
            XCTAssertTrue(renderer.lastStats.reusedSource)
            XCTAssertEqual(renderer.lastStats.transfers, 0)
            assertMatchesCPU(out, src, h, space: .displayP3)
        }

        // Neither does turning, straightening or cropping it, a dial's step at a time.
        for (i, h) in [edit(exposure: 0.4, orientation: 6), straightened(1), straightened(1.5), straightened(9)].enumerated() {
            let out = try renderer.renderDisplay(src, history: h, space: .displayP3, sourceKey: "photo@64")
            XCTAssertTrue(renderer.lastStats.reusedSource)
            XCTAssertEqual(renderer.lastStats.transfers, 0)
            XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
            if i == 0 { XCTAssertEqual(out.width, 40) }
            assertMatchesCPU(out, src, h, space: .displayP3)
        }

        // The photo is kept denoised, so other denoise settings start from it again.
        var denoised = edit(exposure: 0.4)
        var d = DenoiseModule()
        d.color = 0.9
        denoised.update(d)
        let out = try renderer.renderDisplay(src, history: denoised, space: .displayP3, sourceKey: "photo@64")
        XCTAssertFalse(renderer.lastStats.reusedSource)
        assertMatchesCPU(out, src, denoised, space: .displayP3)
        denoised.setEnabled(false, for: ModuleInstanceID(operation: DenoiseModule.operation))
        assertMatchesCPU(try renderer.renderDisplay(src, history: denoised, space: .displayP3, sourceKey: "photo@64"),
                         src, denoised, space: .displayP3)

        // A different photo (or size) under another key is never mixed up with this one.
        let other = image(width: 64, height: 40).resampled(maxEdge: 32)
        _ = try renderer.renderDisplay(other, history: edit(exposure: 0.4), space: .displayP3, sourceKey: "other@32")
        XCTAssertFalse(renderer.lastStats.reusedSource)
    }

    /// The editor alternates a quick small preview and a sharp big one; both stay ready.
    func testTwoSizesBothStayCached() throws {
        let big = image(), small = image().resampled(maxEdge: 32)
        _ = try renderer.renderDisplay(big, history: edit(exposure: 0), space: .sRGB, sourceKey: "p@big")
        _ = try renderer.renderDisplay(small, history: edit(exposure: 0), space: .sRGB, sourceKey: "p@small")
        _ = try renderer.renderDisplay(big, history: edit(exposure: 1), space: .sRGB, sourceKey: "p@big")
        XCTAssertTrue(renderer.lastStats.reusedSource)
        _ = try renderer.renderDisplay(small, history: edit(exposure: 1), space: .sRGB, sourceKey: "p@small")
        XCTAssertTrue(renderer.lastStats.reusedSource)
    }

    /// A JPEG's edit has no GPU modules at all; it still renders and encodes correctly.
    func testAllCPUEditStillEncodes() throws {
        let src = image()
        let h = EditHistory.displayReferredDefaults()
        assertMatchesCPU(try renderer.renderDisplay(src, history: h, space: .sRGB, sourceKey: "jpeg"), src, h, space: .sRGB)
        assertMatchesCPU(try renderer.renderDisplay(src, history: h, space: .sRGB), src, h, space: .sRGB)
    }
}

extension DisplayRenderTests {
    /// The no-readback path: the encoded pixels handed over on the GPU are the same as the
    /// ones `renderDisplay` reads back.
    func testDeliveredPixelsMatchTheReadback() throws {
        let src = image()
        let h = edit(exposure: 0.6)
        let expected = try renderer.renderDisplay(src, history: h, space: .displayP3)
        var delivered: (GPUBuffer, Int, Int)?
        let out = try renderer.renderDisplay(src, graph: Pipeline.graph(h, isRaw: true), space: .displayP3, sourceKey: "p") { buffer, w, h in
            delivered = (buffer, w, h)
        }
        let (buffer, w, hgt) = try XCTUnwrap(delivered)
        XCTAssertEqual(w, expected.width)
        XCTAssertEqual(hgt, expected.height)
        XCTAssertEqual(out.width, expected.width)
        XCTAssertEqual(renderer.backend.readBytes(buffer, count: w * hgt * 4), expected.rgba)
    }
}

extension DisplayRenderTests {
    /// A zoomed-in region renders the same on the GPU as on the CPU: the GPU's tone
    /// equalizer sizes its filter from the whole photo too.
    func testRegionRendersTheSameOnTheGPU() throws {
        let src = image(width: 120, height: 90)
        var h = edit(exposure: 0.3)
        var te = ToneEqualizerModule()
        te.gains = [1, 0.5, 0, -0.5, -1, -0.5, 0, 0.5, 1]
        te.blending = 15
        h.update(te)
        let prepared = try XCTUnwrap(RegionRender.prepare(source: src, history: h, context: RenderContext(),
                                                          region: NormalizedRect(x: 0.3, y: 0.3, width: 0.3, height: 0.3),
                                                          scale: 1))
        XCTAssertNotNil(prepared.context.wholeImageLongEdge)
        let display = try renderer.renderDisplay(prepared.image, graph: prepared.graph, context: prepared.context,
                                                 space: .sRGB)
        assertMatchesCPUContext(display, prepared.image, prepared.graph, prepared.context)
    }

    func assertMatchesCPUContext(_ display: GPURenderer.DisplayImage, _ source: ImageBuffer, _ graph: EditGraph,
                                 _ context: RenderContext, file: StaticString = #filePath, line: UInt = #line) {
        let expected = OutputEncoder.rgba8(Pipeline.render(source, graph: graph, context: context).image, space: .sRGB)
        var worst = 0
        for i in 0..<min(display.rgba.count, expected.count) { worst = max(worst, abs(Int(display.rgba[i]) - Int(expected[i]))) }
        XCTAssertEqual(display.rgba.count, expected.count, file: file, line: line)
        XCTAssertLessThanOrEqual(worst, 1, file: file, line: line)
    }
}
