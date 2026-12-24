@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// An edit that branches, and Mix, which brings a branch back in. On the CPU; `GPUMixTests` holds
/// the GPU to it.
final class MixTests: XCTestCase {
    static let tones = SigmoidModule.smooth
    static let sharpen: SharpenModule = { var m = SharpenModule(); (m.radius, m.amount) = (3, 1.5); return m }()

    func render(_ graph: EditGraph, _ context: RenderContext = GraphRenderTests.context()) -> RenderResult {
        GraphRenderTests.render(graph, GraphRenderTests.source, context)
    }
    /// The photo after these tools, with no branches.
    func after(_ tools: any Tool...) -> ImageBuffer { render(TestGraphs.graph(tools)).image }

    // MARK: The mix

    func testNormalGoesFromThePictureToTheBranch() {
        var graph = TestGraphs.graph([TestGraphs.bright])
        graph.branch([Self.sharpen], from: "exposure", after: "exposure")
        let under = after(TestGraphs.bright), branch = after(TestGraphs.bright, Self.sharpen)
        XCTAssertGreaterThan(GraphRenderTests.difference(under, branch), 0.01)
        assertIdentical(render(graph).image, branch, "all of it")
        graph.nodes["mix"]!.opacity = 0
        assertIdentical(render(graph).image, under, "none of it")
        graph.nodes["mix"]!.opacity = 0.4
        let white = ImageBuffer(width: under.width, height: under.height, fill: SIMD4(repeating: 1))
        assertIdentical(render(graph).image, mixed(under, branch, white, 0.4), "some of it")
    }

