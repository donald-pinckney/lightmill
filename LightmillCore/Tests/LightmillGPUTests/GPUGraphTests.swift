import XCTest
@testable import LightmillCore
import LightmillTestSupport
@testable import LightmillGPU

/// The GPU rendering a graph: masks, results that are needed again later, and the picture it
/// keeps for the next render. Everything is compared with the CPU's.
final class GPUGraphTests: XCTestCase {
    /// Counts the buffers that are made and what runs, and can fail.
    final class CountingBackend: GPUBackend {
        let backend: GPUBackend
        var made: [Int] = [], kernels: [GPUKernel] = [], fails = false
        init(_ backend: GPUBackend) { self.backend = backend }
        var deviceName: String { backend.deviceName }
        func makeBuffer(byteCount: Int) throws -> GPUBuffer { made.append(byteCount); return try backend.makeBuffer(byteCount: byteCount) }
        func write(_ values: [Float], to buffer: GPUBuffer) { backend.write(values, to: buffer) }
        func read(_ buffer: GPUBuffer, count: Int) -> [Float] { backend.read(buffer, count: count) }
        func readBytes(_ buffer: GPUBuffer, count: Int) -> [UInt8] { backend.readBytes(buffer, count: count) }
        func encode(_ kernel: GPUKernel, buffers: [GPUBuffer], params: [Float], width: Int, height: Int) throws {
            kernels.append(kernel)
            try backend.encode(kernel, buffers: buffers, params: params, width: width, height: height)
        }
        func flush() throws {
            if fails { throw GPUError("a test") }
            try backend.flush()
        }
    }

    static let shared: GPUBackend? = GPUBackends.makeDefault()
    var backend: CountingBackend!
    var renderer: GPURenderer!

    override func setUpWithError() throws {
        guard let shared = Self.shared else { throw XCTSkip("no GPU backend on this machine") }
        backend = CountingBackend(shared)
        renderer = GPURenderer(backend: backend)
        LensProfiles.shared.database = try LensDatabase(xml: [Data(GPUGeometryTests.xml.utf8)])
    }

    override func tearDown() { LensProfiles.shared.database = nil }

