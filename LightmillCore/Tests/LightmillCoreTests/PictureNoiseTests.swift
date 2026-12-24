@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// Denoise where it isn't first: it follows the photo's noise through what came before, or
/// leaves it alone and says so (#161, #162).
final class PictureNoiseTests: XCTestCase {
    static let photo = DenoiseTests.noisy(width: 256, height: 160)
    static let context = RenderContext(fileOrientation: 6).with { $0.noise = DenoiseModule.estimate(photo.noisy) }

    static func denoise(_ luminance: Float, _ color: Float) -> DenoiseModule {
        var m = DenoiseModule()
        (m.luminance, m.color) = (luminance, color)
        return m
    }
    static func exposure(_ ev: Float, black: Float = 0) -> ExposureModule {
        var m = ExposureModule()
        (m.exposure, m.black) = (ev, black)
        return m
    }
    /// These tools in this order, as `n0`, `n1` and so on.
    static func graph(_ tools: [any Tool]) -> EditGraph {
        let ids = tools.indices.map { NodeID("n\($0)") }
        return EditGraph(base: .list(ids), nodes: Dictionary(uniqueKeysWithValues: zip(ids, tools.map(TestGraphs.node))))
    }
    func render(_ tools: [any Tool]) -> ImageBuffer {
        let result = Pipeline.render(Self.photo.noisy, graph: Self.graph(tools), context: Self.context)
        XCTAssertEqual(result.notes, [])
        return result.image
    }
    /// The most that two pictures differ, of `gain`.
    func difference(_ a: ImageBuffer, _ b: ImageBuffer, gain: Float = 1) -> Float {
        XCTAssertEqual([a.width, a.height], [b.width, b.height])
        return zip(a.pixels, b.pixels).map { abs($0 - $1) }.max()! / gain
    }

    // MARK: What's known

    func testWhatEachToolLeavesKnown() {
        typealias Noise = PictureType.Noise
        for tool in Base.standardTools {
            var graph = EditGraph(base: .list(["a"]), nodes: ["a": TestGraphs.node(ModuleRegistry.tool(for: tool)!.init())])
            func noise() -> Noise { graph.check(tools: TestGraphs.types).types["a"]!.noise }
            let whole: Noise = switch tool {
            case .orientation, .crop: .known
            case .exposure: Noise(brightness: true, color: true, through: ["a"])
            default: .unknown
            }
            XCTAssertEqual(noise(), whole, "\(tool)")
            graph.nodes["a"]!.opacity = 0.5
            XCTAssertEqual(noise(), .unknown, "\(tool), at half the opacity")
            graph.nodes["a"]!.opacity = 1
            graph = TestGraphs.masking("a", from: .photo, in: graph)
            XCTAssertEqual(noise(), .unknown, "\(tool), masked")
            graph.nodes["a"]!.enabled = false
            XCTAssertEqual(noise(), .known, "\(tool), off")
        }
    }

    /// Denoise's settings say which noise it works on. The other's is as known as before.
    func testDenoiseLeavesWhatItDoesntWorkOnKnown() {
        func check(_ tools: [any Tool], _ brightness: Bool, _ color: Bool, through: [NodeID] = [], problems: [NodeID] = [], line: UInt = #line) {
            let checked = Self.graph(tools).check(photo: PictureType(.color(.display)))
            XCTAssertEqual(checked.types[.output]!.noise, PictureType.Noise(brightness: brightness, color: color, through: through), line: line)
            XCTAssertEqual(checked.problems, problems.map { GraphProblem(node: $0, kind: .unknownNoise) }, line: line)
        }
        var none = Self.denoise(1, 1)
        none.strength = 0
        check([Self.denoise(0, 0)], true, true)
        check([none], true, true)
        check([Self.denoise(0, 0.5)], true, false)
        check([Self.denoise(0.5, 0)], false, true)
        check([Self.denoise(0.5, 0.5)], false, false)
        check([Self.denoise(0, 0.5), Self.exposure(1), FlipModule(), Self.exposure(1), Self.denoise(0, 0)], true, false, through: ["n1", "n3"])
        check([Self.denoise(0, 0.5), Self.exposure(1), Self.denoise(0.5, 0)], false, false)
        check([Self.denoise(0, 0.5), Self.denoise(0.5, 0.5)], false, false, problems: ["n1"])
        check([SigmoidModule.smooth, Self.denoise(0.5, 0)], false, false, problems: ["n1"])
        check([SigmoidModule.smooth, Self.denoise(0, 0)], false, false)
    }

