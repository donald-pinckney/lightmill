@testable import LightmillCore
import LightmillTestSupport
import XCTest

final class GraphTypesTests: XCTestCase {
    let tools = TestGraphs.types

    /// Every standard tool on, in this order.
    private func graph(_ order: [ToolID] = Base.standardTools) -> EditGraph {
        let nodes = order.map { (NodeID($0), testNode(Base.priority(of: $0)!, tool: $0)) }
        return EditGraph(base: .list(nodes.map(\.0)), nodes: Dictionary(uniqueKeysWithValues: nodes))
    }

    /// `node` with a mask made from the picture after `source`.
    private func mask(_ node: NodeID, from source: NodeID, in graph: EditGraph) -> EditGraph {
        var graph = graph
        graph.nodes["mask"] = testNode(0, tool: BrightnessMask.tool)
        graph.connect(source, "mask")
        graph.connect("mask", node, Link.mask)
        return graph
    }

    /// The tools that aren't in the standard pipeline are those that make masks, and Mix.
    func testEveryToolHasAType() {
        XCTAssertEqual(Set(ToolType.standard.keys), Set(ModuleRegistry.tools.map { $0.tool }))
        XCTAssertEqual(Set(ToolType.standard.filter { $0.value.gives != .mask && !$0.value.mixes }.keys), Set(Base.standardTools))
    }

    func testTheStandardPipelineHasNoProblems() {
        let (types, takes, problems) = graph().check(tools: tools)
        XCTAssertEqual(problems, [])
        XCTAssertEqual(types["denoise"], PictureType(.color(.scene)))
        XCTAssertEqual(types["exposure"], PictureType(.color(.scene), frame: ["lens_correction", "rotate_perspective", "orientation"], noise: .unknown))
        XCTAssertEqual(types["color_grading"]?.pixels, .color(.scene))
        XCTAssertEqual(types["tone_mapping"]?.pixels, .color(.display))
        XCTAssertEqual(takes["tone_mapping"]?.pixels, .color(.scene))
        XCTAssertEqual(types[.output], PictureType(.color(.display), frame: ["lens_correction", "rotate_perspective", "orientation", "crop"], noise: .unknown))
    }

    func testFramesFollowTheOrderTheToolsAreIn() {
        let types = graph([.crop, .exposure, .orientation, .rotatePerspective, .lensCorrection]).check().types
        XCTAssertEqual(types["exposure"]?.frame, ["crop"])
        XCTAssertEqual(types[.output]?.frame, ["crop", "orientation", "rotate_perspective", "lens_correction"])
    }

    func testWhatIsOffPassesItsPictureThrough() {
        var g = graph()
        g.nodes["crop"]?.enabled = false
        g.delete("lens_correction")
        g.nodes["tone_mapping"]?.enabled = false
        g.nodes["orientation"] = nil // never touched
        g.nodes["film"] = testNode(5, tool: ToolID(rawValue: "from_the_future"))
        g.insert(g.nodes["film"]!, as: "film")
        let (types, _, problems) = g.check()
        XCTAssertEqual(types[.output], PictureType(.color(.scene), frame: ["rotate_perspective"], noise: .unknown))
        XCTAssertEqual(problems, [])
    }

    func testAGrayPhotoStaysGray() {
        XCTAssertEqual(graph().check(photo: PictureType(.gray(.scene))).types[.output]?.pixels, .gray(.display))
    }

    /// Color Grading's tints are the only thing that gives a gray picture color, each of them.
    func testATintMakesAGrayPhotoColor() {
        let tints = ToolType.standard.flatMap { tool, type in type.tints.map { (tool, $0) } }
        XCTAssertEqual(Set(tints.map(\.1)), Set(ColorBalanceRGBModule.format.map(\.name).filter { $0.hasSuffix(".strength") }))
        for (tool, tint) in tints {
            var g = graph()
            g.nodes[NodeID(tool)]!.settings.values[setting: tint] = .number(0)
            XCTAssertEqual(g.check(photo: PictureType(.gray(.scene))).types[.output]?.pixels, .gray(.display))
            g.nodes[NodeID(tool)]!.settings.values[setting: tint] = .number(0.1)
            let types = g.check(photo: PictureType(.gray(.scene))).types
            XCTAssertEqual(types["exposure"]?.pixels, .gray(.scene))
            XCTAssertEqual(types["color_grading"]?.pixels, .color(.scene))
            XCTAssertEqual(g.check(photo: PictureType(.gray(.scene))).takes["color_grading"]?.pixels, .gray(.scene))
            XCTAssertEqual(types[.output]?.pixels, .color(.display))
            g.nodes[NodeID(tool)]!.enabled = false
            XCTAssertEqual(g.check(photo: PictureType(.gray(.scene))).types[.output]?.pixels, .gray(.display))
        }
    }

    func testASceneToolAfterToneMappingIsNoted() {
        let g = graph([.toneMapping, .crop, .sharpening, .localContrast, .exposure])
        XCTAssertEqual(g.check().problems, [GraphProblem(node: "exposure", kind: .sceneToolAfterToneMapping)])
        // A JPEG is a display's picture from the start, and every tool is offered for it.
        XCTAssertEqual(g.check(photo: PictureType(.color(.display))).problems, [])
        var off = g
        off.nodes["exposure"]?.enabled = false
        XCTAssertEqual(off.check().problems, [])
    }