    /// Soft and hard edges, light and dark, no two pixels alike.
    static func image(width: Int = 240, height: Int = 160) -> ImageBuffer {
        var img = ImageBuffer(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                var l = 0.3 + 0.25 * sinf(Float(x) * 0.09) * cosf(Float(y) * 0.07)
                if (x / 31 + y / 23) % 2 == 0 { l *= 2 }
                img.setRGB(x, y, SIMD3(l * 1.1, l, l * 0.8 + 0.0005 * Float(x)))
            }
        }
        return img
    }

    static let lens: LensModule = {
        var m = LensModule()
        (m.camera, m.cropFactor, m.lens, m.focalLength, m.aperture) = ("Testco 1", 1.5, "Testco 20mm F4", 20, 4)
        return m
    }()
    static let crop: CropModule = {
        var m = CropModule()
        (m.left, m.top, m.right, m.bottom) = (0.1, 0.2, 0.85, 0.9)
        return m
    }()

    func check(_ graph: EditGraph, _ what: String, _ source: ImageBuffer = image(), context: RenderContext = RenderContext(),
               file: StaticString = #filePath, line: UInt = #line) throws {
        let plan = TestGraphs.plan(graph, context)
        let gpu = try renderer.render(source, plan: plan, context: context)
        assertMatches(gpu.image, Pipeline.render(source, plan: plan, context: context).image, what, file: file, line: line)
    }

    // MARK: Gray photos

    /// A gray photo stays gray, by the CPU's steps (#134), and is never mixed up with one in
    /// color: what's kept on the GPU for the one isn't used for the other.
    func testAGrayPhoto() throws {
        var source = Self.image()
        source.mapRGB { SIMD3(repeating: $0.y) }
        let gray = RenderContext().with { $0.isGray = true }
        var denoise = DenoiseModule(), tinted = ColorBalanceRGBModule()
        (denoise.luminance, denoise.color) = (0.8, 1)
        (tinted.shadows.chroma, tinted.shadows.hue) = (0.3, 250)
        let tools: [any Tool] = [denoise, Self.lens, TestGraphs.bright, ColorCalibrationModule.whiteBalance(kelvin: 3000), SigmoidModule.smooth]
        let graph = TestGraphs.graph(tools)
        try check(graph, "gray", source, context: gray)
        try check(TestGraphs.graph(tools + [tinted]), "tinted", source, context: gray)

        func colored(_ context: RenderContext) throws -> Int {
            let out = try renderer.renderDisplay(source, graph: graph, context: context, space: .sRGB, sourceKey: "p").rgba
            return stride(from: 0, to: out.count, by: 4).filter { abs(Int(out[$0]) - Int(out[$0 + 2])) > 1 }.count
        }
        XCTAssertEqual(try colored(gray), 0)
        XCTAssertGreaterThan(try colored(RenderContext()), source.pixelCount / 2)
        XCTAssertFalse(renderer.lastStats.reusedSource)
        XCTAssertEqual(try colored(gray), 0)
    }

    // MARK: Denoise after other tools

    /// It gets the photo's noise as they left it (#161), by the CPU's steps.
    func testDenoiseWhereItIsntFirst() throws {
        let source = Self.image(), context = RenderContext().with { $0.noise = DenoiseModule.estimate(source) }
        var denoise = DenoiseModule(), luminance = DenoiseModule(), color = DenoiseModule(), exposure = ExposureModule()
        denoise.luminance = 1
        (luminance.color, color.luminance) = (0, 0)
        func graph(_ tools: [any Tool]) -> EditGraph {
            let ids = tools.indices.map { NodeID("n\($0)") }
            return EditGraph(base: .list(ids), nodes: Dictionary(uniqueKeysWithValues: zip(ids, tools.map(TestGraphs.node))))
        }
        func render(_ tools: [any Tool]) throws -> ImageBuffer { try renderer.render(source, plan: Pipeline.plan(graph(tools)), context: context).image }
        for ev in [-2, 2, 4] as [Float] {
            exposure.exposure = ev
            try check(graph([exposure, denoise]), "\(ev) EV", context: context)
            let after = try render([exposure, denoise]), before = try render([denoise, exposure])
            XCTAssertLessThan(zip(after.pixels, before.pixels).map { abs($0 - $1) }.max()! / exp2f(ev), 1e-5, "\(ev) EV")
        }
        exposure.black = 0.002
        try check(graph([exposure, denoise]), "with a black level", context: context)
        try check(graph([color, exposure, luminance]), "in two", context: context)
        try check(graph([SigmoidModule.smooth, denoise]), "where it can't run", context: context)
    }

    // MARK: Masks

    func testMaskedExposure() throws {
        let tools: [any Tool] = [FlipModule(orientation: 5), TestGraphs.bright, Self.crop, SigmoidModule.smooth]
        for (name, warps) in [("standing", []), ("straightened", [TestGraphs.turned]), ("with a lens", [Self.lens]), ("both", [Self.lens, TestGraphs.turned])] as [(String, [any Tool])] {
            let before = TestGraphs.graph(warps + tools)
            var after = before
            after.rewire([NodeID](warps.map { NodeID(type(of: $0).tool) }) + ["orientation", "crop", "exposure", "tone_mapping"])
            for source in [.photo, "orientation"] as [NodeID] {
                try check(TestGraphs.masking("exposure", from: source, in: before), "\(name), before Crop, from \(source)")
                var masked = TestGraphs.masking("exposure", from: source, in: after)
                try check(masked, "\(name), after Crop, from \(source)")
                masked.nodes["exposure"]!.opacity = 0.4
                try check(masked, "\(name), after Crop, from \(source), 40%")
            }
        }
    }

    /// Made in a frame of its own, which is undone.
    func testAMaskFromAnotherFrame() throws {
        for tool in [Self.crop, TestGraphs.turned, FlipModule(orientation: 5), Self.lens] as [any Tool] {
            var graph = TestGraphs.graph([TestGraphs.bright, Self.crop])
            graph.nodes["other"] = TestGraphs.node(tool)
            graph.connect(.photo, "other")
            graph = TestGraphs.masking("exposure", from: "other", in: graph)
            try check(graph, "\(type(of: tool)) undone")
            graph.rewire(["crop", "exposure"])
            try check(graph, "\(type(of: tool)) undone, then cropped")
        }
    }

    func testMasksFromMasksAndSeveralUses() throws {
        var graph = TestGraphs.graph([TestGraphs.bright, SharpenModule(), SigmoidModule.smooth])
        graph = TestGraphs.masking("exposure", from: .photo, in: graph)
        graph.nodes["mask"]!.opacity = 0.7
        graph.nodes["inverse"] = TestGraphs.node(InverseMask())
        graph.connect("mask", "inverse", Link.mask)
        // The same mask on one tool, and its other half on the next two.
        graph.connect("inverse", "sharpening", Link.mask)
        graph.connect("inverse", "tone_mapping", Link.mask)
        try check(graph, "one mask three times")
        XCTAssertEqual(renderer.lastStats.gpuSteps, 3)
    }

    func testTheMixIsTheCPUs() throws {
        let before = Self.image(width: 61, height: 37)
        var after = before, mask = before
        after.pixels = after.pixels.map { $0 * 3 - 0.2 }
        // Below 0 and above 1 too.
        for i in stride(from: 0, to: mask.pixels.count, by: 4) { mask.pixels[i] = Float(i % 173) / 100 - 0.3 }
        func buffer(_ values: [Float]) throws -> GPUBuffer {
            let b = try backend.makeBuffer(byteCount: values.count * 4)
            backend.write(values, to: b)
            return b
        }
        for (opacity, masked) in [(1, true), (0.35, true), (0.35, false)] as [(Float, Bool)] {
            var cpu = after
            if masked { Pipeline.blendInPlace(&cpu, under: before, mask: mask, opacity: opacity) } else { Pipeline.blendInPlace(&cpu, under: before, opacity: opacity) }
            let image = try buffer(after.pixels), under = try buffer(before.pixels)
            let maskBuffer = try masked ? buffer(stride(from: 0, to: mask.pixels.count, by: 4).map { mask.pixels[$0] }) : under
            try backend.encode(.mix4, buffers: [image, under, maskBuffer], params: [61, 37, opacity, masked ? 1 : 0], width: 61, height: 37)
            try backend.flush()
            let gpu = backend.read(image, count: after.pixels.count)
            XCTAssertLessThan(zip(gpu, cpu.pixels).map { abs($0 - $1) }.max()!, 1e-6)
        }
    }

    /// Whatever a graph links to what, the GPU's picture is the CPU's.
    func testAnyGraphMatches() throws {
        var random = SeededRandom(131), masked = 0, branched = 0
        let source = Self.image(width: 48, height: 36)
        let tools: [any Tool] = [TestGraphs.bright, Self.crop, TestGraphs.turned, FlipModule(orientation: 5), Self.lens, ColorEqualizerModule(),
                                 BrightnessMask(), BrightnessMask(), InverseMask(), GPUGradientTests.linear, GPUGradientTests.inverse, SigmoidModule.smooth, SharpenModule()]
            + Array(repeating: MixModule(), count: 4) + [MixModule(.add), MixModule(.multiply)]
        for trial in 0..<1000 {
            let graph = TestGraphs.random(tools, &random), context = RenderContext()
            let plan = TestGraphs.plan(graph, context)
            if plan.steps.contains(where: { $0.mask != nil }) { masked += 1 }
            if plan.steps.contains(where: { $0.over != nil && $0.over != $0.image }) { branched += 1 }
            assertMatches(try renderer.render(source, plan: plan, context: context).image, Pipeline.render(source, plan: plan, context: context).image,
                          "\(trial): \(plan.steps.map(\.node)) \(graph.links.sorted())", tolerance: 5e-4)
        }
        XCTAssertGreaterThan(masked, 50)
        XCTAssertGreaterThan(branched, 25)
    }

    /// Numbers that no slider gives (#142) don't stop the GPU either, whole or zoomed in, and
    /// the picture has the CPU's size.
    func testHostileSettings() throws {
        let source = Self.image(width: 600, height: 8), tools = HostileEdits.tools(lens: Self.lens), region = NormalizedRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)
        let context = RenderContext().with { $0.noise = DenoiseModule.estimate(source) }
        var random = SeededRandom(142), copies = 0
        let edits = HostileEdits.each(of: tools) + (0..<200).map { ("trial \($0)", HostileEdits.random(of: tools, &random)) }
        #if os(Linux)
        let every = 3 // A GPU made of software: all of them take over two minutes.
        #else
        let every = 1
        #endif
        for (i, (name, graph)) in edits.enumerated() where i % every == 0 {
            let plan = Pipeline.plan(graph, for: context)
            let size = RegionRender.outputSize(sourceWidth: source.width, sourceHeight: source.height, graph: graph, context: context)
            let shown = try renderer.renderDisplay(source, plan: plan, context: context, space: .sRGB, sourceKey: "photo")
            XCTAssertEqual([shown.width, shown.height], [size.width, size.height], name)
            let piece = try XCTUnwrap(RegionRender.prepare(source: source, graph: graph, plan: plan, context: context, region: region, scale: 1,
                                                           longest: i % 4 == 0 ? SmallCopy.longest : 400), name)
            if piece.small != nil { copies += 1 }
            _ = try renderer.render(piece)
        }
        XCTAssertGreaterThan(copies, edits.count / every / 2)
        // And the next picture is as it should be.
        try check(TestGraphs.graph([TestGraphs.bright, Self.lens, SharpenModule(), SigmoidModule.smooth]), "after them", source, context: context)
    }

    /// A zoomed-in piece, whose warp and masks are the whole photo's.
    func testAMaskedPieceMatches() throws {
        let source = Self.image(), context = RenderContext(), region = NormalizedRect(x: 0.3, y: 0.25, width: 0.3, height: 0.3)
        for warps in [[], [TestGraphs.turned]] as [[any Tool]] {
            for (node, from) in [("exposure", .photo), ("sharpening", "crop")] as [(NodeID, NodeID)] {
                let graph = TestGraphs.masking(node, from: from, in: TestGraphs.graph(warps + [TestGraphs.bright, Self.crop, SharpenModule()]))
                let layout = try XCTUnwrap(RegionRender.layout(sourceWidth: source.width, sourceHeight: source.height, plan: TestGraphs.plan(graph, context),
                                                               context: context, region: region, scale: 1))
                let piece = RegionRender.prepare(cutOut: RegionRender.cutOut(source, layout), layout: layout, graph: graph, context: context)
                assertMatches(try renderer.render(piece) { TestGraphs.plan($0, $1) }.image, Pipeline.render(piece) { TestGraphs.plan($0, $1) }.image, "\(node) from \(from), \(warps.count) warps")
            }
        }
    }

    /// In every order of the tools that move pixels, with the filters anywhere between them, and a
    /// mask from any step before: as in the whole photo, and as on the CPU (#187).
    func testAPieceMatchesInAnyOrder() throws {
        let source = Self.image(width: 480, height: 320), context = RenderContext()
        let tones = GPUSmallCopyTests.tones, local = GPUSmallCopyTests.local
        var zones = ToneEqualizerModule(), random = SeededRandom(187)
        (zones.gains, zones.blending) = ([1, 0.8, 0.5, 0.2, 0, -0.3, -0.6, -0.8, -1], 3)
        let all = TestGraphs.graph(TestGraphs.geometry(lens: Self.lens) + [TestGraphs.bright, tones, zones, local, SharpenModule()])
        let filters: [NodeID] = ["exposure", "highlights_shadows", "tone_equalizer", "local_contrast", "sharpening"]
        for (n, geometry) in TestGraphs.orders(["lens_correction", "rotate_perspective", "orientation", "crop"]).enumerated() {
            for between in [false, true] {
                var order = geometry + filters
                if between { for id in filters { order.removeAll { $0 == id }; order.insert(id, at: Int.random(in: 0...order.count, using: &random)) } }
                var graph = all
                graph.rewire(order)
                if between, let masked = filters.randomElement(using: &random), let i = order.firstIndex(of: masked) {
                    graph = TestGraphs.masking(masked, from: ([.photo] + order[..<i]).randomElement(using: &random)!, BrightnessMask(threshold: 0.2, radius: 3), in: graph)
                    if n % 2 == 0 { graph.nodes["mask"] = TestGraphs.node(GPUGradientTests.radial) }
                }
                let what = "\(n): \(graph.path()), \(graph.links.filter { $0.to == "mask" || $0.input == Link.mask })", plan = TestGraphs.plan(graph, context)
                let whole = try renderer.render(source, plan: plan, context: context).image
                let part = NormalizedRect(x: 150 / Double(whole.width), y: 120 / Double(whole.height), width: 50 / Double(whole.width), height: 40 / Double(whole.height))
                let piece = try XCTUnwrap(RegionRender.prepare(source: source, graph: graph, plan: plan, context: context, region: part, scale: 1))
                let gpu = try renderer.render(piece) { TestGraphs.plan($0, $1) }.image
                let x = Int((piece.inner.x * Double(gpu.width)).rounded()), y = Int((piece.inner.y * Double(gpu.height)).rounded())
                assertMatches(gpu.cropped(x: x, y: y, width: 50, height: 40), whole.cropped(x: 150, y: 120, width: 50, height: 40), what, tolerance: 2e-3)
                if n % 4 == 0 { assertMatches(gpu, Pipeline.render(piece) { TestGraphs.plan($0, $1) }.image, "\(what), on the CPU", tolerance: 2e-3) }
            }
        }
    }

    // MARK: Buffers

    func testAnEditWithoutMasksWorksInOneBuffer() throws {
        let source = Self.image(width: 640, height: 480), picture = 640 * 480 * 16
        func buffers(_ graph: EditGraph) throws -> Int {
            renderer = GPURenderer(backend: backend)
            backend.made = []
            try check(graph, "", source)
            let count = backend.made.filter { $0 >= picture }.count
            // The next render makes none.
            backend.made = []
            try check(graph, "", source)
            XCTAssertEqual(backend.made.filter { $0 >= picture }, [])
            return count
        }
        var graph = TestGraphs.graph([TestGraphs.bright, SharpenModule(), SigmoidModule.smooth])
        XCTAssertEqual(try buffers(graph), 1)
        graph.nodes["exposure"]!.opacity = 0.5; graph.nodes["sharpening"]!.opacity = 0.5; graph.nodes["tone_mapping"]!.opacity = 0.5
        XCTAssertEqual(try buffers(graph), 2, "before and after each step")
        XCTAssertEqual(try buffers(TestGraphs.graph([FlipModule(orientation: 3), TestGraphs.bright, Self.crop, TestGraphs.turned])), 2, "from one to the other")
        // The photo is needed until the last step, for its mask.
        graph = TestGraphs.masking("tone_mapping", from: "exposure", in: TestGraphs.graph([TestGraphs.bright, SharpenModule(), SigmoidModule.smooth]))
        XCTAssertLessThanOrEqual(try buffers(graph), 3)
    }

    /// A tool's scratch buffers are free for the next one, which mostly finds what it needs
    /// among them. Dragging a slider makes no buffers but the small ones for its tables.
    func testToolsShareTheirScratchBuffers() throws {
        let source = Self.image(width: 640, height: 480), pixels = 640 * 480
        var local = LocalContrastModule(), tones = HighlightsShadowsModule()
        (local.detail, tones.highlights, tones.shadows) = (0.6, -1, 1)
        func bytes(_ tools: [any Tool]) throws -> Int {
            renderer = GPURenderer(backend: backend)
            backend.made = []
            var graph = TestGraphs.graph(tools + [SigmoidModule.smooth])
            let context = RenderContext().with { $0.noise = DenoiseModule.estimate(source) }
            _ = try renderer.renderDisplay(source, graph: graph, context: context, space: .sRGB)
            let made = backend.made.reduce(0, +)
            backend.made = []
            for exposure in [0.4, 0.5] {
                graph.nodes["exposure"]?.settings.values["exposure"] = .number(exposure)
                _ = try renderer.renderDisplay(source, graph: graph, context: context, space: .sRGB)
            }
            XCTAssertEqual(backend.made.filter { $0 > 16_384 }, [], "\(tools.map { type(of: $0) })")
            return made
        }
        let start = try bytes([DenoiseModule(), TestGraphs.bright, SharpenModule()])
        let both = try bytes([DenoiseModule(), TestGraphs.bright, tones, local, SharpenModule()])
        // Alone, either needs more than 8 numbers a pixel.
        XCTAssertLessThan(both - start, 5 * 4 * pixels)
    }

    // MARK: The picture that's kept

    func testAKeptPictureIsUsedForAsLongAsItsTheSame() throws {
        let source = Self.image(), context = RenderContext().with { $0.noise = DenoiseModule.estimate(Self.image()) }
        let start = TestGraphs.graph([DenoiseModule(), TestGraphs.turned, TestGraphs.bright, SigmoidModule.smooth])
        func render(_ graph: EditGraph, _ source: ImageBuffer = source, _ context: RenderContext = context, key: String = "photo") throws -> Bool {
            let display = try renderer.renderDisplay(source, graph: graph, context: context, space: .sRGB, sourceKey: key)
            let cpu = OutputEncoder.rgba8(Pipeline.render(source, graph: graph, context: context).image, space: .sRGB)
            XCTAssertEqual(display.rgba.count, cpu.count)
            XCTAssertLessThanOrEqual(zip(display.rgba, cpu).filter { abs(Int($0) - Int($1)) > 1 }.count, 4)
            return renderer.lastStats.reusedSource
        }
        XCTAssertFalse(try render(start))
        var graph = start
        graph.nodes["exposure"]!.settings.values["exposure"] = .number(0.3)
        XCTAssertTrue(try render(graph))
        XCTAssertEqual(renderer.lastStats.transfers, 0)
        graph.nodes["rotate_perspective"]!.settings.values["rotation"] = .number(2)
        graph.nodes["exposure"]!.opacity = 0.5
        XCTAssertTrue(try render(graph))
        graph.nodes["tone_mapping"]!.enabled = false
        graph.nodes["crop"] = TestGraphs.node(Self.crop)
        XCTAssertTrue(try render(graph))
        // The picture kept wasn't changed by any of that.
        XCTAssertTrue(try render(start))

        // Denoise, the photo, its size, or what's known about it.
        graph = start
        graph.nodes["denoise"]!.settings.values["color"] = .number(0.9)
        XCTAssertFalse(try render(graph))
        XCTAssertFalse(try render(start), "only one is kept of each photo")
        graph.nodes["denoise"]!.enabled = false
        XCTAssertFalse(try render(graph))
        XCTAssertTrue(try render(graph))
        XCTAssertFalse(try render(start, source, key: "another"))
        XCTAssertFalse(try render(start, Self.image(width: 200, height: 150), key: "another"))
        XCTAssertFalse(try render(start, Self.image(width: 200, height: 150), context.with { $0.scale = 0.5 }, key: "another"))
    }

    /// A mask made from the photo or from Denoise's picture, on a tool after it, when Denoise
    /// doesn't run again.
    func testMasksWithAKeptPicture() throws {
        let source = Self.image(), context = RenderContext().with { $0.noise = DenoiseModule.estimate(Self.image()) }
        for from in [.photo, "denoise"] as [NodeID] {
            for tools in [[DenoiseModule(), TestGraphs.bright], [TestGraphs.bright]] as [[any Tool]] {
                let graph = TestGraphs.masking("exposure", from: from, in: TestGraphs.graph(tools + [TestGraphs.turned]))
                let plan = TestGraphs.plan(graph, context), cpu = OutputEncoder.rgba8(Pipeline.render(source, plan: plan, context: context).image, space: .sRGB)
                for again in [false, true] {
                    let display = try renderer.renderDisplay(source, plan: plan, context: context, space: .sRGB, sourceKey: "\(from) \(tools.count)")
                    XCTAssertEqual(renderer.lastStats.reusedSource, again)
                    XCTAssertLessThanOrEqual(zip(display.rgba, cpu).filter { abs(Int($0) - Int($1)) > 1 }.count, 4, "\(from) \(tools.count) \(again)")
                }
            }
        }
    }
}

extension XCTestCase {
    /// As `GPUGeometryTests` holds geometry: 1 part in 10,000, but for one value in 5,000 (or
    /// two, in a small picture), where a sample falls right on an edge.
    func assertMatches(_ gpu: ImageBuffer, _ cpu: ImageBuffer, _ what: String, tolerance: Float = 1e-4, edge: Float = 0.05,
                       file: StaticString = #filePath, line: UInt = #line) {
        guard gpu.width == cpu.width, gpu.height == cpu.height else {
            return XCTFail("\(what): \(gpu.width)×\(gpu.height), not \(cpu.width)×\(cpu.height)", file: file, line: line)
        }
        let off = zip(gpu.pixels, cpu.pixels).map { abs($0 - $1) / max(1, abs($1)) }
        let bad = off.filter { !($0 <= tolerance) }
        XCTAssertLessThanOrEqual(bad.count, max(2, off.count / 5_000), "\(what), worst \(off.max() ?? 0)", file: file, line: line)
        XCTAssertFalse(bad.contains { !($0 <= edge) }, "\(what), worst \(off.max() ?? 0)", file: file, line: line)
    }
}
