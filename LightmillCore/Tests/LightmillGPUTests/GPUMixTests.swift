import LightmillTestSupport
import XCTest
@testable import LightmillCore
@testable import LightmillGPU

/// Branches on the GPU, against the CPU's.
final class GPUMixTests: XCTestCase {
    var backend: GPUGraphTests.CountingBackend!
    var renderer: GPURenderer!

    override func setUpWithError() throws {
        guard let shared = GPUGraphTests.shared else { throw XCTSkip("no GPU backend on this machine") }
        backend = GPUGraphTests.CountingBackend(shared)
        renderer = GPURenderer(backend: backend)
    }

    static let tools: [any Tool] = [TestGraphs.turned, TestGraphs.bright, GPUGraphTests.crop, SigmoidModule.smooth]
    static let blur: SharpenModule = { var m = SharpenModule(); (m.radius, m.amount) = (4, 1.5); return m }()

    func testEveryMode() throws {
        let source = GPUGraphTests.image(), context = RenderContext()
        for mode in MixModule.Mode.allCases {
            for (opacity, mask) in [(1, nil), (0.4, nil), (1, "made"), (0.4, "drawn")] as [(Float, String?)] {
                var graph = TestGraphs.graph(Self.tools)
                graph.branch([Self.blur, SigmoidModule.smooth], from: "crop", after: "tone_mapping", mode, opacity: opacity)
                if mask == "made" { graph = TestGraphs.masking("mix", from: .photo, in: graph) }
                if mask == "drawn" {
                    graph.nodes["mask"] = TestGraphs.node(GPUGradientTests.linear)
                    graph.connect("mask", "mix", Link.mask)
                }
                let what = "\(mode) \(opacity) \(mask ?? "no mask")", plan = TestGraphs.plan(graph, context)
                XCTAssertNotNil(plan.steps.last?.over, what)
                assertMatches(try renderer.render(source, plan: plan, context: context).image, Pipeline.render(source, plan: plan, context: context).image, what)

                let part = try XCTUnwrap(RegionRender.prepare(source: source, graph: graph, plan: plan, context: context,
                                                              region: NormalizedRect(x: 0.3, y: 0.25, width: 0.3, height: 0.3), scale: 1))
                let planning: Pipeline.Planning = { TestGraphs.plan($0, $1) }
                assertMatches(try renderer.render(part, planning: planning).image, Pipeline.render(part, planning: planning).image, what + ", zoomed in")
            }
        }
        XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
    }

    /// Changing the branch or its amount doesn't denoise again.
    func testABranchWithAKeptPicture() throws {
        let source = GPUGraphTests.image(), context = RenderContext().with { $0.noise = DenoiseModule.estimate(source) }
        var graph = TestGraphs.graph([DenoiseModule()] + Self.tools)
        graph.branch([Self.blur], from: "denoise", after: "denoise", opacity: 0.5)
        let changes: [(inout EditGraph) -> Void] = [
            { _ in }, { $0.nodes["mix"]!.opacity = 0.8 }, { $0.nodes["mix0"]!.enabled = false }, { $0.nodes["mix"]!.settings = MixModule(.add).settings },
        ]
        for (i, change) in changes.enumerated() {
            change(&graph)
            let plan = TestGraphs.plan(graph, context), cpu = OutputEncoder.rgba8(Pipeline.render(source, plan: plan, context: context).image, space: .sRGB)
            let display = try renderer.renderDisplay(source, plan: plan, context: context, space: .sRGB, sourceKey: "photo")
            XCTAssertEqual(renderer.lastStats.reusedSource, i > 0)
            XCTAssertLessThanOrEqual(zip(display.rgba, cpu).filter { abs(Int($0) - Int($1)) > 1 }.count, 4, "\(i)")
        }
    }

    /// It holds one picture more, and a branch in it another one.
    func testABranchTakesOneMorePicture() throws {
        let source = GPUGraphTests.image(width: 640, height: 480), picture = 640 * 480 * 16, context = RenderContext()
        func buffers(_ graph: EditGraph) throws -> Int {
            renderer = GPURenderer(backend: backend)
            backend.made = []
            _ = try renderer.render(source, plan: TestGraphs.plan(graph, context), context: context)
            let count = backend.made.filter { $0 >= picture }.count
            backend.made = []
            _ = try renderer.render(source, plan: TestGraphs.plan(graph, context), context: context)
            XCTAssertEqual(backend.made.filter { $0 >= picture }, [])
            return count
        }
        var graph = TestGraphs.graph([TestGraphs.bright, SigmoidModule.smooth])
        XCTAssertEqual(try buffers(graph), 1)
        graph.branch([TestGraphs.bright, Self.blur], from: "exposure", after: "exposure", opacity: 0.5)
        XCTAssertEqual(try buffers(graph), 2)
        graph.branch([Self.blur], from: "exposure", after: "tone_mapping", as: "other")
        XCTAssertLessThanOrEqual(try buffers(graph), 3)
    }
}