    func testTheModes() throws {
        func rgb(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Float> { SIMD3(r, g, b) }
        let under: [SIMD3<Float>] = [rgb(0.5, 0.2, 0), rgb(3, 1, -0.1), rgb(1, 0.25, 0.8)]
        let over: [SIMD3<Float>] = [rgb(0.5, 0.5, 0.3), rgb(2, 0.5, 0.4), rgb(0, 0.5, 1.5)]
        let want: [MixModule.Mode: [SIMD3<Float>]] = [
            .normal: over,
            .add: [rgb(1, 0.7, 0.3), rgb(5, 1.5, 0.3), rgb(1, 0.75, 2.3)],
            .multiply: [rgb(0.25, 0.1, 0), rgb(6, 0.5, -0.04), rgb(0, 0.125, 1.2)],
            // What's over white, or under black, counts as white and black.
            .screen: [rgb(0.75, 0.6, 0.3), rgb(1, 1, 0.4), rgb(1, 0.625, 1)],
        ]
        XCTAssertEqual(want.count, MixModule.Mode.allCases.count)
        for (mode, colors) in want {
            var image = ImageBuffer(width: 3, height: 1), branch = image
            for x in 0..<3 { image.setRGB(x, 0, under[x]); branch.setRGB(x, 0, over[x]) }
            MixModule(mode).process(&image, over: branch)
            for x in 0..<3 { XCTAssertClose(image.rgb(x, 0), colors[x], tolerance: 1e-6, "\(mode) \(x)") }
            XCTAssertEqual(try MixModule(settings: MixModule(mode).settings).mode, mode)
        }
    }

    /// A branch of one tool is that tool with an opacity and a mask.
    func testOneToolInABranch() {
        for mask in [false, true] {
            var branched = TestGraphs.graph([FlipModule(), Self.tones]), alone = TestGraphs.graph([FlipModule(), TestGraphs.bright, Self.tones])
            branched.branch([TestGraphs.bright], from: "orientation", after: "orientation", opacity: 0.4)
            alone.nodes["exposure"]!.opacity = 0.4
            if mask {
                branched = TestGraphs.masking("mix", from: .photo, in: branched)
                alone = TestGraphs.masking("exposure", from: .photo, in: alone)
            }
            assertIdentical(render(branched).image, render(alone).image, "mask: \(mask)")
        }
    }

    /// A glow, from the picture before the last few tools, and another branch in it.
    func testBranchesInBranches() {
        var graph = TestGraphs.graph([TestGraphs.bright, Self.tones])
        graph.branch([Self.sharpen, Self.tones], from: "exposure", after: "tone_mapping", .screen, opacity: 0.3)
        let base = after(TestGraphs.bright, Self.tones), branch = after(TestGraphs.bright, Self.sharpen, Self.tones)
        func screen(_ a: ImageBuffer, _ b: ImageBuffer, _ opacity: Float) -> ImageBuffer {
            var full = a
            MixModule(.screen).process(&full, over: b)
            Pipeline.blendInPlace(&full, under: a, opacity: opacity)
            return full
        }
        XCTAssertEqual(render(graph).notes, [])
        assertIdentical(render(graph).image, screen(base, branch, 0.3))
        // In the branch: half of it without the sharpening.
        graph.nodes["inner"] = TestGraphs.node(MixModule())
        graph.nodes["inner"]!.opacity = 0.5
        graph.connect("mix0", "inner")
        graph.connect("exposure", "inner", Link.over)
        graph.connect("inner", "mix1")
        var inner = after(TestGraphs.bright)
        Pipeline.blendInPlace(&inner, under: after(TestGraphs.bright, Self.sharpen), opacity: 0.5)
        Self.tones.process(&inner, context: GraphRenderTests.context())
        XCTAssertEqual(render(graph).notes, [])
        assertIdentical(render(graph).image, screen(base, inner, 0.3))
    }

    func testABranchWithNothingInItIsThePicture() {
        let under = after(TestGraphs.bright)
        for (mode, factor) in [(.normal, 1), (.add, 2)] as [(MixModule.Mode, Float)] {
            var graph = TestGraphs.graph([TestGraphs.bright])
            graph.branch([], from: "exposure", after: "exposure", mode)
            var want = under
            want.mapRGB { $0 * factor }
            assertIdentical(render(graph).image, want, "\(mode)")
        }
    }

    func testAMixThatsOffOrHasNoBranchPassesItsPictureOn() {
        let without = render(TestGraphs.graph([TestGraphs.bright, Self.tones]))
        func check(_ what: String, _ change: (inout EditGraph) -> Void) {
            var graph = TestGraphs.graph([TestGraphs.bright, Self.tones])
            graph.branch([Self.sharpen], from: .photo, after: "exposure", .add)
            change(&graph)
            let result = render(graph)
            assertIdentical(result.image, without.image, what)
            XCTAssertEqual(result.notes, without.notes, what)
        }
        check("off") { $0.nodes["mix"]!.enabled = false }
        check("deleted") { $0.delete("mix") }
        check("no branch") { $0.links.remove(Link(from: "mix0", to: "mix", input: Link.over)) }
    }

    /// A gray photo with a branch that has color is in color from there on.
    func testGrayAndColor() {
        let context = GraphRenderTests.context().with { $0.isGray = true }
        var tint = ColorBalanceRGBModule()
        (tint.global.chroma, tint.global.hue) = (0.4, 250)
        let cool = ColorCalibrationModule.whiteBalance(kelvin: 3000)
        var graph = TestGraphs.graph([TestGraphs.bright, cool])
        XCTAssertEqual(TestGraphs.plan(graph, context).steps.map(\.node), ["exposure"], "there's nothing for White Balance to do")
        graph.branch([tint], from: "exposure", after: "exposure")
        XCTAssertEqual(TestGraphs.plan(graph, context).steps.last?.node, "color_calibration")
        XCTAssertEqual(graph.check(photo: PictureType(.gray(.scene))).types[.output]?.pixels, .color(.scene))
        // The other way around, and gray with gray.
        graph.connect("mix0", "mix")
        graph.connect("exposure", "mix", Link.over)
        XCTAssertEqual(graph.check(photo: PictureType(.gray(.scene))).types[.output]?.pixels, .color(.scene))
        graph.nodes["mix0"]!.enabled = false
        XCTAssertEqual(graph.check(photo: PictureType(.gray(.scene))).types[.output]?.pixels, .gray(.scene))
    }

    /// Two noises are mixed, so Denoise can't know the strength.
    func testTheNoiseIsLost() {
        var graph = TestGraphs.graph([TestGraphs.bright])
        graph.branch([Self.sharpen], from: "exposure", after: "exposure", opacity: 0.5)
        XCTAssertEqual(graph.check().types["mix"]?.noise, .unknown)
        graph.nodes["mix"]!.enabled = false
        XCTAssertEqual(graph.check().types["mix"]?.noise, graph.check().types["exposure"]?.noise)
    }

    // MARK: What doesn't fit

    /// It's rendered without the branch, and the notes say why.
    func testBranchesThatDontFitAreLeftOut() {
        let crop = GraphRenderTests.edited(CropModule.self)
        func check(_ tools: [any Tool], _ branch: [any Tool], from start: NodeID, after under: NodeID, _ mode: MixModule.Mode = .normal,
                   problem kind: GraphProblem.Kind, _ detail: String, line: UInt = #line) {
            var graph = TestGraphs.graph(tools)
            let without = render(graph)
            graph.branch(branch, from: start, after: under, mode, opacity: 0.5)
            XCTAssertEqual(graph.check().problems.filter { $0.node == "mix" }.map(\.kind), [kind], line: line)
            let result = render(graph)
            assertIdentical(result.image, without.image, line: line)
            XCTAssertEqual(result.notes, without.notes + [RenderNote(instance: ModuleInstanceID(operation: "mix"), kind: .moduleMissing, detail: detail)], line: line)
        }
        check([TestGraphs.bright, crop], [Self.sharpen], from: "exposure", after: "crop", problem: .branchInAnotherFrame(["crop"]),
              "only one of the branch and the picture under it goes through Crop; left out")
        check([TestGraphs.bright], [crop, FlipModule(orientation: 5)], from: .photo, after: "exposure", problem: .branchInAnotherFrame(["mix0", "mix1"]),
              "only one of the branch and the picture under it goes through Crop, Orientation; left out")
        // The same crop, but not the same node.
        check([crop], [crop], from: .photo, after: "crop", problem: .branchInAnotherFrame(["mix0", "crop"]),
              "only one of the branch and the picture under it goes through Crop, Crop; left out")
        check([TestGraphs.bright, Self.tones], [Self.sharpen], from: "exposure", after: "tone_mapping", problem: .branchInOtherLight,
              "only one of the branch and the picture under it is after Tone Mapping; left out")
        check([TestGraphs.bright, Self.tones], [Self.sharpen], from: "exposure", after: "exposure", .screen, problem: .modeNeedsDisplay,
              "Screen only works after Tone Mapping; left out")
    }

    /// A developed photo's light is a display's from the start.
    func testScreenOnADevelopedPhoto() {
        var graph = TestGraphs.graph([TestGraphs.bright])
        graph.branch([Self.sharpen], from: .photo, after: .photo, .screen)
        let result = render(graph, GraphRenderTests.context(isRaw: false))
        XCTAssertEqual(result.notes, [])
        XCTAssertEqual(graph.check(photo: PictureType(.color(.display))).types["mix"]?.pixels, .color(.display))
    }

    /// A branch from a mask is the picture the mask was made from, as for any other tool.
    func testAMaskAsABranch() {
        var graph = TestGraphs.graph([TestGraphs.bright])
        graph.branch([BrightnessMask()], from: .photo, after: "exposure", .add)
        var want = after(TestGraphs.bright)
        MixModule(.add).process(&want, over: GraphRenderTests.source)
        assertIdentical(render(graph).image, want)
        XCTAssertEqual(graph.check(tools: TestGraphs.types).problems.map(\.kind), [.maskForPicture])
    }

    func testAMixWhoseMaskCantBeUsedDoesntRun() {
        var graph = TestGraphs.graph([TestGraphs.bright])
        graph.branch([Self.sharpen], from: "exposure", after: "exposure")
        graph.connect("exposure", "mix", Link.mask)
        assertIdentical(render(graph).image, after(TestGraphs.bright))
    }

    /// Linked in a circle, one link goes, and there's a picture.
    func testABranchThatLeadsBackToItself() {
        var graph = TestGraphs.graph([TestGraphs.bright, Self.tones])
        graph.branch([Self.sharpen], from: "tone_mapping", after: "exposure")
        XCTAssertFalse(render(graph).image.pixels.contains { !$0.isFinite }, "before it's resolved")
        let newest = Link(from: "mix0", to: "mix", input: Link.over)
        let (resolved, dropped) = graph.resolved(GraphClocks(links: [newest: HLC(millis: 1, device: "a")]))
        XCTAssertEqual(dropped, [DroppedLink(link: newest, instead: nil)])
        assertIdentical(render(resolved).image, after(TestGraphs.bright, Self.tones))
    }

    // MARK: Zoomed in

    /// With filters in the branch, before and after the geometry, and branches on both sides of it.
    func testAPieceIsTheWholes() throws {
        let start: [any Tool] = [TestGraphs.turned, FlipModule(), TestGraphs.bright, GraphRenderTests.edited(CropModule.self), Self.sharpen, Self.tones]
        for denoises in [false, true] {
            let base = TestGraphs.graph(start + (denoises ? [DenoiseModule()] : [])), first: NodeID = denoises ? "denoise" : .photo
            for (name, from, under) in [("before the geometry", first, first), ("around Denoise", .photo, first), ("after it", "exposure", "exposure"),
                                        ("after Crop", "crop", "sharpening"), ("across the crop", "exposure", "crop")] as [(String, NodeID, NodeID)] {
                var graph = base
                graph.branch([TestGraphs.bright, Self.sharpen], from: from, after: under, opacity: 0.6)
                try assertRegionMatches(graph, tolerance: 2e-3, "\(name), Denoise: \(denoises)")
                try assertRegionMatches(TestGraphs.masking("mix", from: .photo, in: graph), tolerance: 2e-3, "\(name), with a mask, Denoise: \(denoises)")
            }
        }
        // Without geometry it's the same to the last bit but rounding.
        var graph = TestGraphs.graph([TestGraphs.bright, Self.sharpen])
        graph.branch([Self.sharpen, Self.sharpen], from: "exposure", after: "sharpening", .add, opacity: 0.6)
        try assertRegionMatches(graph, tolerance: 1e-5, "standing")
    }

    /// The most that any way to the output needs, not all of it.
    func testMarginsFollowTheWidestBranch() {
        func margins(_ graph: EditGraph) -> [Int] {
            let context = GraphRenderTests.context()
            return RegionRender.frames(sourceWidth: 600, sourceHeight: 400, plan: TestGraphs.plan(graph, context), context: context).map(\.reach)
        }
        let one = Self.sharpen.reach(longEdge: 600)
        for warps in [[], [TestGraphs.turned]] as [[any Tool]] {
            for (count, want) in [(0, 2 * one), (1, 2 * one), (3, 4 * one)] {
                var graph = TestGraphs.graph(warps + [TestGraphs.bright, Self.sharpen, Self.tones])
                graph.nodes["second"] = TestGraphs.node(Self.sharpen)
                graph.rewire(warps.map { NodeID(type(of: $0).tool) } + ["exposure", "sharpening", "tone_mapping", "second"])
                graph.branch(Array(repeating: Self.sharpen, count: count), from: "exposure", after: "sharpening")
                XCTAssertEqual(margins(graph), warps.isEmpty ? [want] : [0, want], "\(count) in the branch")
            }
        }
        var graph = TestGraphs.graph([TestGraphs.turned, Self.sharpen])
        graph.branch([Self.sharpen], from: .photo, after: .photo)
        XCTAssertEqual(margins(graph), [one, one])
    }

    // MARK: The picture the GPU keeps

    /// What Denoise makes, also in a branch, and the photo if something else takes it.
    func testDenoiseInABranchIsKept() {
        func kept(_ graph: EditGraph) -> Set<NodeID> { Set(TestGraphs.plan(graph, GraphRenderTests.context()).kept(photo: 1).keys) }
        var graph = TestGraphs.graph([DenoiseModule(), TestGraphs.turned, TestGraphs.bright])
        graph.branch([Self.sharpen], from: "exposure", after: "exposure")
        XCTAssertEqual(kept(graph), ["denoise"])
        graph.branch([DenoiseModule(), TestGraphs.bright], from: .photo, after: "denoise", as: "other")
        XCTAssertEqual(kept(graph), ["denoise", "other0"])
        graph.nodes["denoise"]!.enabled = false
        XCTAssertEqual(kept(graph), ["other0", .photo])
        graph.nodes["other0"]!.enabled = false
        XCTAssertEqual(kept(graph), [.photo])
    }

    // MARK: Editing

    /// A tool in a branch is one of the edit's, though it isn't on the path.
    func testToolsInABranchAreOn() {
        var graph = TestGraphs.graph([TestGraphs.bright])
        graph.branch([Self.sharpen], from: "exposure", after: "exposure")
        XCTAssertTrue(graph.isEnabled("mix"))
        XCTAssertTrue(graph.isEnabled("mix0"))
        graph.setEnabled(false, "mix0")
        XCTAssertFalse(graph.isEnabled("mix0"))
        let links = graph.links
        graph.update(SharpenModule(), of: "mix0")
        XCTAssertTrue(graph.isEnabled("mix0"))
        XCTAssertEqual(graph.links, links)
        graph.links.remove(Link(from: "mix0", to: "mix", input: Link.over))
        XCTAssertFalse(graph.isEnabled("mix0"), "it leads nowhere")
    }

    func testPastingLeavesBranchesOut() {
        var source = TestGraphs.graph([TestGraphs.bright, Self.tones])
        source.branch([Self.sharpen], from: "exposure", after: "exposure", .add)
        var graph = TestGraphs.graph([Self.sharpen])
        graph.paste(source)
        XCTAssertEqual(Set(graph.nodes.keys), ["sharpening", "exposure", "tone_mapping"])
        XCTAssertEqual(graph.links, EditGraph().links)
    }

    // MARK: Two devices

    /// One adds a tool to the branch where the other does: both are kept, as on the path.
    func testTwoToolsAtTheEndOfABranch() {
        var start = TestGraphs.graph([TestGraphs.bright])
        start.branch([TestGraphs.bright], from: "exposure", after: "exposure")
        func adding(_ id: NodeID, _ tool: any Tool) -> EditGraph {
            var graph = start
            graph.nodes[id] = TestGraphs.node(tool)
            graph.connect("mix0", id)
            graph.connect(id, "mix", Link.over)
            return graph
        }
        let a = adding("a", Self.sharpen), b = adding("b", Self.tones)
        var both = start
        both.nodes.merge(a.nodes.merging(b.nodes) { x, _ in x }) { x, _ in x }
        both.links = a.links.union(b.links).subtracting([Link(from: "mix0", to: "mix", input: Link.over)])
        let (graph, dropped) = both.resolved()
        XCTAssertEqual(dropped, [])
        XCTAssertEqual(graph.links.filter { $0.to == "mix" && $0.input == Link.over }, [Link(from: "b", to: "mix", input: Link.over)])
        XCTAssertTrue(graph.links.isSuperset(of: [Link(from: "mix0", to: "a"), Link(from: "a", to: "b")]))
        XCTAssertEqual(graph.path(), start.path())
        XCTAssertEqual(graph.resolved().graph, graph)
    }

    /// Saved and synced, with a change to the branch on one device and to the amount on the other.
    func testABranchOnTwoDevices() async throws {
        let dir = try temporaryDirectory(self), photo = EditStorageTests.photo, server = InMemorySyncServer()
        func device(_ name: String) throws -> LightmillStore {
            let store = try LightmillStore(path: dir.appendingPathComponent(name + ".db").path, device: name)
            try store.addPhoto(photo, addedTime: Date(timeIntervalSince1970: 1))
            return store
        }
        let a = try device("a"), b = try device("b")
        try a.edit(photo.id) { $0.branch([Self.sharpen], from: "exposure", after: "exposure", .add, opacity: 0.3) }
        for store in [a, b] { try await store.sync(with: server) }
        XCTAssertEqual(try b.graph(for: photo.id), try a.graph(for: photo.id))
        try a.edit(photo.id) { $0.update(SharpenModule(), of: "mix0") }
        try b.edit(photo.id) { $0.nodes["mix"]!.opacity = 0.7 }
        for store in [a, b, a] { try await store.sync(with: server) }
        let graph = try a.graph(for: photo.id)
        XCTAssertEqual(try b.graph(for: photo.id), graph)
        XCTAssertEqual(graph.settings(SharpenModule.self, of: "mix0"), SharpenModule())
        XCTAssertEqual(graph.nodes["mix"]?.opacity, 0.7)
        XCTAssertEqual(try JSONDecoder().decode(EditGraph.self, from: graph.json()), graph)
    }

    /// What alpha 5 and 6 do with such an edit: they don't know Mix, nor what `over` is for.
    func testALightmillWithoutMixShowsTheEditWithoutItsBranch() {
        let context = GraphRenderTests.context(), start = TestGraphs.graph([TestGraphs.bright, Self.tones])
        var graph = start
        graph.branch([Self.sharpen], from: .photo, after: "exposure", .add)
        let plan = PipelinePlan(graph, sceneReferred: true, camera: nil, types: ToolType.standard.filter { $0.key != .mix }) { $0 == .mix ? nil : ModuleRegistry.tool(for: $0) }
        assertIdentical(Pipeline.render(GraphRenderTests.source, plan: plan, context: context).image, render(start).image)
    }

    // MARK: For darktable

    /// It's written as that tool would be by itself, with the same opacity and mask.
    func testOneToolMixedInIsThatToolInDarktable() {
        var graph = TestGraphs.graph([TestGraphs.bright, Self.tones]), alone = TestGraphs.graph([TestGraphs.bright, Self.sharpen, Self.tones])
        graph.branch([Self.sharpen], from: "exposure", after: "exposure")
        func written(_ graph: EditGraph) -> (item: HistoryItem?, notes: [String]) {
            let (history, notes) = graph.forDarktable()
            XCTAssertEqual(history.items.filter { $0.operation != "sharpen" }.map(\.operation), ["exposure", "sigmoid"])
            var item = history.items.first { $0.operation == "sharpen" }
            item?.multiPriority = 0
            return (item, notes.map(\.detail))
        }
        XCTAssertEqual(written(graph).notes, [])
        // Read back, it's the same picture.
        let read = EditGraph(darktable: graph.forDarktable().history, isRaw: true)
        XCTAssertLessThan(GraphRenderTests.difference(render(read).image, render(graph).image), 1e-5)
        func check(_ graph: EditGraph, _ alone: EditGraph, enabled: Bool) {
            XCTAssertEqual(written(graph).item, written(alone).item)
            XCTAssertEqual(written(graph).item?.enabled, enabled)
            XCTAssertEqual(written(graph).notes, written(alone).notes)
        }
        check(graph, alone, enabled: true)
        (graph.nodes["mix"]!.opacity, graph.nodes["mix0"]!.opacity) = (0.5, 0.5)
        alone.nodes["sharpening"]!.opacity = 0.25
        check(graph, alone, enabled: true)
        check(TestGraphs.masking("mix", from: .photo, in: graph), TestGraphs.masking("sharpening", from: .photo, in: alone), enabled: false)

        func leftOut(_ what: String, _ change: (inout EditGraph) -> Void) {
            var graph = graph
            change(&graph)
            let (item, notes) = written(graph)
            XCTAssertNil(item, what)
            XCTAssertEqual(notes, ["darktable has no branches; left out"], what)
        }
        leftOut("another mode") { $0.nodes["mix"]!.settings = MixModule(.multiply).settings }
        leftOut("two tools") {
            $0.nodes["more"] = TestGraphs.node(TestGraphs.bright)
            $0.connect("exposure", "more")
            $0.connect("more", "mix0")
        }
        leftOut("another picture") { $0.connect(.photo, "mix0") }
        graph.nodes["mix"]!.enabled = false
        XCTAssertNil(written(graph).item)
        XCTAssertEqual(written(graph).notes, [])
    }
}
