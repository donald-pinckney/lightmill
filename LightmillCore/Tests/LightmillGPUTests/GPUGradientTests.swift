import LightmillTestSupport
import XCTest
@testable import LightmillCore
@testable import LightmillGPU

/// Gradient masks made on the GPU, against the CPU's.
final class GPUGradientTests: XCTestCase {
    var backend: GPUGraphTests.CountingBackend!
    var renderer: GPURenderer!

    override func setUpWithError() throws {
        guard let shared = GPUGraphTests.shared else { throw XCTSkip("no GPU backend on this machine") }
        backend = GPUGraphTests.CountingBackend(shared)
        renderer = GPURenderer(backend: backend)
        LensProfiles.shared.database = try LensDatabase(xml: [Data(GPUGeometryTests.xml.utf8)])
    }

    override func tearDown() { LensProfiles.shared.database = nil }

    static let linear: LinearGradientModule = { var m = LinearGradientModule(); (m.start, m.end) = (SIMD2(0.25, 0.1), SIMD2(0.7, 0.8)); return m }()
    static let radial: RadialGradientModule = {
        var m = RadialGradientModule()
        (m.center, m.radius, m.rotation) = (SIMD2(0.45, 0.4), SIMD2(0.3, 0.15), 30)
        return m
    }()
    static let inverse: RadialGradientModule = { var m = radial; m.isInverted = true; return m }()
    static let masks: [any GradientMask] = [linear, radial, inverse]

    static func masking(_ node: NodeID, _ mask: any Tool, in graph: EditGraph) -> EditGraph {
        var graph = graph
        graph.nodes["mask"] = TestGraphs.node(mask)
        graph.connect(.photo, "mask")
        graph.connect("mask", node, Link.mask)
        return graph
    }

    /// The mask itself, as it's shown.
    func shown(_ graph: EditGraph, _ photo: ImageBuffer) throws -> (mask: [Float], width: Int)? {
        var buffer: GPUBuffer?
        guard let size = try renderer.renderMask(of: "mask", photo: photo, graph: graph, deliver: { mask, _, _ in buffer = mask }) else { return nil }
        return (backend.read(buffer!, count: size.width * size.height), size.width)
    }

    /// The same in a piece.
    func shown(_ piece: PreparedRegion) throws -> (mask: [Float], width: Int)? {
        var buffer: GPUBuffer?
        guard let size = try renderer.renderMask(of: "mask", in: piece, deliver: { mask, _, _ in buffer = mask }) else { return nil }
        return (backend.read(buffer!, count: size.width * size.height), size.width)
    }

    func assertSameMask(_ graph: EditGraph, _ photo: ImageBuffer, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
        try assertSame(shown(graph, photo), Pipeline.mask(of: "mask", photo: photo, graph: graph), what, file: file, line: line)
    }

    func assertSame(_ gpu: (mask: [Float], width: Int)?, _ cpu: ImageBuffer?, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let gpu = try XCTUnwrap(gpu, what, file: file, line: line), cpu = try XCTUnwrap(cpu, what, file: file, line: line)
        XCTAssertEqual([gpu.width, gpu.mask.count], [cpu.width, cpu.pixelCount], what, file: file, line: line)
        let off = gpu.mask.indices.map { abs(gpu.mask[$0] - cpu.pixels[4 * $0]) }
        // Right on a hard edge, either side will do.
        XCTAssertLessThanOrEqual(off.filter { !($0 <= 1e-4) }.count, max(2, off.count / 5000), "\(what), worst \(off.max()!)", file: file, line: line)
        XCTAssertFalse(gpu.mask.contains { !($0 >= 0 && $0 <= 1) }, what, file: file, line: line)
    }

    func testMasksMatch() throws {
        let photo = GPUGraphTests.image()
        for (i, mask) in Self.masks.enumerated() {
            for (name, tools) in [("alone", []), ("cropped", [GPUGraphTests.crop]), ("turned", [FlipModule(orientation: 6), GPUGraphTests.crop]), ("straightened", [TestGraphs.turned]),
                                  ("all", [GPUGraphTests.lens, TestGraphs.turned, FlipModule(orientation: 5), GPUGraphTests.crop])] as [(String, [any Tool])] {
                let graph = Self.masking("exposure", mask, in: TestGraphs.graph(tools + [TestGraphs.bright]))
                try assertSameMask(graph, photo, "\(i), \(name)")
                XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
                XCTAssertEqual(renderer.lastStats.transfers, 0, "the photo isn't needed for it")
                var half = graph
                half.nodes["mask"]!.opacity = 0.3
                try assertSameMask(half, photo, "\(i), \(name), 30%")
            }
        }
        var off = Self.masking("exposure", Self.linear, in: TestGraphs.graph([TestGraphs.bright]))
        off.nodes["mask"]!.enabled = false
        XCTAssertNil(try shown(off, photo))
    }

