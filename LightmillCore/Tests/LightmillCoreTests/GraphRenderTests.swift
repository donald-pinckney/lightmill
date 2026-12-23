@testable import LightmillCore
import XCTest

/// The CPU rendering a graph: as before the graph for an edit without masks, and with them.
final class GraphRenderTests: XCTestCase {
    override func setUpWithError() throws {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
    }
    override func tearDown() { LensProfiles.shared.database = nil }

    // MARK: As before

    func assertSamePlan(_ history: EditHistory, _ context: RenderContext, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let plan = Pipeline.plan(history, sceneReferred: context.sceneReferred, camera: context.camera)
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
        XCTAssertEqual(plan.leading, before.leading, what, file: file, line: line)
        XCTAssertEqual(plan.measuresNoise, before.measuresNoise, what, file: file, line: line)
        XCTAssertEqual(plan.path.map(\.node), plan.steps.map(\.node), what, file: file, line: line)
    }

    func assertAsBefore(_ history: EditHistory, _ context: RenderContext, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        assertSamePlan(history, context, what, file: file, line: line)
        assertIdentical(Pipeline.render(Self.source, history: history, context: context).image,
                        FrozenPipeline.render(Self.source, history: history, context: context).image, what, file: file, line: line)
    }

    func assertIdentical(_ a: ImageBuffer, _ b: ImageBuffer, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual([a.width, a.height], [b.width, b.height], what, file: file, line: line)
        XCTAssertTrue(zip(a.pixels, b.pixels).allSatisfy { $0.bitPattern == $1.bitPattern }, what, file: file, line: line)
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
            assertAsBefore(DarktableGraphTests.history(&random, renders: true), context, "trial \(trial)")
        }
    }

    /// Settings outside of any range too, which only the plans are compared for.
    func testAnyEditIsPlannedAsBefore() {
        var random = SeededRandom(131)
        for trial in 0..<1000 {
            let isRaw = trial % 4 != 0
            assertSamePlan(DarktableGraphTests.history(&random), Self.context(isRaw: isRaw), "trial \(trial)")
        }
    }

    /// Plans are kept for the next time, unless what they depend on has changed: the lens
    /// profiles are downloaded, or it's another photo.
    func testPlansFollowTheLensProfilesAndThePhoto() {
        var lens = Self.edited(LensModule.self)
        (lens.camera, lens.lens, lens.hasBeenSet) = ("", "", false)
        let history = EditHistory(items: [lens.historyItem()]), camera = Self.context().camera, profiles = LensProfiles.shared.database
        func check(_ camera: CameraInfo?) -> [RenderNote] {
            let plan = Pipeline.plan(history, sceneReferred: false, camera: camera)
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
        let plan = Pipeline.plan(history)
        XCTAssertEqual(plan.steps.map(\.instance.operation), ["sigmoid"])
        XCTAssertEqual(plan.notes.map(\.kind), [.unreadable])
    }

    // MARK: Masks

    /// Stands in for real masks, which come later: how bright the picture is, averaged over
    /// `radius` pixels each way, as a soft step around `threshold`.
    struct BrightnessMask: Tool {
        static let displayName = "Test mask"
        static let tool = GraphTypesTests.maskTool
        static let format: [ToolSetting<Self>] = [.number("threshold", \.threshold), .number("radius", \.radius)]
        var threshold: Float = 0.2, radius: Float = 0

        func reach(longEdge: Float) -> Int { Int(radius) }
        func process(_ image: inout ImageBuffer, context: RenderContext) {
            let (w, h, r) = (image.width, image.height, Int(radius))
            var light = (0..<w * h).map { image.pixels[4 * $0 + 1] }
            func average(_ count: Int, _ step: Int, _ start: (Int) -> Int, _ lines: Int) {
                let from = light
                for line in 0..<lines {
                    for i in 0..<count {
                        let near = max(0, i - r)...min(count - 1, i + r)
                        light[start(line) + i * step] = near.reduce(0) { $0 + from[start(line) + $1 * step] } / Float(near.count)
                    }
                }
            }
            if r > 0 { average(w, 1, { $0 * w }, h); average(h, w, { $0 }, w) }
            // Only the first of a pixel's numbers is the mask; the rest are never read.
            image.pixels = light.flatMap { [$0 / ($0 + threshold), .nan, .nan, .nan] }
        }
    }

    /// The other half of a mask.
    struct InverseMask: Tool {
        static let displayName = "Test inverse"
        static let tool = GraphTypesTests.feather
        static let format: [ToolSetting<Self>] = []
        func process(_ image: inout ImageBuffer, context: RenderContext) {
            for i in stride(from: 0, to: image.pixels.count, by: 4) { image.pixels[i] = 1 - image.pixels[i] }
        }
    }

    static let masks: [ToolID: any Tool.Type] = [BrightnessMask.tool: BrightnessMask.self, InverseMask.tool: InverseMask.self]
    static let types = ToolType.standard.merging([BrightnessMask.tool: ToolType(gives: .mask), InverseMask.tool: ToolType(changesMasks: true)]) { a, _ in a }

    static func plan(_ graph: EditGraph, _ context: RenderContext, warp: PixelWarp? = nil) -> PipelinePlan {
        PipelinePlan(graph, sceneReferred: context.sceneReferred, camera: context.camera, warp: warp, types: types) { masks[$0] ?? ModuleRegistry.type(for: $0) }
    }

    static func render(_ graph: EditGraph, _ source: ImageBuffer = source, _ context: RenderContext = context()) -> RenderResult {
        Pipeline.render(source, plan: plan(graph, context), context: context)
    }

    static func node(_ tool: any Tool) -> Node {
        Node(tool: type(of: tool).tool, priority: Base.priority(of: type(of: tool).tool) ?? 0, settings: tool.settings)
    }

    /// These tools on, in the standard order.
    static func graph(_ tools: [any Tool]) -> EditGraph {
        EditGraph(nodes: Dictionary(uniqueKeysWithValues: tools.map { (NodeID(type(of: $0).tool), node($0)) }))
    }

    static func edited<T: Tool>(_ type: T.Type) -> T { ToolFormatTests.edited.compactMap { $0 as? T }.first! }
    static let bright: ExposureModule = { var e = ExposureModule(); e.exposure = 1.5; return e }()
    static let turned: RotatePerspectiveModule = {
        var m = RotatePerspectiveModule()
        m.rotation = 5; m.lensShiftV = 0.1; m.shear = 0.02
        m.cropLeft = 0.12; m.cropRight = 0.9; m.cropTop = 0.1; m.cropBottom = 0.85
        return m
    }()

    /// `graph` with a mask made from what `source` gives, on `node`.
    static func masking(_ node: NodeID, from source: NodeID, _ mask: BrightnessMask = BrightnessMask(), in graph: EditGraph) -> EditGraph {
        var graph = graph
        graph.nodes["mask"] = self.node(mask)
        graph.connect(source, "mask")
        graph.connect("mask", node, Link.mask)
        return graph
    }

    /// before + (after − before) · mask · opacity, by hand.
    func mixed(_ before: ImageBuffer, _ after: ImageBuffer, _ mask: ImageBuffer, _ opacity: Float = 1) -> ImageBuffer {
        var result = after
        for i in result.pixels.indices {
            result.pixels[i] = before.pixels[i] + (after.pixels[i] - before.pixels[i]) * min(max(mask.pixels[i & ~3], 0), 1) * opacity
        }
        return result
    }

    func run(_ tools: [any Tool], on image: ImageBuffer) -> ImageBuffer {
        tools.reduce(into: image) { $1.process(&$0, context: Self.context()) }
    }

    func testAMaskedExposureBeforeCrop() {
        var graph = Self.masking("exposure", from: "orientation", in: Self.graph([FlipModule(), Self.bright, Self.edited(CropModule.self), SigmoidModule.smooth]))
        for opacity in [1, 0.4] as [Float] {
            graph.nodes["exposure"]!.opacity = opacity
            let before = run([FlipModule()], on: Self.source)
            let want = mixed(before, run([Self.bright], on: before), run([BrightnessMask()], on: before), opacity)
            let result = Self.render(graph)
            assertIdentical(result.image, run([Self.edited(CropModule.self), SigmoidModule.smooth], on: want), "opacity \(opacity)")
            XCTAssertEqual(result.notes, [])
        }
    }

    /// Exposure after Crop, with a mask made before it: the mask is cropped too.
    func testAMaskedExposureAfterCrop() {
        let crop = Self.edited(CropModule.self)
        var graph = Self.graph([FlipModule(), Self.bright, crop, SigmoidModule.smooth])
        graph.rewire(["orientation", "crop", "exposure", "tone_mapping"])
        graph = Self.masking("exposure", from: "orientation", in: graph)
        let turned = run([FlipModule()], on: Self.source), before = run([crop], on: turned)
        let want = mixed(before, run([Self.bright], on: before), run([BrightnessMask(), crop], on: turned))
        assertIdentical(Self.render(graph).image, run([SigmoidModule.smooth], on: want))
        // Made from the photo itself, it's turned and cropped.
        graph.connect(.photo, "mask")
        let mask = run([BrightnessMask(), FlipModule(), crop], on: Self.source)
        assertIdentical(Self.render(graph).image, run([SigmoidModule.smooth], on: mixed(before, run([Self.bright], on: before), mask)))
    }

    /// A mask made on the photo as decoded, and one made on the picture where it's used, are
    /// the same after straightening and lens correction.
    func testAMaskFollowsAStraightenedPhoto() {
        let source = Self.smooth(width: 240, height: 160)
        var lens = Self.edited(LensModule.self)
        lens.corrections = 5 // Vignetting would change how bright the picture is.
        for tools in [[Self.turned], [lens], [lens, Self.turned]] as [[any Tool]] {
            let graph = Self.graph(tools + [FlipModule(), Self.bright])
            let early = Self.render(Self.masking("exposure", from: .photo, in: graph), source).image
            let late = Self.render(Self.masking("exposure", from: "orientation", in: graph), source).image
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
        let graph = Self.graph([lens, Self.turned, Self.bright])
        let masked = Self.masking("exposure", from: "lens_correction", in: graph)
        let plan = Self.plan(masked, Self.context())
        XCTAssertEqual(plan.path.map(\.node), ["rotate_perspective", "exposure"])
        XCTAssertEqual((plan.path[0].module as? WarpChain)?.parts.map(\.node), ["lens_correction", "rotate_perspective"])
        XCTAssertEqual(Set(plan.steps.map(\.node)), ["lens_correction", "rotate_perspective", "mask", "exposure"])
        XCTAssertEqual(plan.steps.last?.mask?.apply, ["rotate_perspective"])
        var off = masked
        off.nodes["exposure"]!.opacity = 0
        assertIdentical(Self.render(off).image, Self.render(Self.graph([lens, Self.turned])).image)
    }

    /// A mask from a branch that was cropped and turned its own way: that's undone, and there's
    /// no mask outside of what it saw.
    func testAMaskFromAnotherFrameIsUndone() throws {
        let crop = Self.edited(CropModule.self)
        for tool in [crop, Self.turned, FlipModule(orientation: 5), Self.edited(LensModule.self)] as [any Tool] {
            var graph = Self.graph([Self.bright])
            graph.nodes["other"] = Self.node(tool)
            graph.connect(.photo, "other")
            graph = Self.masking("exposure", from: "other", in: graph)
            let plan = Self.plan(graph, Self.context())
            XCTAssertEqual(plan.steps.last?.mask?.undo, ["other"])
            // White where the mask has been, and black outside.
            let size = try XCTUnwrap(plan.geometry["other"]?.geometry(inputWidth: 40, inputHeight: 28, context: Self.context()))
            let (w, h) = size.outputSize ?? (40, 28)
            let white = ImageBuffer(width: w, height: h, fill: SIMD4(repeating: 1))
            let moved = plan.moved(white, plan.steps.last!.mask!, photo: Self.source, context: Self.context())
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
        var graph = Self.graph([Self.bright, crop])
        graph.rewire(["crop", "exposure"])
        graph.nodes["other"] = Self.node(FlipModule(orientation: 3))
        graph.connect(.photo, "other")
        graph = Self.masking("exposure", from: "other", in: graph)
        let before = run([crop], on: Self.source)
        assertIdentical(Self.render(graph).image, mixed(before, run([Self.bright], on: before), run([BrightnessMask(), crop], on: Self.source)))
    }

    func testMasksMadeFromMasks() {
        var graph = Self.masking("exposure", from: .photo, in: Self.graph([Self.bright]))
        graph.nodes["inverse"] = Self.node(InverseMask())
        graph.connect("mask", "inverse", Link.mask)
        graph.connect("inverse", "exposure", Link.mask)
        let after = run([Self.bright], on: Self.source), mask = run([BrightnessMask()], on: Self.source)
        assertIdentical(Self.render(graph).image, mixed(Self.source, after, run([InverseMask()], on: mask)))

        // Less of the mask, by its opacity and through another mask, and nothing of the picture.
        graph = Self.masking("exposure", from: .photo, in: Self.graph([Self.bright]))
        graph.nodes["mask"]!.opacity = 0.5
        var half = mask
        for i in stride(from: 0, to: half.pixels.count, by: 4) { half.pixels[i] *= 0.5 }
        assertIdentical(Self.render(graph).image, mixed(Self.source, after, half))
        graph.nodes["within"] = Self.node(BrightnessMask(threshold: 1))
        graph.connect(.photo, "within")
        graph.connect("within", "mask", Link.mask)
        let within = run([BrightnessMask(threshold: 1)], on: Self.source)
        for i in stride(from: 0, to: half.pixels.count, by: 4) { half.pixels[i] = mask.pixels[i] * within.pixels[i] * 0.5 }
        assertIdentical(Self.render(graph).image, mixed(Self.source, after, half))
    }

    // MARK: Graphs with problems

    func testAToolWhoseMaskCantBeUsedDoesntRun() {
        let without = Self.render(Self.graph([SigmoidModule.smooth])).image
        let graph = Self.masking("exposure", from: "orientation", in: Self.graph([Self.bright, SigmoidModule.smooth]))
        func check(_ what: String, _ change: (inout EditGraph) -> Void) {
            var graph = graph
            change(&graph)
            let result = Self.render(graph)
            assertIdentical(result.image, without, what)
            XCTAssertEqual(result.notes.first, RenderNote(instance: ModuleInstanceID(operation: "exposure"), kind: .moduleMissing, detail: "its mask can't be used; skipped"), what)
            XCTAssertEqual(result.notes.count, graph.nodes["inverse"] == nil ? 1 : 2, what)
        }
        check("off") { $0.nodes["mask"]!.enabled = false }
        check("deleted") { $0.delete("mask") }
        check("unreadable") { $0.nodes["mask"]!.settings.values["threshold"] = nil }
        check("a tool from the future") { $0.nodes["mask"]!.tool = ToolID(rawValue: "sky") }
        check("a node that hasn't arrived") { $0.nodes["mask"] = nil }
        check("a picture") { $0.connect("orientation", "exposure", Link.mask) }
        check("a mask through one that's off") {
            $0.nodes["mask"]!.enabled = false
            $0.nodes["inverse"] = Self.node(InverseMask())
            $0.connect("mask", "inverse", Link.mask)
            $0.connect("inverse", "exposure", Link.mask)
        }
        // A tool that moves pixels can't be mixed with what was there before.
        let turned = Self.masking("rotate_perspective", from: .photo, in: Self.graph([Self.turned, SigmoidModule.smooth]))
        assertIdentical(Self.render(turned).image, without)
        // One that isn't connected isn't said anything about.
        var loose = Self.graph([SigmoidModule.smooth])
        loose.nodes["loose"] = Self.node(Self.bright)
        loose.connect(.photo, "loose", Link.mask)
        XCTAssertEqual(Self.render(loose).notes, [])
    }

    func testAMaskWhereAPictureBelongsIsThePictureItWasMadeFrom() {
        let want = Self.render(Self.graph([Self.bright, SigmoidModule.smooth])).image
        var graph = Self.graph([Self.bright, SigmoidModule.smooth])
        graph.nodes["mask"] = Self.node(BrightnessMask())
        graph.connect("exposure", "mask")
        graph.connect("mask", "tone_equalizer")
        assertIdentical(Self.render(graph).image, want)
        graph.connect("mask", .output)
        assertIdentical(Self.render(graph).image, run([Self.bright], on: Self.source))
        // Only a mask, and no picture.
        graph = Self.masking("exposure", from: .photo, in: Self.graph([Self.bright]))
        let masked = Self.render(graph).image
        graph.links = graph.links.filter { !($0.to == "exposure" && $0.input == Link.image) }
        assertIdentical(Self.render(graph).image, masked)
        // Nothing at all.
        graph.links = graph.links.filter { $0.to != "exposure" }
        assertIdentical(Self.render(graph).image, run([Self.bright], on: Self.source))
        graph.links = []
        assertIdentical(Self.render(graph).image, Self.source)
    }

    /// Whatever a graph links to what, in cycles too, there's a picture.
    func testAnyGraphRenders() {
        var random = SeededRandom(132), masked = 0
        let source = sampleImage(width: 12, height: 9)
        for _ in 0..<3000 {
            var graph = EditGraph()
            let tools: [any Tool] = [Self.bright, Self.edited(CropModule.self), Self.turned, FlipModule(orientation: 5), Self.edited(LensModule.self),
                                     BrightnessMask(), BrightnessMask(), InverseMask(), SigmoidModule.smooth, SharpenModule()]
            let ids = (0..<Int.random(in: 1...10, using: &random)).map { NodeID("n\($0)") }
            for id in ids {
                graph.nodes[id] = Self.node(tools.randomElement(using: &random)!)
                graph.nodes[id]!.enabled = Int.random(in: 0..<8, using: &random) > 0
                graph.nodes[id]!.opacity = Bool.random(using: &random) ? 1 : 0.5
            }
            // Mostly from earlier ones, and mostly a mask where one belongs.
            graph.links = Set(ids.indices.flatMap { i -> [Link] in
                [Link.image, Link.mask].filter { _ in Int.random(in: 0..<5, using: &random) > 0 }.map { input in
                    let masks = ids[..<i].filter { Self.masks[graph.nodes[$0]!.tool] != nil }, earlier = input == Link.mask && !masks.isEmpty ? masks : [i > 0 ? ids[i - 1] : .photo]
                    let from = (Int.random(in: 0..<10, using: &random) == 0 ? ids : earlier).randomElement(using: &random)!
                    return Link(from: from, to: ids[i], input: input)
                }
            } + [Link(from: ids.last!, to: .output)])
            let plan = Self.plan(graph, Self.context()), image = Pipeline.render(source, plan: plan, context: Self.context()).image
            if plan.steps.contains(where: { $0.mask != nil }) { masked += 1 }
            XCTAssertFalse(image.pixels.contains { !$0.isFinite }, "\(graph.links.sorted())")
        }
        XCTAssertGreaterThan(masked, 100)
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
        var graph = EditGraph(base: .list(ids), nodes: Dictionary(uniqueKeysWithValues: ids.map { ($0, Self.node(Probe())) }))
        func buffers() -> Int {
            Probe.seen = []
            let plan = PipelinePlan(graph, sceneReferred: true, camera: nil, types: Self.types.merging([Probe.tool: ToolType()]) { a, _ in a }) {
                $0 == Probe.tool ? Probe.self : BrightnessMask.self
            }
            _ = Pipeline.render(Self.source, plan: plan, context: Self.context())
            XCTAssertEqual(Probe.seen.count, 4)
            return Set(Probe.seen).count
        }
        XCTAssertEqual(buffers(), 1)
        graph = Self.masking("d", from: "b", in: graph)
        XCTAssertGreaterThan(buffers(), 1, "b's result is kept for the mask")
    }

    // MARK: A zoomed-in piece, and other sizes

    /// A piece of the photo rendered on its own, against the same piece of a whole render.
    func assertRegionMatches(_ graph: EditGraph, tolerance: Float, _ what: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let source = RegionRenderTests.source(width: 240, height: 160), pixels = (x: 30, y: 40, w: 30, h: 25)
        let context = RenderContext(fileOrientation: 6, asShotIlluminant: Chromaticity.daylight(kelvin: 5500)).with { $0.noise = DenoiseModule.estimate(source) }
        let whole = Self.render(graph, source, context).image
        let region = NormalizedRect(x: Double(pixels.x) / Double(whole.width), y: Double(pixels.y) / Double(whole.height),
                                    width: Double(pixels.w) / Double(whole.width), height: Double(pixels.h) / Double(whole.height))
        let layout = try XCTUnwrap(RegionRender.layout(sourceWidth: source.width, sourceHeight: source.height, plan: Self.plan(graph, context),
                                                       context: context, region: region, scale: 1), file: file, line: line)
        if graph.nodes["denoise"] == nil { // It looks 62 pixels far.
            XCTAssertLessThan(layout.sourceWidth * layout.sourceHeight, source.pixelCount / 2, what, file: file, line: line)
        }
        let prepared = RegionRender.prepare(cutOut: RegionRender.cutOut(source, layout), layout: layout, graph: graph, context: context)
        let part = Pipeline.render(prepared.image, plan: Self.plan(prepared.graph, prepared.context, warp: prepared.warp), context: prepared.context).image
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

    func testAZoomedInPieceMatches() throws {
        let tools: [any Tool] = [FlipModule(), Self.bright, Self.edited(CropModule.self), SharpenModule(), SigmoidModule.smooth]
        let wide = BrightnessMask(threshold: 0.2, radius: 5)
        for (name, warps) in [("standing", []), ("straightened", [Self.turned])] as [(String, [any Tool])] {
            let graph = Self.graph(warps + tools)
            try assertRegionMatches(graph, tolerance: 1e-3, name)
            try assertRegionMatches(Self.masking("exposure", from: .photo, in: graph), tolerance: 2e-3, "\(name), masked")
            // Before Crop and after it, each from before and right where it's used.
            for (node, source) in [("exposure", .photo), ("exposure", "orientation"), ("sharpening", .photo), ("sharpening", "crop")] as [(NodeID, NodeID)] {
                try assertRegionMatches(Self.masking(node, from: source, wide, in: graph), tolerance: 2e-3, "\(name), \(node) from \(source)")
            }
        }
        // Denoise, which runs before the region's warp.
        let denoised = Self.graph([DenoiseModule(), Self.turned] + tools)
        try assertRegionMatches(Self.masking("exposure", from: "denoise", wide, in: denoised), tolerance: 2e-3, "from Denoise")
        try assertRegionMatches(Self.masking("denoise", from: .photo, wide, in: denoised), tolerance: 2e-3, "on Denoise")
    }

    /// A region's margin is what the longest way through the graph needs, not all of it.
    func testMarginsFollowTheGraph() {
        func margins(_ graph: EditGraph) -> [Int] {
            let g = RegionRender.geometry(sourceWidth: 600, sourceHeight: 400, plan: Self.plan(graph, Self.context()), context: Self.context())
            return [g.sourceReach, g.reach]
        }
        let sharpen = SharpenModule().reach(longEdge: 600), denoise = DenoiseModule().reach(longEdge: 600)
        var wide = BrightnessMask()
        let graph = Self.graph([DenoiseModule(), Self.bright, SharpenModule()])
        XCTAssertEqual(margins(graph), [0, denoise + sharpen])
        for (radius, more) in [(1, 0), (denoise + 5, 5)] as [(Int, Int)] {
            wide.radius = Float(radius)
            XCTAssertEqual(margins(Self.masking("exposure", from: .photo, wide, in: graph)), [0, denoise + sharpen + more], "beside Denoise")
        }
        wide.radius = 7
        XCTAssertEqual(margins(Self.masking("exposure", from: "denoise", wide, in: graph)), [0, denoise + 7 + sharpen])
        let turned = Self.graph([DenoiseModule(), Self.turned, Self.bright, SharpenModule()])
        XCTAssertEqual(margins(turned), [denoise, sharpen])
        XCTAssertEqual(margins(Self.masking("exposure", from: "rotate_perspective", wide, in: turned)), [denoise, 7 + sharpen])
    }

    /// What a region relies on: each filter that takes its size from the photo is on the side
    /// of Crop that the region expects. True for every tool in Lightmill's order.
    func testRegionsKnowEveryFilterInTheStandardOrder() {
        var tools: [ToolID: any Tool] = [:]
        for tool in ToolFormatTests.edited { tools[type(of: tool).tool] = tool }
        XCTAssertEqual(Set(tools.keys), Set(Base.standardTools))
        var graph = Self.graph(Array(tools.values))
        XCTAssertEqual(RegionRender.misplaced(Pipeline.plan(graph)), [])
        graph.rewire(["local_contrast", "crop", "tone_equalizer", "sharpening"])
        XCTAssertEqual(RegionRender.misplaced(Pipeline.plan(graph)), ["local_contrast", "tone_equalizer"])
        graph.nodes["crop"]!.enabled = false
        XCTAssertEqual(RegionRender.misplaced(Pipeline.plan(graph)), [], "without a crop it's all the same")
        // One that isn't known yet.
        var wide = BrightnessMask()
        wide.radius = 3
        graph = Self.masking("exposure", from: .photo, wide, in: Self.graph([Self.bright, Self.edited(CropModule.self)]))
        XCTAssertEqual(RegionRender.misplaced(Self.plan(graph, Self.context())), ["mask"])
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
        let standing = EditGraph(darktable: .sceneReferredDefaults(), isRaw: true)
        var straightened = standing
        straightened.nodes["rotate_perspective"] = Self.node(Self.turned.autoCropped(width: 1024, height: 684))
        for graph in [standing, straightened] {
            let masked = difference(Self.masking("exposure", from: .photo, in: graph))
            XCTAssertLessThan(masked.mean, 1.5)
            XCTAssertLessThanOrEqual(masked.p99, max(8, difference(graph).p99))
        }
    }
}
