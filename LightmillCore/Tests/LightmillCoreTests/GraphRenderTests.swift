@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// The CPU rendering a graph: as before the graph for an edit without masks, and with them.
final class GraphRenderTests: XCTestCase {
    override func setUpWithError() throws {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
    }
    override func tearDown() { LensProfiles.shared.database = nil }

    // MARK: As before

    /// How many edits had a Denoise after another tool, which was wrong before (#161). They're
    /// compared without it.
    var late = 0

    func assertSamePlan(_ given: EditHistory, _ context: RenderContext, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let without = given.withoutLateDenoise(isRaw: context.sceneReferred), history = without ?? given
        if without != nil { late += 1 }
        let plan = Pipeline.plan(EditGraph(darktable: history, isRaw: context.sceneReferred), sceneReferred: context.sceneReferred, camera: context.camera)
        let before = FrozenPipeline.plan(history, sceneReferred: context.sceneReferred, camera: context.camera)
        XCTAssertEqual(plan.notes, before.notes, what, file: file, line: line)
        XCTAssertEqual(plan.steps.map(\.instance), before.steps.map(\.instance), what, file: file, line: line)
        XCTAssertEqual(plan.steps.map(\.opacity), before.steps.map(\.opacity), what, file: file, line: line)
        XCTAssertEqual(plan.steps.map { "\(type(of: $0.module))" }, before.steps.map { "\(type(of: $0.module))" }, what, file: file, line: line)
        for (step, want) in zip(plan.steps, before.steps) {
            func settings(_ module: any EditModule) -> [ToolSettings] {
                (module as? WarpChain)?.parts.map { switch $0.warp { case .rotatePerspective(let m): m.settings; case .lens(let m, _): m.settings } }
                    ?? (module as? any Tool).map { [$0.settings] } ?? []
            }
            XCTAssertFalse(settings(step.module).isEmpty, what, file: file, line: line)
            XCTAssertEqual(settings(step.module), settings(want.module), "\(what), \(step.instance)", file: file, line: line)
        }
        XCTAssertEqual(plan.measuresNoise, before.measuresNoise, what, file: file, line: line)
        XCTAssertEqual(plan.path.map(\.node), plan.steps.map(\.node), what, file: file, line: line)
    }

    func assertAsBefore(_ history: EditHistory, _ context: RenderContext, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        assertSamePlan(history, context, what, file: file, line: line)
        let history = history.withoutLateDenoise(isRaw: context.sceneReferred) ?? history
        assertIdentical(Pipeline.render(Self.source, graph: EditGraph(darktable: history, isRaw: context.sceneReferred), context: context).image,
                        FrozenPipeline.render(Self.source, history: history, context: context).image, what, file: file, line: line)
    }

    static let source = sampleImage(width: 40, height: 28)
    /// A raw, or another photo, with everything a tool can take from it.
    static func context(isRaw: Bool = true) -> RenderContext { ToolFormatTests.context.with { $0.sceneReferred = isRaw } }

    func testEveryKindOfEditRendersAsBefore() {
        for (name, history) in DarktableGraphTests.histories {
            for isRaw in [true, false] { assertAsBefore(history, Self.context(isRaw: isRaw), "\(name), raw: \(isRaw)") }
        }
    }

    func testAnyEditRendersAsBefore() {
        var random = SeededRandom(130)
        for trial in 0..<1000 {
            var context = Self.context(isRaw: trial % 4 != 0)
            if trial % 3 == 0 { context.camera = nil }
            if trial % 5 == 0 { context.noise = nil }
            assertAsBefore(DarktableGraphTests.history(&random), context, "trial \(trial)")
        }
        XCTAssertLessThan(late, 100)
    }

    /// Plans are kept for the next time, unless what they depend on has changed: the lens
    /// profiles are downloaded, or it's another photo.
    func testPlansFollowTheLensProfilesAndThePhoto() {
        var lens = Self.edited(LensModule.self)
        (lens.camera, lens.lens, lens.hasBeenSet) = ("", "", false)
        let history = EditHistory(items: [lens.historyItem()]), camera = Self.context().camera, profiles = LensProfiles.shared.database
        func check(_ camera: CameraInfo?) -> [RenderNote] {
            let plan = Pipeline.plan(EditGraph(darktable: history, isRaw: false), sceneReferred: false, camera: camera)
            XCTAssertEqual(plan.notes, FrozenPipeline.plan(history, sceneReferred: false, camera: camera).notes)
            return plan.notes
        }
        let found = check(camera)
        LensProfiles.shared.database = nil
        XCTAssertNotEqual(check(camera), found)
        LensProfiles.shared.database = profiles
        XCTAssertEqual(check(camera), found)
        XCTAssertNotEqual(check(nil), found)
    }