    /// The red picture of it: more red where there's more of the mask, and see-through where there's
    /// none.
    func testTheOverlayMatches() throws {
        let photo = GPUGraphTests.image()
        for (i, mask) in Self.masks.enumerated() {
            for tools in [[], [TestGraphs.turned, FlipModule(orientation: 6), GPUGraphTests.crop]] as [[any Tool]] {
                let graph = Self.masking("exposure", mask, in: TestGraphs.graph(tools + [TestGraphs.bright]))
                var gpu: [UInt8] = []
                let size = try XCTUnwrap(renderer.renderMaskOverlay(of: "mask", photo: photo, graph: graph) { encoded, width, height in
                    try backend.flush()
                    gpu = backend.readBytes(encoded, count: width * height * 4)
                })
                let cpu = MaskOverlay.rgba8(try XCTUnwrap(Pipeline.mask(of: "mask", photo: photo, graph: graph)))
                XCTAssertEqual(gpu.count, cpu.count)
                XCTAssertEqual(size.width * size.height * 4, cpu.count)
                XCTAssertLessThanOrEqual(zip(gpu, cpu).map { abs(Int($0) - Int($1)) }.max()!, 1, "\(i)")
                XCTAssertEqual(cpu.max(), 128)
                XCTAssertEqual(cpu.min(), 0)
                for p in stride(from: 0, to: gpu.count, by: 4) where gpu[p] != gpu[p + 3] || gpu[p + 1] != 0 || gpu[p + 2] != 0 { return XCTFail("not red at \(p / 4)") }
                XCTAssertEqual(renderer.lastStats.transfers, 0, "the photo isn't needed for it")
            }
        }
        var off = Self.masking("exposure", Self.linear, in: TestGraphs.graph([TestGraphs.bright]))
        off.nodes["mask"]!.enabled = false
        XCTAssertNil(try renderer.renderMaskOverlay(of: "mask", photo: photo, graph: off) { _, _, _ in XCTFail("nothing to show") })
    }

    /// The numbers a stored edit can hold, whatever they are.
    func testAnyNumbersMatch() throws {
        let numbers: [Float] = [0, 0.5, 1, -3, 1e-30, 1e-45, 1e20, -1e38, .greatestFiniteMagnitude]
        var random = SeededRandom(160)
        func number() -> Float { numbers.randomElement(using: &random)! }
        func point() -> SIMD2<Float> { SIMD2(number(), number()) }
        let photo = GPUGraphTests.image(width: 23, height: 17)
        for _ in 0..<150 {
            var linear = Self.linear, radial = Self.radial
            (linear.start, linear.end) = (point(), point())
            (radial.center, radial.radius, radial.rotation, radial.feather, radial.isInverted) = (point(), point(), number(), number(), .random(using: &random))
            for tool in [linear, radial] as [any GradientMask] {
                let g = tool.gradient(width: 23, height: 17, part: .full)
                let mask = try backend.makeBuffer(byteCount: 23 * 17 * 4)
                try backend.encode(.gradient, buffers: [mask, mask], params: [23, 17, g.origin.x, g.origin.y, g.right.x, g.right.y, g.down.x, g.down.y, g.softness,
                                                                       g.isRadial ? 1 : 0, g.isInverted ? 1 : 0, 1, 0, 0], width: 23, height: 17)
                try backend.flush()
                let values = backend.read(mask, count: 23 * 17)
                XCTAssertFalse(values.contains { !($0 >= 0 && $0 <= 1) }, "\(tool)")
                // Right on a hard edge far away, either side will do.
                XCTAssertLessThanOrEqual(values.indices.filter { abs(values[$0] - g.value(Float($0 % 23), Float($0 / 23))) > 1e-3 }.count, 25, "\(tool)")
            }
            let graph = Self.masking("exposure", radial, in: TestGraphs.graph([TestGraphs.bright]))
            XCTAssertFalse(try renderer.render(photo, graph: graph).image.pixels.contains { !$0.isFinite })
        }
    }

    /// The CPU's picture, for every tool that can have a mask, with and without geometry.
    func testMaskedToolsMatch() throws {
        let photo = GPUGraphTests.image(), context = RenderContext().with { $0.noise = DenoiseModule.estimate(photo) }
        let tools: [any Tool] = [DenoiseModule(), TestGraphs.bright, GPUSmallCopyTests.tones, GPUSmallCopyTests.local, SharpenModule(), SigmoidModule.smooth]
        for geometry in [[], [GPUGraphTests.lens, TestGraphs.turned, FlipModule(orientation: 6), GPUGraphTests.crop]] as [[any Tool]] {
            for tool in tools {
                let node = NodeID(type(of: tool).tool)
                for mask in Self.masks {
                    var graph = Self.masking(node, mask, in: TestGraphs.graph(geometry + tools))
                    graph.nodes[node]!.opacity = 0.8
                    let gpu = try renderer.render(photo, graph: graph, context: context).image, cpu = Pipeline.render(photo, graph: graph, context: context).image
                    XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
                    assertMatches(gpu, cpu, "\(node), \(geometry.count) tools", tolerance: 5e-4)
                }
            }
        }
    }

