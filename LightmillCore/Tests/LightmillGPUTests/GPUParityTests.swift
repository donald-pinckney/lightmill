import XCTest
import LightmillCore
import LightmillTestSupport
@testable import LightmillGPU

/// Every GPU kernel against the CPU reference. Runs on whatever backend the platform has:
/// Metal on Apple devices, Vulkan on Linux (lavapipe when there's no GPU).
final class GPUParityTests: XCTestCase {
    static let backend: GPUBackend? = GPUBackends.makeDefault()
    var renderer: GPURenderer!

    override func setUpWithError() throws {
        guard let backend = Self.backend else { throw XCTSkip("no GPU backend on this machine") }
        renderer = GPURenderer(backend: backend)
    }

    /// Varied content: −9…+5 EV around grey, many hues, plus negative and zero pixels.
    func image(width: Int = 61, height: Int = 37) -> ImageBuffer {
        var img = ImageBuffer(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let fx = Float(x) / Float(width - 1), fy = Float(y) / Float(height - 1)
                let base = 0.1845 * exp2f(fx * 14 - 9)
                let h = fy * 6.283
                var v = SIMD3<Float>(1 + 0.7 * cosf(h), 1 + 0.7 * cosf(h - 2.09), 1 + 0.7 * cosf(h + 2.09)) * base
                if x == 3 { v = SIMD3(-0.01, 0.02, 0) }  // slightly out of gamut, as raw data can be
                if x == 4 { v = .zero }
                img.setRGB(x, y, v)
            }
        }
        return img
    }

    /// Compares relative to magnitude: kernels use the GPU's pow/exp/log, which differ from
    /// the CPU's in the last bits.
    func assertMatches(_ gpu: ImageBuffer, _ cpu: ImageBuffer, tolerance: Float = 2e-4,
                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(gpu.width, cpu.width, file: file, line: line)
        XCTAssertEqual(gpu.height, cpu.height, file: file, line: line)
        var worst: Float = 0, worstAt = 0
        for i in 0..<min(gpu.pixels.count, cpu.pixels.count) where i % 4 != 3 {
            let a = gpu.pixels[i], b = cpu.pixels[i]
            let err = abs(a - b) / max(1, abs(b))
            if err > worst || err.isNaN { worst = err; worstAt = i }
        }
        XCTAssert(worst <= tolerance, "max relative error \(worst) at pixel \(worstAt / 4) channel \(worstAt % 4): "
                  + "GPU \(gpu.pixels[worstAt]) vs CPU \(cpu.pixels[worstAt])", file: file, line: line)
    }

    func compare<M: EditModule & GPUModule>(_ module: M, context: RenderContext = RenderContext(), input: ImageBuffer? = nil,
                                            tolerance: Float = 2e-4, file: StaticString = #filePath, line: UInt = #line) throws {
        let src = input ?? image()
        var cpu = src
        module.process(&cpu, context: context)
        let frame = try renderer.frame(width: src.width, height: src.height), buffer = try frame.takeBuffer(width: src.width, height: src.height)
        defer { frame.giveBack(buffer) }
        renderer.backend.write(src.pixels, to: buffer)
        frame.work(on: buffer, width: src.width, height: src.height)
        try module.encode(on: frame, context: context)
        try renderer.backend.flush()
        let gpu = ImageBuffer(width: src.width, height: src.height, pixels: renderer.backend.read(buffer, count: src.pixels.count))
        assertMatches(gpu, cpu, tolerance: tolerance, file: file, line: line)
    }

    // MARK: Modules

    func testExposure() throws {
        var m = ExposureModule()
        m.exposure = 1.3; m.black = 0.002; m.compensateExposureBias = true
        try compare(m, context: RenderContext(exposureBias: -0.7))
        var held = RenderContext(exposureBias: -0.7)
        held.highlightPreservation = 0.66
        try compare(m, context: held)
    }

    func testLocalContrast() throws {
        var m = LocalContrastModule()
        m.detail = 0.6
        try compare(m, tolerance: 2e-5)
        // A photo-sized buffer of an odd size, so every level has a ragged edge.
        try compare(m, input: image(width: 333, height: 211), tolerance: 2e-5)
        // The least there is: a pyramid of two levels.
        try compare(m, input: image(width: 13, height: 9), tolerance: 2e-5)
        // A region of a bigger photo: the pyramid is as deep as the whole photo's.
        try compare(m, context: RenderContext().with { $0.wholeImageLongEdge = 4000 }, input: image(width: 300, height: 200), tolerance: 2e-5)
    }

    func testHighlightsAndShadows() throws {
        for (highlights, shadows, whites, blacks) in [(-1, 1, 0, 0), (1, -1, 0.5, -0.5), (-1, 1, -1, 1), (0, 0, 1, -1)] as [(Float, Float, Float, Float)] {
            var m = HighlightsShadowsModule()
            (m.highlights, m.shadows, m.whites, m.blacks) = (highlights, shadows, whites, blacks)
            try compare(m, tolerance: 2e-5)
            try compare(m, input: image(width: 333, height: 211), tolerance: 2e-5)
            try compare(m, input: image(width: 13, height: 9), tolerance: 2e-5)
            try compare(m, context: RenderContext().with { $0.wholeImageLongEdge = 4000 }, input: image(width: 300, height: 200), tolerance: 2e-5)
        }
    }

    func testSharpen() throws {
        var m = SharpenModule()
        m.radius = 2.5; m.amount = 0.8; m.threshold = 0.3
        try compare(m)
        try compare(m, context: RenderContext(scale: 0.4), input: image(width: 333, height: 211))
    }

    func testDenoise() throws {
        // The parity image with noise on it, and the noise measured on the CPU (as the
        // renderer does before the GPU runs).
        var noisy = image(width: 333, height: 211)
        var state: UInt64 = 99
        for i in noisy.pixels.indices where i % 4 != 3 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            noisy.pixels[i] += (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.01 * (abs(noisy.pixels[i]) + 0.01).squareRoot()
        }
        let context = RenderContext().with { $0.noise = DenoiseModule.estimate(noisy) }
        var m = DenoiseModule()
        try compare(m, context: context, input: noisy, tolerance: 1e-3)
        m.luminance = 1; m.color = 0.2
        try compare(m, context: context.with { $0.scale = 0.3 }, input: noisy, tolerance: 1e-3)
    }

    /// Where brightness is about 0, noise on both sides of it, as the raw decoder gives.
    func testDenoiseAroundBlack() throws {
        var noisy = ImageBuffer(width: 200, height: 150)
        var state: UInt64 = 12
        for i in noisy.pixels.indices where i % 4 != 3 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            noisy.pixels[i] = 0.02 * Float(i % 800) / 800 + (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.04
        }
        let context = RenderContext().with { $0.noise = DenoiseModule.estimate(noisy) }
        var m = DenoiseModule()
        try compare(m, context: context, input: noisy, tolerance: 1e-3)
        m.color = 1
        try compare(m, context: context, input: noisy, tolerance: 1e-3)
    }

    /// Through the renderer: it measures the noise itself, as the CPU pipeline does.
    func testDenoiseThroughRenderer() throws {
        var noisy = image(width: 200, height: 150)
        var state: UInt64 = 5
        for i in noisy.pixels.indices where i % 4 != 3 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            noisy.pixels[i] += (Float(state >> 40) / Float(1 << 24) - 0.5) * 0.02
        }
        var h = EditHistory(items: [DenoiseModule().historyItem()], order: .v50)
        h.record(SigmoidModule().historyItem(enabled: false))
        let cpu = Pipeline.render(noisy, graph: EditGraph(darktable: h, isRaw: true)).image
        let gpu = try renderer.render(noisy, graph: EditGraph(darktable: h, isRaw: true)).image
        assertMatches(gpu, cpu, tolerance: 1e-3)
    }

    func testColorMixer() throws {
        var m = ColorEqualizerModule()
        m.saturation = [0.2, 1.3, 1, 1.8, 1, 0.6, 1, 1.1]
        m.hue = [10, 0, -20, 0, 35, 0, 0, -5]
        m.brightness = [1.4, 1, 0.7, 1, 1, 1.6, 1, 1]
        m.hueShift = 7
        try compare(m, tolerance: 1e-3)
    }

    func testColorCalibration() throws {
        var m = ColorCalibrationModule()
        m.illuminant = ColorCalibrationModule.Illuminant.blackBody.rawValue
        m.temperature = 3100
        m.red = [1.1, -0.05, -0.05, 0]
        try compare(m)
    }

    func testColorCalibrationAsShotAndMonochrome() throws {
        var m = ColorCalibrationModule()
        m.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
        m.grey = [0.3, 0.6, 0.1, 0]
        try compare(m, context: RenderContext(asShotIlluminant: Chromaticity.daylight(kelvin: 5200)))
    }

    func testSigmoidPerChannel() throws {
        var m = SigmoidModule()
        m.contrast = 1.8; m.skew = 0.2; m.huePreservation = 70
        try compare(m)
    }

    func testSigmoidWithPrimaries() throws {
        // The primaries section runs as matrix, curve, matrix on the GPU.
        var m = SigmoidModule.smooth
        try compare(m)
        m.purity = 0.6; m.huePreservation = 40; m.basePrimaries = SigmoidModule.BasePrimaries.displayP3.rawValue
        try compare(m)
    }

    func testSigmoidRGBRatio() throws {
        var m = SigmoidModule()
        m.colorProcessing = SigmoidModule.ColorProcessing.rgbRatio.rawValue
        m.displayBlackTarget = 0.5
        try compare(m)
    }

    func testToneEqualizer() throws {
        var m = ToneEqualizerModule()
        m.gains = [0.6, 0.8, 1.0, 0.9, 0.5, 0, -0.6, -1.4, -1.8]
        try compare(m, input: TestScene.make(width: 120, height: 80))
    }

    /// With lines in its curve, where darker tones would come out brighter.
    func testToneEqualizerThatWouldInvert() throws {
        for (gains, contrast) in [([0, 0, 0, 0, 2, -2, 0, 0, 0], 0), ([0, 0, 2, 2, 2, 0, -2, -2, -2], 0.5), ([2, -2, 2, -2, 2, -2, 2, -2, 2], 0)] as [([Float], Float)] {
            var m = ToneEqualizerModule()
            m.gains = gains
            m.contrastBoost = contrast
            XCTAssertFalse(m.lines().isEmpty)
            // The curve is steep, and so is what a mask that's off in its last digits comes to.
            try compare(m, input: TestScene.make(width: 120, height: 80), tolerance: 5e-4)
            m.canInvert = true
            try compare(m, input: TestScene.make(width: 120, height: 80), tolerance: 5e-4)
        }
    }

    func testToneEqualizerVariants() throws {
        var m = ToneEqualizerModule()
        m.gains = [0, 0, 0.5, 0.5, 0.2, 0, 0, -0.3, -0.5]
        m.iterations = 3
        m.method = 2
        m.contrastBoost = 0.5
        m.exposureBoost = -0.4
        m.blending = 12
        try compare(m, input: TestScene.make(width: 97, height: 53), tolerance: 5e-4)
        m.details = 0  // no guided filter
        try compare(m, input: TestScene.make(width: 97, height: 53))
    }

    func testColorBalanceEveryControl() throws {
        var m = ColorBalanceRGBModule()
        m.shadows = .init(luminance: 0.1, chroma: 0.2, hue: 220)
        m.midtones = .init(luminance: -0.1, chroma: 0.15, hue: 30)
        m.highlights = .init(luminance: 0.05, chroma: 0.1, hue: 60)
        m.global = .init(luminance: 0.02, chroma: 0.05, hue: 300)
        m.chroma = .init(global: 0.2, shadows: -0.1, midtones: 0.3, highlights: 0.1)
        m.saturation = .init(global: 0.1, shadows: 0.2, midtones: -0.2, highlights: 0.3)
        m.brilliance = .init(global: 0.05, shadows: 0.2, midtones: -0.1, highlights: -0.2)
        m.hueAngle = 25; m.vibrance = 0.4; m.contrast = 0.3; m.whiteFulcrum = 1.5
        m.shadowsWeight = 1.4; m.highlightsWeight = 0.7
        try compare(m, tolerance: 5e-4)
    }

    func testColorBalanceSingleControls() throws {
        var a = ColorBalanceRGBModule(); a.vibrance = 0.5
        try compare(a)
        var b = ColorBalanceRGBModule(); b.contrast = -0.4
        try compare(b)
        var c = ColorBalanceRGBModule(); c.hueAngle = -90
        try compare(c)
    }

    /// Noise around black, below it too.
    func testColorToolsAroundBlack() throws {
        var random = SeededRandom(202)
        var noise = ImageBuffer(width: 64, height: 48)
        for i in 0..<noise.pixelCount {
            let size = powf(10, .random(in: -6 ... -1, using: &random))
            for c in 0..<3 { noise.pixels[4 * i + c] = size * .random(in: -1...1, using: &random) }
        }
        var m = ColorBalanceRGBModule()
        m.hueAngle = 54; m.saturation.global = -0.3
        try compare(m, input: noise)
        m.shadows.luminance = 0.3; m.midtones.luminance = 0.4; m.contrast = -0.6
        try compare(m, input: noise, tolerance: 5e-4)
        var mixer = ColorEqualizerModule()
        mixer.hue = [30, 30, 30, 10, -20, 0, 40, 5]
        mixer.saturation = [1.5, 0.4, 1, 1.8, 1, 0.6, 1, 0]
        mixer.brightness = [1.4, 1, 0.5, 1, 1.8, 1, 0.2, 1]
        try compare(mixer, input: noise)
    }

    // MARK: Renderer

    func testFullEditMatchesCPUWithTwoTransfers() throws {
        var h = EditGraph.defaults(isRaw: true)
        var teq = ToneEqualizerModule()
        teq.gains = [0.6, 0.8, 1.0, 0.9, 0.5, 0, -0.6, -1.4, -1.8]
        h.update(teq)
        let src = TestScene.make(width: 150, height: 100, illuminantKelvin: 3200)
        let ctx = RenderContext(asShotIlluminant: Chromaticity.planckian(kelvin: 3200))
        let gpu = try renderer.render(src, graph: h, context: ctx)
        let cpu = Pipeline.render(src, graph: h, context: ctx)
        assertMatches(gpu.image, cpu.image, tolerance: 5e-4)
        XCTAssertEqual(gpu.notes, cpu.notes)
        // Everything runs on the GPU (this photo isn't turned, so orientation does nothing).
        XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
        XCTAssertEqual(renderer.lastStats.gpuSteps, 6, "denoise, exposure, calibration, sharpening, sigmoid, tone equalizer")
        XCTAssertEqual(renderer.lastStats.transfers, 2)
    }

    func testCPUOnlyModulesInTheMiddleAreHandedOver() throws {
        var h = EditHistory()
        var e = ExposureModule(); e.exposure = 0.5
        h.update(e)
        // A crop blended with the photo as it was: too odd to have a kernel for.
        var w = BlobWriter()
        w.u32(1); w.i32(0); w.u32(0x18); w.f32(0); w.f32(35)
        var crop = CropModule(); crop.left = 0.1; crop.right = 0.8; crop.top = 0.2
        var blended = crop.historyItem()
        blended.blendParams = w.data
        h.record(blended)
        var cb = ColorBalanceRGBModule(); cb.vibrance = 0.3
        h.update(cb)
        h.update(SigmoidModule())
        let src = image()
        let gpu = try renderer.render(src, graph: EditGraph(darktable: h, isRaw: true))
        let cpu = Pipeline.render(src, graph: EditGraph(darktable: h, isRaw: true))
        assertMatches(gpu.image, cpu.image)
        // Up for exposure, down for the blend, up again, down at the end.
        XCTAssertEqual(renderer.lastStats.cpuSteps, 1)
        XCTAssertEqual(renderer.lastStats.transfers, 4)
    }

    func testUniformOpacity() throws {
        var w = BlobWriter()
        w.u32(1); w.i32(0); w.u32(0x18); w.f32(0); w.f32(35)
        var e = ExposureModule(); e.exposure = 2
        var item = e.historyItem()
        item.blendParams = w.data
        var h = EditHistory()
        h.record(item)
        h.update(SigmoidModule())
        let src = image()
        assertMatches(try renderer.render(src, graph: EditGraph(darktable: h, isRaw: true)).image, Pipeline.render(src, graph: EditGraph(darktable: h, isRaw: true)).image)
    }

    func testFrameIsReusedAcrossRenders() throws {
        let h = EditGraph.defaults(isRaw: true)
        let src = image()
        _ = try renderer.render(src, graph: h)
        let first = try renderer.frame(width: src.width, height: src.height)
        _ = try renderer.render(src, graph: h)
        XCTAssertTrue(first === (try renderer.frame(width: src.width, height: src.height)))
    }

    /// Every tool twice in one edit, with different settings: the second's mustn't reach the
    /// first, though both are queued before either runs (two Color Mixers did, #118).
    func testTwoOfEachTool() throws {
        var checked: Set<ToolID> = []
        func check<M: Tool & GPUModule>(_ name: String, _ first: M, _ second: M, tolerance: Float = 5e-4) throws {
            XCTAssertNotEqual(first, second, name)
            let graph = EditGraph(base: .list(["first", "second"]), nodes: ["first": TestGraphs.node(first), "second": TestGraphs.node(second)])
            let src = TestScene.make(width: 120, height: 80)
            let gpu = try renderer.render(src, graph: graph).image, cpu = Pipeline.render(src, graph: graph).image
            assertMatches(gpu, cpu, tolerance: tolerance)
            XCTAssertEqual(renderer.lastStats.cpuSteps, 0, name)
            checked.insert(M.tool)
        }
        var mixer = (ColorEqualizerModule(), ColorEqualizerModule())
        mixer.0.saturation = Array(repeating: 1.6, count: 8); mixer.1.saturation = Array(repeating: 0.4, count: 8)
        try check("Color Mixer", mixer.0, mixer.1)
        var exposure = (ExposureModule(), ExposureModule())
        exposure.0.exposure = 1; exposure.1.exposure = -0.4
        try check("Exposure", exposure.0, exposure.1)
        var zones = (ToneEqualizerModule(), ToneEqualizerModule())
        zones.0.gains = [0, 0, 0.5, 0.5, 0.2, 0, 0, 0, 0]; zones.1.gains = [0, 0, 0, 0, 0, 0, -0.3, -0.5, -0.5]
        try check("Tone Equalizer", zones.0, zones.1)
        var contrast = (LocalContrastModule(), LocalContrastModule())
        contrast.0.detail = 0.6; contrast.1.detail = -0.3
        try check("Local Contrast", contrast.0, contrast.1)
        var tones = (HighlightsShadowsModule(), HighlightsShadowsModule())
        tones.0.highlights = -1; tones.1.shadows = 1
        try check("Highlights & Shadows", tones.0, tones.1)
        var light = (ColorCalibrationModule(), ColorCalibrationModule())
        light.0.red = [1.1, -0.05, -0.05, 0]; light.1.blue = [0.1, 0, 0.9, 0]
        try check("White Balance & Color", light.0, light.1)
        var grade = (ColorBalanceRGBModule(), ColorBalanceRGBModule())
        grade.0.vibrance = 0.5; grade.1.hueAngle = 40
        try check("Color Grading", grade.0, grade.1)
        var sharpen = (SharpenModule(), SharpenModule())
        sharpen.0.amount = 1; sharpen.1.radius = 4
        try check("Sharpening", sharpen.0, sharpen.1)
        var denoise = (DenoiseModule(), DenoiseModule())
        denoise.0.luminance = 0; denoise.1.color = 0
        try check("Denoise", denoise.0, denoise.1, tolerance: 1e-3)
        var tone = (SigmoidModule.smooth, SigmoidModule())
        tone.1.contrast = 1.1
        try check("Tone Mapping", tone.0, tone.1)
        XCTAssertEqual(checked, Set(Base.standardTools.filter { ModuleRegistry.tool(for: $0) is any GPUModule.Type }))
    }

    func testManyDispatchesInOneBatch() throws {
        // More dispatches than one Vulkan descriptor pool holds, to exercise mid-batch flushes.
        var h = EditHistory()
        for i in 0..<1100 {
            var e = ExposureModule(); e.exposure = i % 2 == 0 ? 0.01 : -0.01
            h.update(e, multiPriority: Int32(i))
        }
        h.update(SigmoidModule())
        let src = image(width: 8, height: 8)
        assertMatches(try renderer.render(src, graph: EditGraph(darktable: h, isRaw: true)).image, Pipeline.render(src, graph: EditGraph(darktable: h, isRaw: true)).image, tolerance: 1e-3)
    }

    func testBackendDescribesItself() {
        print("GPU backend: \(type(of: renderer.backend)) on \(renderer.backend.deviceName)")
        XCTAssertFalse(renderer.backend.deviceName.isEmpty)
    }
}

final class GPULifetimeTests: XCTestCase {
    /// Releasing the backend before the renderer's buffers must not crash (it did once).
    func testBuffersOutliveTheirBackend() throws {
        guard var backend = GPUBackends.makeDefault() else { throw XCTSkip("no GPU backend") }
        var renderer: GPURenderer? = GPURenderer(backend: backend)
        let frameBuffer = try backend.makeBuffer(byteCount: 64)
        _ = try renderer!.render(ImageBuffer(width: 4, height: 4), graph: EditGraph.defaults(isRaw: true))
        backend = GPUBackends.makeDefault()!   // drop our reference to the first backend
        renderer = nil                          // …and the renderer, which held it
        XCTAssertEqual(frameBuffer.byteCount, 64)  // a buffer from the first backend is still fine
        _ = renderer
    }
}