    /// The one difference: a number that isn't one was rendered, and made the photo black or
    /// worse. Now the module is skipped, and the notes say so.
    func testSettingsThatArentNumbersAreSkipped() {
        var dark = ExposureModule()
        dark.exposure = .nan
        let history = EditHistory(items: [dark.historyItem(), DarktableGraphTests.toneItem])
        XCTAssertEqual(FrozenPipeline.plan(history).steps.map(\.instance.operation), ["exposure", "sigmoid"])
        let plan = Pipeline.plan(EditGraph(darktable: history, isRaw: true))
        XCTAssertEqual(plan.steps.map(\.instance.operation), ["sigmoid"])
        XCTAssertEqual(plan.notes.map(\.kind), [.unreadable])
    }

    // MARK: Masks

    static func render(_ graph: EditGraph, _ source: ImageBuffer = source, _ context: RenderContext = context()) -> RenderResult {
        Pipeline.render(source, plan: TestGraphs.plan(graph, context), context: context)
    }

    static func edited<T: Tool>(_ type: T.Type) -> T { ToolFormatTests.edited.compactMap { $0 as? T }.first! }
    func run(_ tools: [any Tool], on image: ImageBuffer) -> ImageBuffer {
        tools.reduce(into: image) { $1.process(&$0, context: Self.context()) }
    }

    func testAMaskedExposureBeforeCrop() {
        var graph = TestGraphs.masking("exposure", from: "orientation", in: TestGraphs.graph([FlipModule(), TestGraphs.bright, Self.edited(CropModule.self), SigmoidModule.smooth]))
        for opacity in [1, 0.4] as [Float] {
            graph.nodes["exposure"]!.opacity = opacity
            let before = run([FlipModule()], on: Self.source)
            let want = mixed(before, run([TestGraphs.bright], on: before), run([BrightnessMask()], on: before), opacity)
            let result = Self.render(graph)
            assertIdentical(result.image, run([Self.edited(CropModule.self), SigmoidModule.smooth], on: want), "opacity \(opacity)")
            XCTAssertEqual(result.notes, [])
        }
    }

    /// Exposure after Crop, with a mask made before it: the mask is cropped too.
    func testAMaskedExposureAfterCrop() {
        let crop = Self.edited(CropModule.self)
        var graph = TestGraphs.graph([FlipModule(), TestGraphs.bright, crop, SigmoidModule.smooth])
        graph.rewire(["orientation", "crop", "exposure", "tone_mapping"])
        graph = TestGraphs.masking("exposure", from: "orientation", in: graph)
        let turned = run([FlipModule()], on: Self.source), before = run([crop], on: turned)
        let want = mixed(before, run([TestGraphs.bright], on: before), run([BrightnessMask(), crop], on: turned))
        assertIdentical(Self.render(graph).image, run([SigmoidModule.smooth], on: want))
        // Made from the photo itself, it's turned and cropped.
        graph.connect(.photo, "mask")
        let mask = run([BrightnessMask(), FlipModule(), crop], on: Self.source)
        assertIdentical(Self.render(graph).image, run([SigmoidModule.smooth], on: mixed(before, run([TestGraphs.bright], on: before), mask)))
    }

    /// A mask made on the photo as decoded, and one made on the picture where it's used, are
    /// the same after straightening and lens correction.
    func testAMaskFollowsAStraightenedPhoto() {
        let source = Self.smooth(width: 240, height: 160)
        var lens = Self.edited(LensModule.self)
        lens.corrections = 5 // Vignetting would change how bright the picture is.
        for tools in [[TestGraphs.turned], [lens], [lens, TestGraphs.turned]] as [[any Tool]] {
            let graph = TestGraphs.graph(tools + [FlipModule(), TestGraphs.bright])
            let early = Self.render(TestGraphs.masking("exposure", from: .photo, in: graph), source).image
            let late = Self.render(TestGraphs.masking("exposure", from: "orientation", in: graph), source).image
            let unmasked = Self.render(graph, source).image
            XCTAssertLessThan(Self.difference(early, late), 0.02, "\(tools.count)")
            XCTAssertGreaterThan(Self.difference(unmasked, late), 0.1)
        }
    }