    /// Any tools in any order, on, off or not quite opaque, against going through them by hand.
    /// What's planned follows it: which Denoise runs, with which half, and what the notes say.
    func testAnyOrder() {
        let all: [any Tool] = [Self.exposure(1), FlipModule(), TestGraphs.cropped, SharpenModule(), Self.denoise(0.5, 0.5), Self.denoise(0, 0.5), Self.denoise(0.5, 0)]
        var random = SeededRandom(162), ran = [0, 0, 0]
        for trial in 0..<500 {
            let tools: [any Tool] = (0..<Int.random(in: 1...6, using: &random)).map { _ in all.randomElement(using: &random)! }
            var graph = Self.graph(tools), known = PictureType.Noise.known, want: [(NodeID, DenoiseModule)] = [], left: [RenderNote.Kind] = []
            for (i, tool) in tools.enumerated() {
                let id = NodeID("n\(i)")
                graph.nodes[id]!.enabled = Int.random(in: 0..<6, using: &random) > 0
                graph.nodes[id]!.opacity = Int.random(in: 0..<6, using: &random) > 0 ? 1 : 0.5
                guard graph.nodes[id]!.enabled else { continue }
                if let denoise = tool as? DenoiseModule {
                    let runs = Self.denoise(known.brightness ? denoise.luminance : 0, known.color ? denoise.color : 0)
                    if runs.isActive { want.append((id, runs)) }
                    if runs != denoise { left.append(runs.isActive ? .partial : .moduleMissing) }
                    known.brightness = known.brightness && denoise.luminance == 0
                    known.color = known.color && denoise.color == 0
                } else if tool is SharpenModule || graph.nodes[id]!.opacity < 1 {
                    known = .unknown
                } else if tool is ExposureModule {
                    known.through.append(id)
                }
                if !known.brightness, !known.color { known = .unknown }
            }
            let what = "trial \(trial): \(tools.map { type(of: $0).tool })"
            XCTAssertEqual(graph.check().types[.output]!.noise, known, what)
            let plan = Pipeline.plan(graph), steps = plan.steps.filter { $0.module is DenoiseModule }
            XCTAssertEqual(steps.map(\.node), want.map(\.0), what)
            XCTAssertEqual(steps.map { $0.module as? DenoiseModule }, want.map(\.1), what)
            XCTAssertEqual(plan.notes.map(\.kind), left, what)
            ran[0] += want.count
            ran[1] += left.filter { $0 == .partial }.count
            ran[2] += left.filter { $0 == .moduleMissing }.count
        }
        XCTAssertTrue(ran.allSatisfy { $0 > 20 }, "\(ran)")
    }

    // MARK: The picture

    func testDenoiseAfterExposureIsAsBeforeIt() {
        let denoise = Self.denoise(1, 0.5)
        for ev in [-2, 2, 4] as [Float] {
            let exposure = Self.exposure(ev), gain = exposure.gain(Self.context)
            let before = render([denoise, exposure])
            XCTAssertLessThan(difference(render([exposure, denoise]), before, gain: gain), 1e-6, "\(ev) EV")
            XCTAssertLessThan(difference(render([Self.exposure(ev - 1), FlipModule(orientation: 0), Self.exposure(1), denoise]), before, gain: gain), 1e-6, "in two, \(ev) EV")
            XCTAssertGreaterThan(difference(render([exposure]), before, gain: gain), 0.005, "it does something")
        }
    }