    /// Two tools through one mask, one through another, and a mask within a mask (which the CPU
    /// makes).
    func testSeveralMasks() throws {
        var graph = Self.masking("exposure", Self.linear, in: TestGraphs.graph([TestGraphs.turned, TestGraphs.bright, GPUGraphTests.crop, SharpenModule(), SigmoidModule.smooth]))
        graph.connect("mask", "sharpening", Link.mask)
        graph.nodes["other"] = TestGraphs.node(Self.radial)
        graph.connect(.photo, "other")
        graph.connect("other", "tone_mapping", Link.mask)
        func check(_ what: String) throws {
            let photo = GPUGraphTests.image()
            assertMatches(try renderer.render(photo, graph: graph).image, Pipeline.render(photo, graph: graph).image, what)
        }
        try check("two masks")
        XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
        graph.connect("other", "mask", Link.mask)
        try check("one within the other")
        XCTAssertEqual(renderer.lastStats.cpuSteps, 1)
    }

    /// All of a mask's own tools at once, and at their start, where they change nothing.
    func testAMasksOwnTools() throws {
        let photo = GPUGraphTests.image(), context = RenderContext().with { ($0.asShotIlluminant, $0.highlightPreservation) = (SIMD2(0.37, 0.36), 1) }
        var graph = EditGraph.defaults(isRaw: true)
        graph.update(GPUGraphTests.crop)
        let plain = try renderer.render(photo, graph: graph, context: context).image
        graph.update(Self.radial, of: "mask")
        let controls = EditControls.controls(ofMask: "mask")
        for control in controls { control.set(control.defaultValue, in: &graph, context: context) }
        XCTAssertEqual(try renderer.render(photo, graph: graph, context: context).image.pixels, plain.pixels)
        for control in controls { control.set(control.defaultValue + 0.2 * (control.range.upperBound - control.defaultValue), in: &graph, context: context) }
        let gpu = try renderer.render(photo, graph: graph, context: context).image
        XCTAssertNotEqual(gpu.pixels, plain.pixels)
        assertMatches(gpu, Pipeline.render(photo, graph: graph, context: context).image, "all of them", tolerance: 1e-3)
    }

    // MARK: Zoomed in

    /// The mask itself in a piece, at a reduced scale too.
    func testAPiecesMask() throws {
        let photo = GPUGraphTests.image(width: 720, height: 480), context = RenderContext()
        for tools in [[GPUGraphTests.crop], [GPUGraphTests.lens, TestGraphs.turned, FlipModule(orientation: 6), GPUGraphTests.crop],
                      [GPUGraphTests.crop, FlipModule(orientation: 6), TestGraphs.turned, GPUGraphTests.lens]] as [[any Tool]] {
            for (i, tool) in Self.masks.enumerated() {
                let graph = Self.masking("exposure", tool, in: TestGraphs.graph(tools + [TestGraphs.bright, SharpenModule()]))
                let whole = try XCTUnwrap(Pipeline.mask(of: "mask", photo: photo, graph: graph, context: context))
                for scale in [1, 0.6] {
                    let part = NormalizedRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)
                    let piece = try XCTUnwrap(RegionRender.prepare(source: photo, graph: graph, context: context, region: part, scale: scale))
                    try assertSame(shown(piece), Pipeline.mask(of: "mask", in: piece), "\(i) at \(scale)")
                    let (mask, width) = try XCTUnwrap(shown(piece)), height = mask.count / width
                    for (u, v) in [(0.1, 0.1), (0.5, 0.5), (0.3, 0.8), (0.9, 0.6)] {
                        let x = Int((piece.inner.x + u * piece.inner.width) * Double(width)), y = Int((piece.inner.y + v * piece.inner.height) * Double(height))
                        // The same place in the whole photo, to the nearest pixel.
                        let px = part.x + ((Double(x) + 0.5) / Double(width) - piece.inner.x) / piece.inner.width * part.width
                        let py = part.y + ((Double(y) + 0.5) / Double(height) - piece.inner.y) / piece.inner.height * part.height
                        XCTAssertEqual(mask[y * width + x], whole.rgb(Int(px * Double(whole.width)), Int(py * Double(whole.height))).x, accuracy: 0.02, "\(i) at \(scale), \(u), \(v)")
                    }
                }
            }
        }
    }

    // MARK: Buffers

    /// The photo isn't kept for a mask that's drawn on it, and dragging a handle makes nothing new.
    func testBuffers() throws {
        let photo = GPUGraphTests.image(width: 640, height: 480), picture = 640 * 480 * 16
        var graph = Self.masking("sharpening", Self.radial, in: TestGraphs.graph([TestGraphs.bright, SharpenModule(), SigmoidModule.smooth]))
        backend.made = []
        _ = try renderer.render(photo, graph: graph)
        XCTAssertEqual(backend.made.filter { $0 >= picture }.count, 2, "before and after Sharpening")
        backend.made = []
        for x in [0.2, 0.3] {
            graph.nodes["mask"]!.settings.values[setting: "center.x"] = .number(x)
            _ = try renderer.render(photo, graph: graph)
        }
        XCTAssertEqual(backend.made.filter { $0 > 16_384 }, [])
    }
}