    /// Without edges, where making a mask and then moving it isn't quite the same as the reverse.
    static func smooth(width: Int, height: Int) -> ImageBuffer {
        var image = ImageBuffer(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let light = 0.3 + 0.25 * sinf(Float(x) * 0.09) * cosf(Float(y) * 0.07)
                image.setRGB(x, y, SIMD3(light * 1.1, light, light * 0.8))
            }
        }
        return image
    }

    /// The largest difference between two pictures, but for a border.
    static func difference(_ a: ImageBuffer, _ b: ImageBuffer, border: Int = 4) -> Float {
        guard a.width == b.width, a.height == b.height else { return .infinity }
        var worst: Float = 0
        for y in border..<a.height - border {
            for x in border..<a.width - border {
                let d = a.rgb(x, y) - b.rgb(x, y)
                worst = max(worst, d.max(), -d.min())
            }
        }
        return worst
    }

    /// Straightened once, however many masks look in between: the picture's warps are still one
    /// step, and its pixels the same as without them.
    func testAMaskBetweenTwoWarps() {
        let lens = Self.edited(LensModule.self)
        let graph = TestGraphs.graph([lens, TestGraphs.turned, TestGraphs.bright])
        let masked = TestGraphs.masking("exposure", from: "lens_correction", in: graph)
        let plan = TestGraphs.plan(masked, Self.context())
        XCTAssertEqual(plan.path.map(\.node), ["rotate_perspective", "exposure"])
        XCTAssertEqual((plan.path[0].module as? WarpChain)?.parts.map(\.node), ["lens_correction", "rotate_perspective"])
        XCTAssertEqual(Set(plan.steps.map(\.node)), ["lens_correction", "rotate_perspective", "mask", "exposure"])
        XCTAssertEqual(plan.steps.last?.mask?.apply, ["rotate_perspective"])
        var off = masked
        off.nodes["exposure"]!.opacity = 0
        assertIdentical(Self.render(off).image, Self.render(TestGraphs.graph([lens, TestGraphs.turned])).image)
    }

    /// A mask from a branch that was cropped and turned its own way: that's undone, and there's
    /// no mask outside of what it saw.
    func testAMaskFromAnotherFrameIsUndone() throws {
        let crop = Self.edited(CropModule.self)
        for tool in [crop, TestGraphs.turned, FlipModule(orientation: 5), Self.edited(LensModule.self)] as [any Tool] {
            var graph = TestGraphs.graph([TestGraphs.bright])
            graph.nodes["other"] = TestGraphs.node(tool)
            graph.connect(.photo, "other")
            graph = TestGraphs.masking("exposure", from: "other", in: graph)
            let plan = TestGraphs.plan(graph, Self.context())
            XCTAssertEqual(plan.steps.last?.mask?.undo, ["other"])
            // White where the mask has been, and black outside.
            let size = try XCTUnwrap(plan.geometry["other"]?.geometry(inputWidth: 40, inputHeight: 28, context: Self.context()))
            let (w, h) = size.outputSize ?? (40, 28)
            let white = ImageBuffer(width: w, height: h, fill: SIMD4(repeating: 1))
            let moved = plan.moved(white, plan.steps.last!.mask!, photo: (40, 28), context: Self.context())
            XCTAssertEqual([moved.width, moved.height], [40, 28])
            for y in 0..<28 {
                for x in 0..<40 {
                    let p = size.output((Double(x), Double(y)))
                    let edge = ImageBuffer.warpEdge
                    let isInside = p.x > -edge && p.y > -edge && p.x < Double(w - 1) + edge && p.y < Double(h - 1) + edge
                    XCTAssertEqual(moved.rgb(x, y).x, isInside ? 1 : 0, "\(type(of: tool)) \(x) \(y)")
                    if isInside {
                        let back = size.input(p)
                        XCTAssertEqual(back.x, Double(x), accuracy: 1e-3)
                        XCTAssertEqual(back.y, Double(y), accuracy: 1e-3)
                    }
                }
            }
        }
        // Undone and applied: a crop on each side.
        var graph = TestGraphs.graph([TestGraphs.bright, crop])
        graph.rewire(["crop", "exposure"])
        graph.nodes["other"] = TestGraphs.node(FlipModule(orientation: 3))
        graph.connect(.photo, "other")
        graph = TestGraphs.masking("exposure", from: "other", in: graph)
        let before = run([crop], on: Self.source)
        assertIdentical(Self.render(graph).image, mixed(before, run([TestGraphs.bright], on: before), run([BrightnessMask(), crop], on: Self.source)))
    }

    func testMasksMadeFromMasks() {
        var graph = TestGraphs.masking("exposure", from: .photo, in: TestGraphs.graph([TestGraphs.bright]))
        graph.nodes["inverse"] = TestGraphs.node(InverseMask())
        graph.connect("mask", "inverse", Link.mask)
        graph.connect("inverse", "exposure", Link.mask)
        let after = run([TestGraphs.bright], on: Self.source), mask = run([BrightnessMask()], on: Self.source)
        assertIdentical(Self.render(graph).image, mixed(Self.source, after, run([InverseMask()], on: mask)))

        // Less of the mask, by its opacity and through another mask, and nothing of the picture.
        graph = TestGraphs.masking("exposure", from: .photo, in: TestGraphs.graph([TestGraphs.bright]))
        graph.nodes["mask"]!.opacity = 0.5
        var half = mask
        for i in stride(from: 0, to: half.pixels.count, by: 4) { half.pixels[i] *= 0.5 }
        assertIdentical(Self.render(graph).image, mixed(Self.source, after, half))
        graph.nodes["within"] = TestGraphs.node(BrightnessMask(threshold: 1))
        graph.connect(.photo, "within")
        graph.connect("within", "mask", Link.mask)
        let within = run([BrightnessMask(threshold: 1)], on: Self.source)
        for i in stride(from: 0, to: half.pixels.count, by: 4) { half.pixels[i] = mask.pixels[i] * within.pixels[i] * 0.5 }
        assertIdentical(Self.render(graph).image, mixed(Self.source, after, half))
    }

    // MARK: Graphs with problems

    /// The notes say so, unless someone switched the mask off.
    func testAToolWhoseMaskCantBeUsedDoesntRun() {
        let without = Self.render(TestGraphs.graph([SigmoidModule.smooth])).image
        let graph = TestGraphs.masking("exposure", from: "orientation", in: TestGraphs.graph([TestGraphs.bright, SigmoidModule.smooth]))
        func check(_ what: String, notes: Int = 1, _ change: (inout EditGraph) -> Void) {
            var graph = graph
            change(&graph)
            let result = Self.render(graph)
            assertIdentical(result.image, without, what)
            let note = RenderNote(instance: ModuleInstanceID(operation: "exposure"), kind: .moduleMissing, detail: "its mask can't be used; skipped")
            XCTAssertEqual(result.notes, Array(repeating: note, count: notes), what)
        }
        check("off", notes: 0) { $0.nodes["mask"]!.enabled = false }
        check("deleted", notes: 0) { $0.delete("mask") }
        check("unreadable") { $0.nodes["mask"]!.settings.values["threshold"] = nil }
        check("a tool from the future") { $0.nodes["mask"]!.tool = ToolID(rawValue: "sky") }
        check("a node that hasn't arrived") { $0.nodes["mask"] = nil }
        check("a picture") { $0.connect("orientation", "exposure", Link.mask) }
        check("a mask through one that's off", notes: 0) {
            $0.nodes["mask"]!.enabled = false
            $0.nodes["inverse"] = TestGraphs.node(InverseMask())
            $0.connect("mask", "inverse", Link.mask)
            $0.connect("inverse", "exposure", Link.mask)
        }
        // A tool that moves pixels can't be mixed with what was there before.
        let turned = TestGraphs.masking("rotate_perspective", from: .photo, in: TestGraphs.graph([TestGraphs.turned, SigmoidModule.smooth]))
        assertIdentical(Self.render(turned).image, without)
        // One that isn't connected isn't said anything about.
        var loose = TestGraphs.graph([SigmoidModule.smooth])
        loose.nodes["loose"] = TestGraphs.node(TestGraphs.bright)
        loose.connect(.photo, "loose", Link.mask)
        XCTAssertEqual(Self.render(loose).notes, [])
    }

    func testAMaskWhereAPictureBelongsIsThePictureItWasMadeFrom() {
        let want = Self.render(TestGraphs.graph([TestGraphs.bright, SigmoidModule.smooth])).image
        var graph = TestGraphs.graph([TestGraphs.bright, SigmoidModule.smooth])
        graph.nodes["mask"] = TestGraphs.node(BrightnessMask())
        graph.connect("exposure", "mask")
        graph.connect("mask", "tone_equalizer")
        assertIdentical(Self.render(graph).image, want)
        graph.connect("mask", .output)
        assertIdentical(Self.render(graph).image, run([TestGraphs.bright], on: Self.source))
        // Only a mask, and no picture.
        graph = TestGraphs.masking("exposure", from: .photo, in: TestGraphs.graph([TestGraphs.bright]))
        let masked = Self.render(graph).image
        graph.links = graph.links.filter { !($0.to == "exposure" && $0.input == Link.image) }
        assertIdentical(Self.render(graph).image, masked)
        // Nothing at all.
        graph.links = graph.links.filter { $0.to != "exposure" }
        assertIdentical(Self.render(graph).image, run([TestGraphs.bright], on: Self.source))
        graph.links = []
        assertIdentical(Self.render(graph).image, Self.source)
    }

    /// Whatever a graph links to what, in cycles too, there's a picture.
    func testAnyGraphRenders() {
        var random = SeededRandom(132), masked = 0, branched = 0
        let source = sampleImage(width: 12, height: 9)
        let tools: [any Tool] = [TestGraphs.bright, Self.edited(CropModule.self), TestGraphs.turned, FlipModule(orientation: 5), Self.edited(LensModule.self),
                                 BrightnessMask(), BrightnessMask(), InverseMask(), LinearGradientModule(), RadialGradientModule(), SigmoidModule.smooth, SharpenModule(), MixModule(), MixModule(.add), MixModule(.screen)]
        for _ in 0..<3000 {
            let graph = TestGraphs.random(tools, &random)
            let plan = TestGraphs.plan(graph, Self.context()), image = Pipeline.render(source, plan: plan, context: Self.context()).image
            if plan.steps.contains(where: { $0.mask != nil }) { masked += 1 }
            if plan.steps.contains(where: { $0.over != nil && $0.over != $0.image }) { branched += 1 }
            XCTAssertFalse(image.pixels.contains { !$0.isFinite }, "\(graph.links.sorted())")
        }
        XCTAssertGreaterThan(masked, 100)
        XCTAssertGreaterThan(branched, 40)
    }

    // MARK: Keys

    /// The nodes whose results have another key than in the first graph.
    private func changed(_ before: EditGraph, _ after: EditGraph) -> Set<NodeID> {
        let a = TestGraphs.plan(before, Self.context()).keys(photo: 1), b = TestGraphs.plan(after, Self.context()).keys(photo: 1)
        return Set(b.filter { a[$0.key] != $0.value }.keys)
    }

    func testAChangeGivesNewKeysToItsStepAndThoseAfterIt() {
        let graph = TestGraphs.masking("sharpening", from: "exposure", in: TestGraphs.graph(
            [DenoiseModule(), TestGraphs.bright, Self.edited(CropModule.self), SharpenModule(), SigmoidModule.smooth]))
        XCTAssertEqual(changed(graph, graph), [])
        func check(_ want: Set<NodeID>, _ what: String, line: UInt = #line, _ change: (inout EditGraph) -> Void) {
            var after = graph
            change(&after)
            XCTAssertEqual(changed(graph, after), want, what, line: line)
        }
        let all: Set<NodeID> = ["denoise", "exposure", "crop", "mask", "sharpening", "tone_mapping"]
        check(["tone_mapping"], "the last step") { $0.nodes["tone_mapping"]!.settings.values["contrast"] = .number(2) }
        check(["sharpening", "tone_mapping"], "opacity") { $0.nodes["sharpening"]!.opacity = 0.5 }
        check(["mask", "sharpening", "tone_mapping"], "the mask") { $0.nodes["mask"]!.settings.values["threshold"] = .number(0.4) }
        check(all.subtracting(["denoise"]), "what the mask is made from") { $0.nodes["exposure"]!.settings.values["exposure"] = .number(0.4) }
        check(all, "the first step") { $0.nodes["denoise"]!.settings.values["color"] = .number(0.4) }
        check(["mask", "sharpening", "tone_mapping"], "where the mask comes from") { $0.connect("denoise", "mask") }
        check([], "a node that's off") {
            $0.nodes["color_grading"] = TestGraphs.node(Self.edited(ColorBalanceRGBModule.self))
            $0.nodes["color_grading"]!.enabled = false
        }
        check([], "a name") { $0.nodes["exposure"]!.name = "Sky" }
        check(["color_grading", "tone_mapping"], "a node that's on") { $0.nodes["color_grading"] = TestGraphs.node(Self.edited(ColorBalanceRGBModule.self)) }
        // The photo.
        let keys = TestGraphs.plan(graph, Self.context())
        XCTAssertTrue(zip(keys.keys(photo: 1).sorted { $0.key < $1.key }, keys.keys(photo: 2).sorted { $0.key < $1.key }).allSatisfy { $0.value != $1.value })
    }

    /// The GPU keeps what Denoise makes, if that sees the photo as decoded, and the photo if
    /// that's still needed.
    func testWhatsKept() {
        func kept(_ graph: EditGraph) -> Set<NodeID> { Set(TestGraphs.plan(graph, Self.context()).kept(photo: 1).keys) }
        func run(_ graph: EditGraph, knowing known: Set<NodeID>) -> [NodeID] {
            let plan = TestGraphs.plan(graph, Self.context())
            return PipelinePlan.needed(for: [plan.result], of: plan.steps, knowing: known).map(\.node).sorted()
        }
        let graph = TestGraphs.graph([DenoiseModule(), TestGraphs.turned, TestGraphs.bright])
        XCTAssertEqual(kept(graph), ["denoise"])
        XCTAssertEqual(run(graph, knowing: ["denoise"]), ["exposure", "rotate_perspective"])
        // Through a mask, it's mixed with the photo again, so that has to be there.
        let masked = TestGraphs.masking("denoise", from: .photo, in: graph)
        XCTAssertEqual(kept(masked), ["denoise", .photo])
        XCTAssertEqual(run(masked, knowing: ["denoise"]), ["denoise", "exposure", "mask", "rotate_perspective"])
        XCTAssertEqual(kept(TestGraphs.masking("exposure", from: .photo, in: graph)), ["denoise", .photo], "for the mask")
        XCTAssertEqual(kept(TestGraphs.masking("exposure", from: "denoise", in: graph)), ["denoise"])
        var late = graph
        late.rewire(["rotate_perspective", "denoise", "exposure"])
        XCTAssertEqual(kept(late), [.photo])
        XCTAssertEqual(kept(TestGraphs.graph([TestGraphs.bright])), [.photo])

        // Two: the second is mixed with the first's, and needs no photo.
        var two = PictureNoiseTests.graph([PictureNoiseTests.denoise(0, 0.5), PictureNoiseTests.denoise(1, 0), TestGraphs.bright])
        two.nodes["n1"]!.opacity = 0.5
        XCTAssertEqual(kept(two), ["n0", "n1"])
        XCTAssertEqual(run(two, knowing: ["n0", "n1"]), ["n1", "n2"])
    }

    /// What's kept has another key if anything about it changed, but not for how it's mixed in.
    func testTheKeysOfWhatsKept() {
        let graph = PictureNoiseTests.graph([TestGraphs.bright, PictureNoiseTests.denoise(0, 0.5), PictureNoiseTests.denoise(1, 0)])
        let bright: NodeID = "n0", color: NodeID = "n1", luminance: NodeID = "n2"
        func check(_ want: Set<NodeID>, _ what: String, line: UInt = #line, _ change: (inout EditGraph) -> Void) {
            var after = graph
            change(&after)
            let a = TestGraphs.plan(graph, Self.context()).kept(photo: 1), b = TestGraphs.plan(after, Self.context()).kept(photo: 1)
            XCTAssertEqual(Set(a.filter { b[$0.key] != $0.value }.keys), want, what, line: line)
        }
        check([], "nothing") { _ in }
        check([], "how much of it") { $0.nodes[luminance]!.opacity = 0.5 }
        check([], "through a mask") { $0 = TestGraphs.masking(luminance, from: .photo, in: $0) }
        check([luminance], "its settings") { $0.nodes[luminance]!.settings.values["luminance"] = .number(0.3) }
        check([color, luminance], "the first one's") { $0.nodes[color]!.settings.values["color"] = .number(0.3) }
        check([luminance], "how much of the first") { $0.nodes[color]!.opacity = 0.5 }
        check([color, luminance], "what's before them") { $0.nodes[bright]!.settings.values["exposure"] = .number(0.3) }
    }

    // MARK: Memory

    /// Says where in memory the picture is.
    struct Probe: Tool {
        static let displayName = "Test probe"
        static let tool = ToolID(rawValue: "test_probe")
        static let format: [ToolSetting<Self>] = []
        nonisolated(unsafe) static var seen: [UnsafeRawPointer] = []
        func process(_ image: inout ImageBuffer, context: RenderContext) {
            image.pixels.withUnsafeMutableBytes { Self.seen.append(UnsafeRawPointer($0.baseAddress!)) }
        }
    }

    func testAnEditWithoutMasksWorksInOneBuffer() {
        let ids: [NodeID] = ["a", "b", "c", "d"]
        var graph = EditGraph(base: .list(ids), nodes: Dictionary(uniqueKeysWithValues: ids.map { ($0, TestGraphs.node(Probe())) }))
        func buffers() -> Int {
            Probe.seen = []
            let plan = PipelinePlan(graph, sceneReferred: true, camera: nil, types: TestGraphs.types.merging([Probe.tool: ToolType()]) { a, _ in a }) {
                $0 == Probe.tool ? Probe.self : BrightnessMask.self
            }
            _ = Pipeline.render(Self.source, plan: plan, context: Self.context())
            XCTAssertEqual(Probe.seen.count, 4)
            return Set(Probe.seen).count
        }
        XCTAssertEqual(buffers(), 1)
        graph = TestGraphs.masking("d", from: "b", in: graph)
        XCTAssertGreaterThan(buffers(), 1, "b's result is kept for the mask")
    }

    // MARK: A zoomed-in piece, and other sizes

    func testAZoomedInPieceMatches() throws {
        let tools: [any Tool] = [FlipModule(), TestGraphs.bright, Self.edited(CropModule.self), SharpenModule(), SigmoidModule.smooth]
        let wide = BrightnessMask(threshold: 0.2, radius: 5)
        for (name, warps) in [("standing", []), ("straightened", [TestGraphs.turned])] as [(String, [any Tool])] {
            let graph = TestGraphs.graph(warps + tools)
            try assertRegionMatches(graph, tolerance: 1e-3, name)
            try assertRegionMatches(TestGraphs.masking("exposure", from: .photo, in: graph), tolerance: 2e-3, "\(name), masked")
            // Before Crop and after it, each from before and right where it's used.
            for (node, source) in [("exposure", .photo), ("exposure", "orientation"), ("sharpening", .photo), ("sharpening", "crop")] as [(NodeID, NodeID)] {
                try assertRegionMatches(TestGraphs.masking(node, from: source, wide, in: graph), tolerance: 2e-3, "\(name), \(node) from \(source)")
            }
        }
        // Denoise, which runs before the photo is straightened.
        let denoised = TestGraphs.graph([DenoiseModule(), TestGraphs.turned] + tools)
        try assertRegionMatches(TestGraphs.masking("exposure", from: "denoise", wide, in: denoised), tolerance: 2e-3, "from Denoise")
        try assertRegionMatches(TestGraphs.masking("denoise", from: .photo, wide, in: denoised), tolerance: 2e-3, "on Denoise")
    }

    /// Every order of the tools that move pixels, on the CPU: also Crop before Rotate &
    /// Perspective (#187). Those that size themselves from their picture come after them all, and
    /// between them.
    func testAZoomedInPieceMatchesInAnyOrder() throws {
        let filters: [any Tool] = [Self.edited(ToneEqualizerModule.self), SharpenModule()]
        let graph = TestGraphs.graph(TestGraphs.geometry(lens: Self.edited(LensModule.self)) + filters)
        for order in TestGraphs.orders(["lens_correction", "rotate_perspective", "orientation", "crop"]) {
            for order in [order + ["tone_equalizer", "sharpening"], Array(order[..<2]) + ["tone_equalizer"] + order[2...] + ["sharpening"]] {
                var graph = graph
                graph.rewire(order)
                try assertRegionMatches(graph, tolerance: 2e-3, "\(order)", isSmall: false)
                let circle = GradientMaskTests.radial(SIMD2(0.4, 0.5), rotation: 15)
                try assertRegionMatches(GradientMaskTests.masking("tone_equalizer", circle, in: graph), tolerance: 2e-3, "\(order), through a gradient", isSmall: false)
            }
        }
    }

    /// A region's margin is what the longest way through the graph needs, not all of it.
    func testMarginsFollowTheGraph() {
        func margins(_ graph: EditGraph) -> [Int] {
            RegionRender.frames(sourceWidth: 600, sourceHeight: 400, plan: TestGraphs.plan(graph, Self.context()), context: Self.context()).map(\.reach)
        }
        let sharpen = SharpenModule().reach(longEdge: 600), denoise = DenoiseModule().reach(longEdge: 600)
        var wide = BrightnessMask()
        let graph = TestGraphs.graph([DenoiseModule(), TestGraphs.bright, SharpenModule()])
        XCTAssertEqual(margins(graph), [denoise + sharpen])
        for (radius, more) in [(1, 0), (denoise + 5, 5)] as [(Int, Int)] {
            wide.radius = Float(radius)
            XCTAssertEqual(margins(TestGraphs.masking("exposure", from: .photo, wide, in: graph)), [denoise + sharpen + more], "beside Denoise")
        }
        wide.radius = 7
        XCTAssertEqual(margins(TestGraphs.masking("exposure", from: "denoise", wide, in: graph)), [denoise + 7 + sharpen])
        let turned = TestGraphs.graph([DenoiseModule(), TestGraphs.turned, TestGraphs.bright, SharpenModule()])
        XCTAssertEqual(margins(turned), [denoise, sharpen])
        XCTAssertEqual(margins(TestGraphs.masking("exposure", from: "rotate_perspective", wide, in: turned)), [denoise, 7 + sharpen])
        // Each filter in the frame it's in.
        let both = TestGraphs.graph([DenoiseModule(), TestGraphs.turned, SharpenModule(), TestGraphs.cropped, SigmoidModule.smooth])
        var before = both
        before.rewire(["denoise", "rotate_perspective", "sharpening", "crop", "tone_mapping"])
        XCTAssertEqual(margins(both), [denoise, 0, sharpen])
        XCTAssertEqual(margins(before), [denoise, sharpen, 0])
    }

    /// At half the size, a masked edit looks as it does at full size: within what the proxy
    /// tests allow (`ProxyTests`), or if the edit without the mask isn't, as well as that. (A
    /// straightened photo's hard edges fall between pixels differently at each size.)
    func testAMaskedEditAtHalfTheSize() {
        let full = TestScene.make(width: 1024, height: 684, illuminantKelvin: 3200), half = full.resampled(maxEdge: 512)
        let context = RenderContext(asShotIlluminant: Chromaticity.planckian(kelvin: 3200)).with { $0.noise = DenoiseModule.estimate(full) }
        func difference(_ graph: EditGraph) -> (mean: Double, p99: Int) {
            let small = Self.render(graph, half, context.with { $0.scale = 0.5 }).image
            let large = Self.render(graph, full, context).image.resampled(maxEdge: max(small.width, small.height))
            XCTAssertEqual([small.width, small.height], [large.width, large.height])
            let levels = zip(OutputEncoder.rgba8(small), OutputEncoder.rgba8(large)).map { abs(Int($0) - Int($1)) }
                .enumerated().filter { $0.offset % 4 != 3 }.map(\.element).sorted()
            return (Double(levels.reduce(0, +)) / Double(levels.count), levels[levels.count * 99 / 100])
        }
        let standing = EditGraph(darktable: .defaults(isRaw: true), isRaw: true)
        var straightened = standing
        straightened.nodes["rotate_perspective"] = TestGraphs.node(TestGraphs.turned.autoCropped(width: 1024, height: 684))
        for graph in [standing, straightened] {
            let masked = difference(TestGraphs.masking("exposure", from: .photo, in: graph))
            XCTAssertLessThan(masked.mean, 1.5)
            XCTAssertLessThanOrEqual(masked.p99, max(8, difference(graph).p99))
        }
    }
}