    /// Taking black off moves the light that the noise goes by. Denoise judges color against
    /// brightness, so it's only close to being before it: in brightness, just as close.
    func testDenoiseAfterABlackLevel() {
        let exposure = Self.exposure(2, black: 0.002), gain = exposure.gain(Self.context)
        XCTAssertLessThan(difference(render([exposure, Self.denoise(1, 0)]), render([Self.denoise(1, 0), exposure]), gain: gain), 1e-5)
        XCTAssertLessThan(difference(render([exposure, Self.denoise(1, 0.5)]), render([Self.denoise(1, 0.5), exposure]), gain: gain), 0.003)
        let carried = exposure.carry(Self.context.noise!, context: Self.context).at(scale: 0.5), noise = Self.context.noise!.at(scale: 0.5)
        for x in [0.02, 0.3] as [Float] {
            XCTAssertEqual(carried.variance(level: 1, channel: 0, mu: (x - 0.002) * gain) / (gain * gain * noise.variance(level: 1, channel: 0, mu: x)), 1, accuracy: 1e-3)
        }
    }

    func testColorThenLuminanceIsBothAtOnce() {
        let both = render([Self.denoise(1, 0.5)])
        XCTAssertLessThan(difference(render([Self.denoise(0, 0.5), Self.denoise(1, 0)]), both), 1e-6)
        let exposure = Self.exposure(2)
        XCTAssertLessThan(difference(render([Self.denoise(0, 0.5), exposure, Self.denoise(1, 0)]), render([Self.denoise(1, 0.5), exposure]), gain: 4), 1e-6)
    }

    /// Luminance alone needs no brightness for color to go by, and leaves color as it is: the same
    /// as with next to no color noise reduction, which does. It looks half as far.
    func testLuminanceAloneTakesOnePass() {
        let alone = Self.denoise(1, 0), both = Self.denoise(1, 1e-4)
        XCTAssertLessThan(difference(render([alone]), render([both])), 1e-6)
        XCTAssertGreaterThan(difference(render([alone]), Self.photo.noisy), 0.005, "it does something")
        XCTAssertEqual(2 * alone.reach(longEdge: 1000), both.reach(longEdge: 1000))
    }

    func testAfterAToneCurveItDoesntRun() {
        for (tools, detail) in [
            ([SigmoidModule.smooth, Self.denoise(1, 0.5)], "the tools before it changed the noise in ways it can't follow; skipped"),
            ([SigmoidModule.smooth, Self.denoise(0, 0.5)], "the tools before it changed the noise in ways it can't follow; skipped"),
        ] as [([any Tool], String)] {
            let result = Pipeline.render(Self.photo.noisy, graph: Self.graph(tools), context: Self.context)
            XCTAssertEqual(result.notes.map(\.detail), [detail])
            assertIdentical(result.image, render([SigmoidModule.smooth]))
        }
        // Half of it: what an earlier Denoise left alone.
        for (first, half, detail) in [
            (Self.denoise(1, 0), Self.denoise(0, 0.5), "the tools before it changed the luminance noise in ways it can't follow; only color noise is reduced"),
            (Self.denoise(0, 1), Self.denoise(0.5, 0), "the tools before it changed the color noise in ways it can't follow; only luminance noise is reduced"),
        ] {
            let result = Pipeline.render(Self.photo.noisy, graph: Self.graph([first, Self.denoise(0.5, 0.5)]), context: Self.context)
            XCTAssertEqual(result.notes.map(\.detail), [detail])
            assertIdentical(result.image, render([first, half]))
        }
        XCTAssertEqual(Pipeline.plan(Self.graph([SigmoidModule.smooth, Self.denoise(0, 0)])).notes, [], "it had nothing to do")
    }

    /// The balance that stands for darktable's blue mapping is a part of the decode, so Denoise
    /// runs after it, as it always has.
    func testBlueMappingKeepsDenoise() {
        let items = EditHistory.defaults(isRaw: true).items + [DarktableGraphTests.colorin(blueMapping: true)]
        let graph = EditGraph(darktable: EditHistory(items: items), isRaw: true), plan = Pipeline.plan(graph)
        XCTAssertEqual(plan.steps.prefix(2).map { "\(type(of: $0.module))" }, ["ColorCalibrationModule", "DenoiseModule"])
        XCTAssertFalse(plan.notes.contains { $0.instance.operation == DenoiseModule.operation })
    }