    func testMasksAndPicturesDontMix() {
        var g = graph()
        g.connect("exposure", "crop", Link.mask)
        XCTAssertEqual(g.check(tools: tools).problems, [GraphProblem(node: "crop", kind: .pictureForMask)])

        g = mask("exposure", from: "orientation", in: graph())
        g.connect("mask", "sharpening")
        XCTAssertEqual(g.check(tools: tools).problems.map(\.kind), [.maskForPicture])
        XCTAssertEqual(g.check(tools: tools).problems.map(\.node), ["sharpening"])
    }

    /// A mask isn't light: no picture tool can take one as its picture, by either input.
    func testAPictureToolCantRunOnAMask() {
        for tool in Base.standardTools {
            for input in [Link.image, Link.mask] {
                var g = mask("exposure", from: "orientation", in: graph())
                g.nodes["on_mask"] = testNode(0, tool: tool)
                g.connect("mask", "on_mask", input)
                XCTAssertEqual(g.check(tools: tools).problems.filter { $0.node == "on_mask" }.map(\.kind).first, .maskForPicture, "\(tool) \(input)")
            }
        }
    }

    /// A tool whose mask is off doesn't run, so it says nothing about the picture either.
    func testAToolWhoseMaskIsOffDoesNothing() {
        var g = TestGraphs.graph([ColorBalanceRGBModule(), DenoiseModule(), SigmoidModule.smooth]), tinted = ColorBalanceRGBModule()
        tinted.shadows.chroma = 0.3
        g.update(tinted)
        for node in ["denoise", "color_grading", "tone_mapping"] as [NodeID] { g = mask(node, from: .photo, in: g) }
        g.connect("mask", "denoise", Link.mask)
        g.connect("mask", "color_grading", Link.mask)
        let photo = PictureType(.gray(.scene))
        XCTAssertEqual(g.check(photo: photo, tools: tools).types[.output], PictureType(.color(.display), noise: .unknown))
        g.nodes["mask"]!.enabled = false
        let off = g.check(photo: photo, tools: tools)
        XCTAssertEqual(off.types[.output], photo)
        XCTAssertEqual(off.problems, ["color_grading", "denoise", "tone_mapping"].map { GraphProblem(node: $0, kind: .pictureForMask) })
    }

    /// It has no light of its own, so one mask fits tools on both sides of tone mapping.
    func testOneMaskFitsBeforeAndAfterToneMapping() {
        var g = mask("color_mixer", from: "crop", in: graph())
        g.connect("mask", "local_contrast", Link.mask)
        XCTAssertEqual(g.check(tools: tools).problems, [])
    }

    /// The point of the types: one mask, on an Exposure before Crop and on one after it.
    func testAMaskedAdjustmentBeforeAndAfterCrop() {
        let before = mask("exposure", from: "orientation", in: graph())
        XCTAssertEqual(before.check(tools: tools).problems, [])
        XCTAssertEqual(before.check(tools: tools).types["mask"], PictureType(.mask, frame: ["lens_correction", "rotate_perspective", "orientation"], noise: .unknown))

        let after = mask("color_mixer", from: "orientation", in: graph())
        XCTAssertEqual(after.check(tools: tools).problems, [GraphProblem(node: "color_mixer", kind: .maskInAnotherFrame(undo: [], apply: ["crop"]))])

        // Drawn on the finished picture, for a tool near the start.
        var late = mask("denoise", from: "lens_correction", in: graph([.denoise, .crop, .toneMapping]))
        late.nodes["lens_correction"] = testNode(2, tool: .lensCorrection)
        late.nodes["orientation"] = testNode(4, tool: .orientation)
        late.connect("orientation", "lens_correction")
        XCTAssertEqual(late.check(tools: tools).problems,
                       [GraphProblem(node: "denoise", kind: .maskInAnotherFrame(undo: ["lens_correction", "orientation"], apply: []))])
    }

    func testAMaskThroughAnotherOrderOfTheSameGeometry() {
        var g = graph([.lensCorrection, .orientation, .crop, .exposure])
        g.nodes["crop2"] = testNode(7, tool: .crop)
        g.connect("lens_correction", "crop2")
        g = mask("exposure", from: "crop2", in: g)
        XCTAssertEqual(g.check(tools: tools).problems,
                       [GraphProblem(node: "exposure", kind: .maskInAnotherFrame(undo: ["crop2"], apply: ["orientation", "crop"]))])
    }

    func testAToolOnAMaskGivesAMask() {
        var g = mask("exposure", from: "orientation", in: graph())
        g.nodes["feather"] = testNode(0, tool: InverseMask.tool)
        g.connect("mask", "feather", Link.mask)
        g.connect("feather", "exposure", Link.mask)
        XCTAssertEqual(g.check(tools: tools).problems, [])
        XCTAssertEqual(g.check(tools: tools).types["feather"]?.pixels, .mask)
    }
}