/// For every test of a masked render.
extension XCTestCase {
    func assertIdentical(_ a: ImageBuffer, _ b: ImageBuffer, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual([a.width, a.height], [b.width, b.height], what, file: file, line: line)
        XCTAssertTrue(zip(a.pixels, b.pixels).allSatisfy { $0.bitPattern == $1.bitPattern }, what, file: file, line: line)
    }

    /// before + (after − before) · mask · opacity, by hand.
    func mixed(_ before: ImageBuffer, _ after: ImageBuffer, _ mask: ImageBuffer, _ opacity: Float = 1) -> ImageBuffer {
        var result = after
        for i in result.pixels.indices {
            result.pixels[i] = before.pixels[i] + (after.pixels[i] - before.pixels[i]) * min(max(mask.pixels[i & ~3], 0), 1) * opacity
        }
        return result
    }

    /// A piece of the photo rendered on its own, against the same piece of a whole render.
    func assertRegionMatches(_ graph: EditGraph, tolerance: Float, _ what: String, isSmall: Bool = true, file: StaticString = #filePath, line: UInt = #line) throws {
        let source = RegionRenderTests.source(width: 240, height: 160), pixels = (x: 30, y: 40, w: 30, h: 25)
        let context = RenderContext(fileOrientation: 6, asShotIlluminant: Chromaticity.daylight(kelvin: 5500)).with { $0.noise = DenoiseModule.estimate(source) }
        let whole = GraphRenderTests.render(graph, source, context).image
        let region = NormalizedRect(x: Double(pixels.x) / Double(whole.width), y: Double(pixels.y) / Double(whole.height),
                                    width: Double(pixels.w) / Double(whole.width), height: Double(pixels.h) / Double(whole.height))
        let layout = try XCTUnwrap(RegionRender.layout(sourceWidth: source.width, sourceHeight: source.height, plan: TestGraphs.plan(graph, context),
                                                       context: context, region: region, scale: 1), file: file, line: line)
        if graph.nodes["denoise"] == nil, isSmall { // It looks 62 pixels far.
            XCTAssertLessThan(layout.source.width * layout.source.height, source.pixelCount / 2, what, file: file, line: line)
        }
        let prepared = RegionRender.prepare(cutOut: RegionRender.cutOut(source, layout), layout: layout, graph: graph, context: context)
        let part = Pipeline.render(prepared) { TestGraphs.plan($0, $1) }.image
        let ox = Int((prepared.inner.x * Double(part.width)).rounded()), oy = Int((prepared.inner.y * Double(part.height)).rounded())
        var worst: Float = 0
        for y in 0..<pixels.h {
            for x in 0..<pixels.w {
                let d = whole.rgb(pixels.x + x, pixels.y + y) - part.rgb(ox + x, oy + y)
                worst = max(worst, d.max(), -d.min())
            }
        }
        XCTAssertLessThan(worst, tolerance, what, file: file, line: line)
    }
}