    /// A zoomed-in piece is as the whole photo is, wherever Denoise is, and whether it runs or not.
    func testAZoomedInPieceMatches() throws {
        let denoise = Self.denoise(1, 0.5), color = Self.denoise(0, 0.5), luminance = Self.denoise(1, 0)
        for (name, tools, run) in [
            ("exposure first", [TestGraphs.bright, denoise], 1),
            ("cropped first", [TestGraphs.bright, TestGraphs.cropped, denoise], 1),
            ("straightened first", [TestGraphs.turned, denoise, TestGraphs.bright], 0),
            ("straightened after a crop", [TestGraphs.cropped, denoise, TestGraphs.turned], 1),
            ("two, straightened after a crop", [TestGraphs.cropped, color, luminance, TestGraphs.turned], 2),
            ("two around a crop", [color, TestGraphs.cropped, TestGraphs.bright, luminance, TestGraphs.turned], 2),
        ] as [(String, [any Tool], Int)] {
            let graph = Self.graph(tools)
            let layout = try XCTUnwrap(RegionRender.layout(sourceWidth: 256, sourceHeight: 160, plan: Pipeline.plan(graph), context: Self.context,
                                                           region: NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), scale: 1))
            let piece = RegionRender.prepare(cutOut: RegionRender.cutOut(Self.photo.noisy, layout), layout: layout, graph: graph, context: Self.context)
            for plan in [Pipeline.plan(graph), piece.plan { Pipeline.plan($0, for: $1) }] {
                XCTAssertEqual(plan.steps.filter { $0.module is DenoiseModule }.count, run, name)
            }
            try assertRegionMatches(graph, tolerance: 2e-3, name, isSmall: false)
        }
    }

    // MARK: The panels

    /// A slider is there where it does something, whatever the order.
    func testThePanelShowsWhatsKnown() {
        func shown(_ graph: EditGraph, _ context: RenderContext = Self.context) -> [String] {
            let tools = UsableTools(graph, photo: context)
            XCTAssertEqual(tools.canUse(.denoise), EditControls.controls(of: .denoise).contains(where: tools.canUse))
            return EditControls.controls(of: .denoise).filter(tools.shows).map { String($0.id.split(separator: ".")[1]) }.sorted()
        }
        let both = ["color", "luminance"]
        XCTAssertEqual(shown(.defaults(isRaw: true)), both)
        XCTAssertEqual(shown(EditGraph()), both, "one that isn't there yet")
        XCTAssertEqual(shown(.defaults(isRaw: false), Self.context.with { $0.sceneReferred = false }), [])

        var graph = TestGraphs.graph([Self.denoise(0.5, 0.5), TestGraphs.bright, SigmoidModule.smooth])
        graph.rewire(["exposure", "denoise", "tone_mapping"])
        XCTAssertEqual(shown(graph), both)
        graph.rewire(["tone_mapping", "denoise", "exposure"])
        XCTAssertEqual(shown(graph), [])
        XCTAssertFalse(UsableTools(graph, photo: Self.context).isChanged(.denoise, in: graph, from: .defaults(isRaw: true)) &&
                       UsableTools(graph, photo: Self.context).canUse(.denoise))
        graph.nodes["first"] = TestGraphs.node(Self.denoise(0, 1))
        graph.rewire(["first", "denoise", "exposure"])
        XCTAssertEqual(shown(graph), ["luminance"])
        XCTAssertEqual(shown(graph, Self.context.with { $0.isGray = true }), ["luminance"])
    }
}

extension EditHistory {
    /// Without Denoise, if one of them now does something else than before #162, because it isn't
    /// first: nil if none does. What's left has to look as it did.
    func withoutLateDenoise(isRaw: Bool) -> EditHistory? {
        let graph = EditGraph(darktable: self, isRaw: isRaw), takes = graph.check().takes
        guard graph.path().contains(where: { graph.nodes[$0]?.tool == .denoise && graph.isEnabled($0) && takes[$0]!.noise != .known }) else { return nil }
        var history = self
        for i in history.items.indices where history.items[i].operation == DenoiseModule.operation { history.items[i].enabled = false }
        return history
    }
}
