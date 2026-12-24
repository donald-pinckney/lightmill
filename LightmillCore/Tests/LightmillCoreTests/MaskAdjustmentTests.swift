@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// A mask's own adjustments: adding, changing, switching off and deleting them, on one device
/// and between two.
final class MaskAdjustmentTests: XCTestCase {
    static let sky = NodeID.random(.linearGradient, at: Date(timeIntervalSince1970: 1_790_000_000))
    static let face = NodeID.random(.radialGradient, at: Date(timeIntervalSince1970: 1_790_000_100))
    static let context = RenderContext().with { ($0.asShotIlluminant, $0.exposureBias, $0.highlightPreservation) = (WhiteBalance(kelvin: 4200, tint: 12).xy, 0.7, 1) }
    static let photo = GraphRenderTests.smooth(width: 90, height: 60)

    static func render(_ graph: EditGraph, _ context: RenderContext = context) -> RenderResult { Pipeline.render(photo, graph: graph, context: context) }

    static func control(_ id: String, in mask: NodeID = sky) -> EditControl { EditControls.controls(ofMask: mask).first { $0.id == id }! }

    /// A raw's edit with a mask on its left half.
    static func masked(isRaw: Bool = true) -> EditDocument {
        var document = EditDocument(isRaw: isRaw)
        document.change { $0.update(GradientMaskTests.linear(SIMD2(0.3, 0.5), SIMD2(0.7, 0.5)), of: sky) }
        return document
    }

    static func set(_ id: String, _ value: Float, in mask: NodeID = sky, _ document: inout EditDocument) {
        let control = control(id, in: mask)
        document.change(control.node) { control.set(value, in: &$0, context: context) }
    }

    // MARK: Ids

    /// They're stored, and are how two devices mean the same node.
    func testIDs() {
        XCTAssertEqual(NodeID(.exposure, in: "linear_gradient-1").rawValue, "exposure@linear_gradient-1")
        for mask in [Self.sky, "a@b", "x#1", ""] as [NodeID] { XCTAssertEqual(NodeID(.colorMixer, in: mask).mask, mask) }
        for id in [NodeID(.exposure), "exposure#1", .random(.exposure), .photo, .output] { XCTAssertNil(id.mask) }
        for tool in ModuleRegistry.tools { XCTAssertNil(tool.tool.rawValue.range(of: "[^a-z_]", options: .regularExpression)) }
        // A UUID of version 7, by when it was made.
        XCTAssertNotNil(Self.sky.rawValue.range(of: "^linear_gradient-[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression), "\(Self.sky)")
        XCTAssertTrue(NodeID.random(.exposure, at: Date(timeIntervalSince1970: 0)).rawValue.hasPrefix("exposure-00000000-0000-7"))
        XCTAssertTrue(NodeID.random(.exposure, at: Date(timeIntervalSince1970: 1_645_557_742)).rawValue.hasPrefix("exposure-017f22e2-79b0-7"), "RFC 9562's example")
        XCTAssertNotEqual(NodeID.random(.exposure), NodeID.random(.exposure))
        XCTAssertLessThan(Self.sky.rawValue.dropFirst(15), Self.face.rawValue.dropFirst(15))
        // The photo's own tool comes first, then others of it, and those in masks last.
        XCTAssertEqual([NodeID(.exposure, in: Self.sky), .random(.exposure), "exposure#1", "exposure"].sorted().map(\.mask), [nil, nil, nil, Self.sky])
    }

    func testMasksAreNamedInTheOrderTheyWereAdded() {
        var graph = EditGraph.defaults(isRaw: true)
        XCTAssertEqual(graph.masks, [])
        graph.update(RadialGradientModule(), of: Self.face)
        graph.update(LinearGradientModule(), of: Self.sky)
        XCTAssertEqual(graph.masks, [PhotoMask(id: Self.sky, tool: .linearGradient, name: "Linear 1", isEnabled: true),
                                     PhotoMask(id: Self.face, tool: .radialGradient, name: "Radial 2", isEnabled: true)])
        graph.delete(Self.sky)
        graph.setEnabled(false, Self.face)
        XCTAssertEqual(graph.masks, [PhotoMask(id: Self.face, tool: .radialGradient, name: "Radial 2", isEnabled: false)])
        graph.nodes[Self.face]!.name = "Face"
        XCTAssertEqual(graph.masks.map(\.name), ["Face"])
    }

    // MARK: Adjusting

    /// A mask alone changes nothing. Its tools start neutral, whatever the camera did, and go
    /// right after the photo's own.
    func testEveryControlStartsAtNothing() {
        let plain = Self.render(.defaults(isRaw: true))
        var document = Self.masked()
        assertIdentical(Self.render(document.graph).image, plain.image)
        XCTAssertEqual(document.graph.path(), Base.standard(1).nodes)
        let controls = EditControls.controls(ofMask: Self.sky)
        XCTAssertEqual(Set(controls.map(\.tool)), Set(EditControls.maskTools))
        XCTAssertEqual(Set(controls.map(\.id)).count, controls.count)
        for control in controls {
            var graph = document.graph
            let start = control.value(in: graph, context: Self.context)
            XCTAssertEqual(start, control.defaultValue, control.id)
            XCTAssertTrue(control.range.contains(start), control.id)
            control.set(start, in: &graph, context: Self.context)
            XCTAssertTrue(graph.isEnabled(control.node), control.id)
            let path = graph.path()
            XCTAssertEqual(path.firstIndex(of: control.node), path.firstIndex(of: NodeID(control.tool))! + 1, control.id)
            let result = Self.render(graph)
            assertIdentical(result.image, plain.image, control.id)
            XCTAssertEqual(result.notes, plain.notes, control.id)
            // Away from there it's what it was set to.
            let value = start < control.range.upperBound ? control.range.upperBound : control.range.lowerBound
            control.set(value, in: &graph, context: Self.context)
            XCTAssertEqual(control.value(in: graph, context: Self.context), value, accuracy: 0.01, control.id)
            control.reset(in: &graph, to: document.start, context: Self.context)
            assertIdentical(Self.render(graph).image, plain.image, control.id)
        }
        // Switched on without a slider, or reset, it's the same.
        for tool in EditControls.maskTools {
            let node = NodeID(tool, in: Self.sky)
            document.change { $0.setEnabled(true, node) }
            assertIdentical(Self.render(document.graph).image, plain.image, tool.rawValue)
            document.reset([node])
            XCTAssertFalse(document.graph.isEnabled(node))
        }
    }

    /// The mask's Exposure is the photo's plus that much where the mask is, and nothing outside.
    func testAdjustsOnlyInsideTheMask() {
        var document = Self.masked(isRaw: false)
        let plain = Self.render(document.graph).image
        Self.set("exposure.exposure", 1, &document)
        let image = Self.render(document.graph).image
        for y in [5, 40] {
            XCTAssertEqual(image.rgb(3, y).x, plain.rgb(3, y).x * 2, accuracy: 1e-5)
            XCTAssertEqual(image.rgb(86, y), plain.rgb(86, y))
        }
    }

    /// The Tone Equalizer isn't offered in a mask, but works in one that has it.
    func testAToolThatIsntOffered() {
        var document = Self.masked(isRaw: false), zones = ToneEqualizerModule()
        let plain = Self.render(document.graph).image, node = NodeID(.toneEqualizer, in: Self.sky)
        zones.gains = Array(repeating: 1, count: 9)
        document.change(node) { $0.update(zones, of: node) }
        let image = Self.render(document.graph).image
        XCTAssertGreaterThan(image.rgb(3, 30).x, plain.rgb(3, 30).x * 1.5)
        XCTAssertEqual(image.rgb(86, 30), plain.rgb(86, 30))
        XCTAssertFalse(EditControls.controls(ofMask: Self.sky).contains { $0.tool == .toneEqualizer })
    }

    /// Warmer by the same amount, whatever the light of the photo.
    func testWhiteBalanceIsFromTheRestOfThePhoto() {
        var warm = Self.masked(), changes: [SIMD3<Float>] = []
        Self.set("color_calibration.temperature", 50, &warm)
        let node = NodeID(.colorCalibration, in: Self.sky)
        XCTAssertEqual(warm.graph.settings(ColorCalibrationModule.self, of: node).whiteBalance(context: Self.context).kelvin, 1e6 / (1e6 / WhiteBalance(xy: RGBSpace.d65).kelvin - 50), accuracy: 1)
        for kelvin in [2800, 5000, 9000] as [Double] {
            let context = Self.context.with { $0.asShotIlluminant = WhiteBalance(kelvin: kelvin, tint: 0).xy }
            // The photo as it is before tone mapping.
            var before = Self.masked(), after = warm
            before.change { $0.setEnabled(false, "tone_mapping") }
            after.change { $0.setEnabled(false, "tone_mapping") }
            let ratio = Self.render(after.graph, context).image.rgb(2, 30) / Self.render(before.graph, context).image.rgb(2, 30)
            XCTAssertGreaterThan(ratio.x, 1.02); XCTAssertLessThan(ratio.z, 0.95)
            changes.append(warm.graph.settings(ColorCalibrationModule.self, of: node).matrix(context: context) * SIMD3(repeating: 0.5))
        }
        XCTAssertEqual(changes[0], changes[1]); XCTAssertEqual(changes[1], changes[2])

        // Each keeps the other, and both ways round.
        for (id, sign) in [("temperature", SIMD3<Float>(1, 0, -1)), ("tint", SIMD3(1, -1, 1))] {
            for value in [-100, -37, 1, 100] as [Float] {
                var document = Self.masked()
                let other = id == "tint" ? "temperature" : "tint"
                Self.set("color_calibration.\(other)", 20, &document)
                Self.set("color_calibration.\(id)", value, &document)
                XCTAssertEqual(Self.control("color_calibration.\(other)").value(in: document.graph, context: Self.context), 20, accuracy: 0.05)
                XCTAssertEqual(Self.control("color_calibration.\(id)").value(in: document.graph, context: Self.context), value, accuracy: 0.05)
                Self.set("color_calibration.\(other)", 0, &document)
                let gray = document.graph.settings(ColorCalibrationModule.self, of: node).matrix(context: Self.context) * SIMD3(repeating: 0.5) - 0.5
                for i in 0..<3 where sign[i] != 0 { XCTAssertEqual(gray[i] > 0, sign[i] * value > 0, "\(id) \(value), \(i)") }
                Self.set("color_calibration.\(id)", 0, &document)
                XCTAssertEqual(document.graph.settings(ColorCalibrationModule.self, of: node).matrix(context: Self.context), .identity)
            }
        }
    }

    /// On a gray photo a mask shows what the photo's own tools would, and a tint in it is color.
    func testUsableToolsInAMask() {
        let gray = Self.context.with { $0.isGray = true }
        var document = Self.masked()
        for photo in [gray, Self.context] {
            let tools = UsableTools(document.graph, photo: photo)
            let hidden = EditControls.controls(ofMask: Self.sky).filter { !tools.shows($0) }
            XCTAssertEqual(Set(hidden.map(\.tool)), photo.isGray ? [.colorCalibration, .colorMixer, .denoise] : [.denoise])
            XCTAssertEqual(hidden.filter { $0.tool == .denoise }.map(\.id), ["denoise.color"], "the photo's own takes that")
        }
        Self.set("color_calibration.temperature", 80, &document)
        assertIdentical(Self.render(document.graph, gray).image, Self.render(.defaults(isRaw: true), gray).image)
    }

    // MARK: Denoise

    /// A slider is there for the noise that's still in the picture: what neither the photo's own
    /// Denoise takes out, nor an earlier mask's.
    func testWhichNoiseAMaskCanReduce() {
        func offered(_ graph: EditGraph, _ photo: RenderContext = Self.context, in mask: NodeID = Self.sky) -> [String] {
            let tools = UsableTools(graph, photo: photo)
            return EditControls.controls(ofMask: mask).filter { $0.tool == .denoise && tools.shows($0) }.map(\.id)
        }
        let luminance = "denoise.luminance", color = "denoise.color"
        var document = Self.masked()
        XCTAssertEqual(offered(document.graph), [luminance], "a raw as it starts")
        XCTAssertEqual(offered(document.graph, Self.context.with { $0.isGray = true }), [luminance])
        for (own, want) in [((0, 0), [luminance, color]), ((0.5, 0), [color]), ((0.5, 0.5), [])] as [((Float, Float), [String])] {
            var graph = document.graph
            graph.update(PictureNoiseTests.denoise(own.0, own.1))
            XCTAssertEqual(Set(offered(graph)), Set(want), "\(own)")
            graph.setEnabled(false, "denoise")
            XCTAssertEqual(Set(offered(graph)), [luminance, color], "off")
        }
        XCTAssertEqual(offered(Self.masked(isRaw: false).graph, Self.context.with { $0.sceneReferred = false }), [], "a JPEG")

        // Its own slider stays while it's used. A later mask's is gone.
        document.change { $0.update(RadialGradientModule(), of: Self.face) }
        XCTAssertEqual(offered(document.graph, in: Self.face), [luminance])
        Self.set(luminance, 0.5, &document)
        XCTAssertEqual(offered(document.graph), [luminance])
        XCTAssertEqual(offered(document.graph, in: Self.face), [])
        document.change { $0.setEnabled(false, Self.sky) }
        XCTAssertEqual(offered(document.graph, in: Self.face), [luminance], "that mask is off")

        // Right after the photo's own, wherever darktable's order has that.
        for (order, want) in [(["exposure", "denoise", "tone_mapping"], [luminance]), (["exposure", "tone_mapping", "denoise"], [])] as [([NodeID], [String])] {
            var graph = TestGraphs.graph([PictureNoiseTests.denoise(0, 0.5), TestGraphs.bright, SigmoidModule.smooth])
            graph.rewire(order)
            graph.update(LinearGradientModule(), of: Self.sky)
            XCTAssertEqual(offered(graph), want, "\(order)")
            Self.control(luminance).set(0.5, in: &graph, context: Self.context)
            let path = graph.path()
            XCTAssertEqual(path.firstIndex(of: NodeID(.denoise, in: Self.sky)), path.firstIndex(of: "denoise")! + 1)
        }
    }

    /// Where the mask is, it's as if the photo's own Denoise had done both. Outside, nothing changes.
    func testReducesNoiseOnlyInsideTheMask() {
        let photo = PictureNoiseTests.photo.noisy, context = PictureNoiseTests.context.with { $0.fileOrientation = 0 }
        func render(_ graph: EditGraph) -> RenderResult { Pipeline.render(photo, graph: graph, context: context) }
        var document = Self.masked(), both = Self.masked()
        document.change { $0.setEnabled(false, "sharpening") } // It looks across the mask's edge.
        both.change { $0.setEnabled(false, "sharpening"); $0.update(PictureNoiseTests.denoise(0.8, 0.5)) }
        let plain = render(document.graph).image, all = render(both.graph)
        Self.set("denoise.luminance", 0.8, &document)
        let result = render(document.graph)
        XCTAssertEqual(result.notes, all.notes)
        var inside: Float = 0, change: Float = 0
        for y in 0..<photo.height {
            for x in 0..<70 {
                let d = result.image.rgb(x, y) - all.image.rgb(x, y), e = result.image.rgb(x, y) - plain.rgb(x, y)
                inside = max(inside, d.max(), -d.min()); change = max(change, e.max(), -e.min())
            }
            for x in 185..<photo.width { XCTAssertEqual(result.image.rgb(x, y), plain.rgb(x, y)) }
        }
        XCTAssertLessThan(inside, 1e-5)
        XCTAssertGreaterThan(change, 0.001)

        // Once the photo's own takes the luminance noise out, the mask's has none to take.
        document.change("denoise") { $0.update(PictureNoiseTests.denoise(0.8, 0.5)) }
        let after = render(document.graph)
        assertIdentical(after.image, all.image)
        XCTAssertEqual(after.notes.map(\.kind), all.notes.map(\.kind) + [.moduleMissing])
    }

    func testAZoomedInPieceWithLessNoise() throws {
        for warps in [[], [TestGraphs.turned]] as [[any Tool]] {
            var graph = TestGraphs.graph(warps + [PictureNoiseTests.denoise(0, 0.5), TestGraphs.bright, TestGraphs.cropped])
            graph.update(GradientMaskTests.linear(SIMD2(0.2, 0.3), SIMD2(0.8, 0.6)), of: Self.sky)
            Self.control("denoise.luminance").set(0.8, in: &graph, context: Self.context)
            try assertRegionMatches(graph, tolerance: 2e-3, "\(warps.count) warps")
            guard let turn = graph.path().first(where: { graph.nodes[$0]?.tool == .rotatePerspective }) else { continue }
            // Both of them between Crop and Rotate & Perspective.
            let rest = graph.path().filter { $0 != turn && $0 != "crop" }, denoised = rest.lastIndex { graph.nodes[$0]?.tool == .denoise }! + 1
            graph.rewire(["crop"] + rest[..<denoised] + [turn] + rest[denoised...])
            XCTAssertEqual(Pipeline.plan(graph).steps.filter { $0.module is DenoiseModule }.count, 2)
            try assertRegionMatches(graph, tolerance: 2e-3, "after a crop")
        }
    }

    // MARK: Undo, switching off, deleting

    func testEachChangeIsOneStep() {
        var document = EditDocument(isRaw: true), states = [document.graph]
        func step(_ change: (inout EditDocument) -> Void) {
            change(&document)
            states.append(document.graph)
        }
        step { $0.change { $0.update(LinearGradientModule(), of: Self.sky) } }
        step { d in for x in 1...5 { d.change(Self.sky) { $0.update(GradientMaskTests.linear(SIMD2(Float(x) / 10, 0), SIMD2(0.5, 0.9)), of: Self.sky) } } }
        step { d in for ev in 1...5 { Self.set("exposure.exposure", Float(ev) / 2, &d) } }
        step { d in for v in 1...5 { Self.set("highlights_shadows.shadows", Float(v) / 5, &d) } }
        step { $0.change { $0.setEnabled(false, Self.sky) } }
        step { $0.change { $0.setEnabled(true, Self.sky) } }
        step { $0.change { $0.nodes[Self.sky]!.name = "Sky" } }
        step { $0.change { $0.delete(Self.sky) } }
        XCTAssertEqual(document.steps.count, states.count - 1)
        for state in states.dropLast().reversed() { document.undo(); XCTAssertEqual(document.graph, state) }
        XCTAssertFalse(document.canUndo)
        for state in states.dropFirst() { document.redo(); XCTAssertEqual(document.graph, state) }
        XCTAssertFalse(document.canRedo)
    }

    func testOffAndDeletedMasksDoNothing() {
        let plain = Self.render(.defaults(isRaw: true))
        var document = Self.masked()
        for id in ["exposure.exposure", "local_contrast.detail", "color_mixer.blue.saturation"] { Self.set(id, 1.5, &document) }
        let on = document.graph, image = Self.render(on).image
        XCTAssertNotEqual(image.pixels, plain.image.pixels)
        func assertPlain(_ graph: EditGraph, _ what: String) {
            let result = Self.render(graph)
            assertIdentical(result.image, plain.image, what)
            XCTAssertEqual(result.notes, plain.notes, what)
        }
        document.change { $0.setEnabled(false, Self.sky) }
        assertPlain(document.graph, "off")
        XCTAssertFalse(document.graph.isEnabled(Self.sky))
        document.change { $0.setEnabled(true, Self.sky) }
        XCTAssertEqual(document.graph, on)
        document.change { $0.delete(Self.sky) }
        assertPlain(document.graph, "deleted")
        XCTAssertEqual(document.graph.masks, [])
        document.undo()
        assertIdentical(Self.render(document.graph).image, image)
        document.resetAll()
        XCTAssertEqual(document.graph, .defaults(isRaw: true))
    }

    /// A mask that isn't used yet stays off the picture's path, also when a change to it is undone
    /// after another device has changed the edit's links.
    func testAMaskIsNeverOnThePath() {
        var document = Self.masked()
        document.change(Self.sky) { $0.update(GradientMaskTests.linear(SIMD2(0.2, 0), SIMD2(1, 1)), of: Self.sky) }
        document.change { $0.insert(TestGraphs.node(TestGraphs.bright), as: "exposure#1") }
        document.undo()
        document.undo()
        document.redo()
        XCTAssertFalse(document.graph.path().contains(Self.sky))

        // The links are changed by another device after Reset All, and it's undone: what comes
        // back still works through its mask.
        var other = Self.masked()
        Self.set("exposure.exposure", 2, &other)
        other.resetAll()
        var graph = other.graph
        graph.insert(TestGraphs.node(TestGraphs.bright), as: "exposure#1")
        for step in other.steps.reversed().prefix(1) { graph = step.reversed.applied(to: graph) }
        XCTAssertEqual(graph.masks.count, 1)
        XCTAssertTrue(graph.links.contains(Link(from: Self.sky, to: NodeID(.exposure, in: Self.sky), input: Link.mask)))
        XCTAssertFalse(graph.path().contains(Self.sky))
    }

    // MARK: Other photos and darktable

    func testPasteLeavesMasksAlone() {
        var from = Self.masked(), to = EditDocument(isRaw: true)
        Self.set("exposure.exposure", 2, &from)
        from.change("exposure") { $0.update(TestGraphs.bright) }
        var bright = EditDocument(isRaw: true)
        bright.change("exposure") { $0.update(TestGraphs.bright) }
        to.paste(from.graph)
        XCTAssertEqual(to.graph, bright.graph, "from a photo with a mask")
        var own = Self.masked()
        Self.set("sharpening.amount", 2, &own)
        let before = own.graph
        own.paste(bright.graph)
        XCTAssertEqual(own.graph.links, before.links)
        for id in [Self.sky, NodeID(.sharpening, in: Self.sky)] { XCTAssertEqual(own.graph.nodes[id], before.nodes[id], "to a photo with a mask") }
        XCTAssertEqual(own.graph.settings(ExposureModule.self), TestGraphs.bright)
        // Between two photos that have the same mask, each keeps its own.
        let kept = own.graph
        own.paste(from.graph)
        XCTAssertEqual(own.graph, kept)
    }

    func testDarktableGetsThemSwitchedOff() {
        func details(_ document: EditDocument) -> [String] { document.graph.forDarktable().notes.map(\.detail) }
        let plain = EditDocument(isRaw: true).graph.forDarktable()
        var document = Self.masked()
        XCTAssertEqual(details(document), plain.notes.map(\.detail), "a mask alone")
        Self.set("exposure.exposure", 1, &document)
        let off = "its mask isn't written for darktable, so it's switched off there"
        let written = document.graph.forDarktable()
        XCTAssertEqual(written.notes.map(\.detail), [off])
        XCTAssertEqual(written.history.items.count, plain.history.items.count + 1)
        XCTAssertEqual(written.history.items.last { $0.operation == "exposure" }?.enabled, false)
        document.change { $0.setEnabled(false, Self.sky) }
        XCTAssertEqual(details(document), [], "off here too")
        XCTAssertEqual(document.graph.forDarktable().history.items.last { $0.operation == "exposure" }?.enabled, false)
        document.change { $0.delete(Self.sky) }
        XCTAssertEqual(document.graph.forDarktable().history, plain.history)
        XCTAssertEqual(details(document), [])
    }

    /// Alpha 5 has no gradients. It leaves out what's in a mask rather than changing the whole
    /// photo, says so, and keeps all of it.
    func testInALightmillWithoutMasks() throws {
        var document = Self.masked()
        for id in ["exposure.exposure", "color_calibration.temperature"] { Self.set(id, 2, &document) }
        let types = ToolType.standard.filter { $0.value.gives != .mask }, context = Self.context
        let plan = PipelinePlan(document.graph, sceneReferred: true, camera: nil, types: types) { types[$0] == nil ? nil : ModuleRegistry.tool(for: $0) }
        let plain = Self.render(.defaults(isRaw: true))
        let result = Pipeline.render(Self.photo, plan: plan, context: context)
        assertIdentical(result.image, plain.image)
        XCTAssertEqual(result.notes.map(\.detail), plain.notes.map(\.detail) + Array(repeating: "its mask can't be used; skipped", count: 2))
        // Its tool put on the path as one that isn't known goes first, where it passes on the photo.
        var graph = document.graph
        graph.nodes[Self.sky]!.tool = ToolID(rawValue: "from_the_future")
        graph.links = graph.links.filter { $0.from != Self.sky }
        graph.insert(graph.nodes[Self.sky]!, as: Self.sky)
        XCTAssertEqual(graph.path().first, Self.sky)
        XCTAssertEqual(try JSONDecoder().decode(EditGraph.self, from: document.graph.json()), document.graph)
    }

    // MARK: Zoomed in

    /// All of a mask's own tools, in the standard order and with Crop before Rotate & Perspective.
    func testAZoomedInPieceMatches() throws {
        var graph = TestGraphs.graph([TestGraphs.turned, FlipModule(orientation: 6), TestGraphs.bright, TestGraphs.cropped, SigmoidModule.smooth])
        graph.update(GradientMaskTests.radial(SIMD2(0.45, 0.5), rotation: 15), of: Self.face)
        for control in EditControls.controls(ofMask: Self.face) {
            control.set(control.defaultValue + 0.3 * (control.range.upperBound - control.defaultValue), in: &graph, context: Self.context)
        }
        let path = graph.path(), own = path.filter { $0.mask == Self.face }
        XCTAssertEqual(own.count, EditControls.maskTools.count)
        let geometry: Set<NodeID> = ["rotate_perspective", "orientation", "crop"], rest = path.filter { !geometry.contains($0) }
        let cropFirst: [NodeID] = ["crop", "orientation", "rotate_perspective"] + rest
        var between = rest
        between.insert("rotate_perspective", at: 3)
        between = ["crop"] + between + ["orientation"]
        for order in [path, cropFirst, between] {
            graph.rewire(order)
            for id in own { XCTAssertTrue(graph.links.contains(Link(from: Self.face, to: id, input: Link.mask))) }
            try assertRegionMatches(graph, tolerance: 2e-3, "\(order)", isSmall: false)
        }
    }

    // MARK: Two devices

    private typealias Device = EditDocumentTests.Device

    /// Both start with a mask with an Exposure, change it, and sync.
    private func merged(_ a: (inout EditDocument) -> Void, _ b: (inout EditDocument) -> Void, line: UInt = #line) async throws -> EditGraph {
        let (devices, sync) = try await devices("a", "b")
        var document = Self.masked()
        Self.set("exposure.exposure", 1, &document)
        let id = EditDocumentTests.photo.id
        try devices[0].store.save(document, for: id)
        try await sync()
        for (i, device) in devices.enumerated() {
            var document = try device.store.document(for: id)
            if i == 0 { a(&document) } else { b(&document) }
            try device.store.save(document, for: id)
        }
        try await sync()
        let graphs = try devices.map { try $0.store.graph(for: id) }
        XCTAssertEqual(graphs[0], graphs[1], line: line)
        XCTAssertEqual(try graphs[0].json(), try graphs[1].json(), line: line)
        for id in graphs[0].path() where id.mask != nil {
            XCTAssertTrue(graphs[0].links.contains(Link(from: id.mask!, to: id, input: Link.mask)), line: line)
        }
        return graphs[0]
    }

    func testTwoDevices() async throws {
        let exposure = NodeID(.exposure, in: Self.sky), moved = GradientMaskTests.linear(SIMD2(0.1, 0.1), SIMD2(0.2, 0.9))
        func move(_ document: inout EditDocument) { document.change(Self.sky) { $0.update(moved, of: Self.sky) } }
        var graph = try await merged(move) { Self.set("exposure.exposure", 3, &$0) }
        XCTAssertEqual(graph.settings(LinearGradientModule.self, of: Self.sky).start, moved.start)
        XCTAssertEqual(graph.settings(ExposureModule.self, of: exposure).exposure, 3)

        // Both add the same tool, or two.
        graph = try await merged({ Self.set("highlights_shadows.shadows", 0.5, &$0) }) { Self.set("highlights_shadows.shadows", 0.7, &$0) }
        XCTAssertEqual(graph.path().filter { $0.mask != nil }, [exposure, NodeID(.highlightsShadows, in: Self.sky)])
        XCTAssertEqual(graph.settings(HighlightsShadowsModule.self, of: NodeID(.highlightsShadows, in: Self.sky)).shadows, 0.7)
        graph = try await merged({ Self.set("sharpening.amount", 1, &$0) }) { Self.set("highlights_shadows.shadows", 0.7, &$0) }
        XCTAssertEqual(graph.path().filter { $0.mask != nil }, [exposure, NodeID(.highlightsShadows, in: Self.sky), NodeID(.sharpening, in: Self.sky)])

        // One deletes the mask, and the other adjusts it. It stays deleted, unless the mask itself
        // was changed since: then all of it is there.
        let plain = Self.render(.defaults(isRaw: true))
        func delete(_ document: inout EditDocument) { document.change { $0.delete(Self.sky) } }
        for swap in [false, true] {
            func adjust(_ document: inout EditDocument) { Self.set("exposure.exposure", 3, &document); Self.set("sharpening.amount", 1, &document) }
            graph = try await swap ? merged(adjust, delete) : merged(delete, adjust)
            XCTAssertEqual(graph.masks, [])
            let result = Self.render(graph)
            assertIdentical(result.image, plain.image)
            XCTAssertEqual(result.notes, plain.notes)
        }
        graph = try await merged(delete, move)
        XCTAssertEqual(graph.masks.count, 1)
        XCTAssertTrue(graph.isEnabled(exposure))
        // And Reset All on one.
        graph = try await merged({ $0.resetAll() }) { Self.set("sharpening.amount", 1, &$0) }
        assertIdentical(Self.render(graph).image, plain.image)
    }

    func testSavedAndOpened() throws {
        let store = try LightmillStore(path: temporaryDirectory(self).appendingPathComponent("a.db").path, device: "a"), id = EditDocumentTests.photo.id
        try store.addPhoto(EditDocumentTests.photo)
        var document = Self.masked()
        for id in ["exposure.exposure", "color_calibration.tint"] { Self.set(id, 3, &document) }
        document.change { $0.nodes[Self.sky]!.name = "Sky" }
        try store.save(document, for: id)
        var opened = try store.document(for: id)
        XCTAssertEqual(opened.graph, document.graph)
        XCTAssertEqual(opened.graph.masks.map(\.name), ["Sky"])
        while opened.canUndo { opened.undo() }
        XCTAssertEqual(opened.graph, .defaults(isRaw: true))
    }
}
