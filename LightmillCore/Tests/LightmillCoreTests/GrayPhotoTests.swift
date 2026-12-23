@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// Photos with one gray channel: gray in the graph, left gray by every tool but Color
/// Grading's tints (#134), and without the tools that do nothing to them (#149).
final class GrayPhotoTests: XCTestCase {
    override func setUpWithError() throws {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
    }
    override func tearDown() { LensProfiles.shared.database = nil }

    static let image: ImageBuffer = {
        var image = sampleImage(width: 80, height: 60)
        image.mapRGB { SIMD3(repeating: $0.y) }
        return image
    }()
    static let context = RenderContext().with {
        $0.isGray = true
        $0.camera = ToolFormatTests.photo
        $0.noise = DenoiseModule.estimate(image)
    }
    static let inColor = context.with { $0.isGray = false }
    static let start = EditGraph.defaults(isRaw: true)

    func render(_ graph: EditGraph, _ context: RenderContext = context, _ image: ImageBuffer = image) -> ImageBuffer {
        Pipeline.render(image, graph: graph, context: context).image
    }

    /// How far a pixel's red, green and blue are apart at most, of its brightness.
    func color(_ image: ImageBuffer) -> Float {
        stride(from: 0, to: image.pixels.count, by: 4).map { i in
            let v = SIMD3(image.pixels[i], image.pixels[i + 1], image.pixels[i + 2])
            return (v.max() - v.min()) / max(abs(v.max()), 1e-3)
        }.max()!
    }

    static let whiteBalance: ColorCalibrationModule = .whiteBalance(kelvin: 3000)
    static let mixer: ColorEqualizerModule = {
        var m = ColorEqualizerModule()
        m.saturation = [Float](repeating: 2, count: 8)
        m.brightness[0] = 1.8
        m.hue[4] = 40
        return m
    }()
    static let tinted: ColorBalanceRGBModule = {
        var m = ColorBalanceRGBModule()
        (m.shadows.chroma, m.shadows.hue) = (0.3, 250)
        return m
    }()
    static let contrast: ColorBalanceRGBModule = {
        var m = ColorBalanceRGBModule()
        (m.contrast, m.midtones.luminance, m.shadows.hue) = (0.3, 0.1, 250)
        return m
    }()

    // MARK: Rendering

    /// As it was, but for rounding: what no longer runs changed nothing.
    func testTheDefaultEditLooksTheSame() {
        let now = render(Self.start), before = FrozenPipeline.render(Self.image, history: .defaults(isRaw: true), context: Self.inColor).image
        let worst = zip(now.pixels, before.pixels).map { abs($0 - $1) }.max()!
        XCTAssertLessThan(worst, 2e-6)
        XCTAssertLessThan(color(now), 2e-6)
    }

    func testColorToolsLeaveItAlone() {
        var edit = Self.start
        edit.update(Self.whiteBalance)
        XCTAssertGreaterThan(color(render(edit, Self.inColor)), 0.1, "they'd tint it")
        edit.update(Self.mixer)
        var denoise = DenoiseModule()
        (denoise.luminance, denoise.color) = (0, 1)
        edit.update(denoise)
        XCTAssertEqual(render(edit), render(Self.start))
        XCTAssertEqual(Pipeline.plan(edit, isGray: true).notes, [])
    }

    func testDenoiseStillTakesGrainOut() {
        var denoise = DenoiseModule()
        (denoise.luminance, denoise.color) = (1, 1)
        let now = render(TestGraphs.graph([denoise])), before = render(TestGraphs.graph([denoise]), Self.inColor)
        XCTAssertNotEqual(now, Self.image)
        XCTAssertLessThan(zip(now.pixels, before.pixels).map { abs($0 - $1) / max(abs($1), 1e-3) }.max()!, 1e-4)
        XCTAssertEqual(color(now), 0)
    }

    /// Correcting chromatic aberration moves red and blue against green. The rest of Lens
    /// Correction is for gray photos too, and none of the frame is left empty without it.
    func testLensCorrectionMakesNoColoredEdges() {
        var lens = GraphRenderTests.edited(LensModule.self)
        (lens.camera, lens.lens, lens.hasBeenSet) = ("", "", false)
        let graph = TestGraphs.graph([lens])
        XCTAssertGreaterThan(color(render(graph, Self.inColor)), 1e-3)
        XCTAssertEqual(color(render(graph)), 0)
        XCTAssertNotEqual(render(graph), Self.image)
        XCTAssertFalse(render(graph).pixels.enumerated().contains { $0.offset % 4 == 3 && $0.element == 0 })
    }

    /// Every other tool keeps gray gray, straightened and cropped too.
    func testOtherToolsKeepItGray() {
        for tool in ToolFormatTests.edited + [HighlightsShadowsTests.tones(-1, 1)] as [any Tool] where !(tool is ColorBalanceRGBModule) {
            XCTAssertLessThan(color(render(TestGraphs.graph([tool]))), 1e-5, "\(type(of: tool))")
        }
        XCTAssertLessThan(color(render(TestGraphs.graph([Self.contrast]))), 1e-5)
    }

    func testATintIsColor() {
        var edit = Self.start
        edit.update(Self.tinted)
        XCTAssertGreaterThan(color(render(edit)), 0.02)
    }

    /// After a tint there's color for the other tools to work on, whatever the edit's order.
    func testColorToolsWorkAfterATint() {
        func tools(_ grading: ColorBalanceRGBModule) -> [String] {
            var graph = TestGraphs.graph([Self.whiteBalance, Self.mixer, grading])
            graph.rewire(["color_mixer", "color_grading", "color_calibration"])
            return Pipeline.plan(graph, isGray: true).steps.map(\.node.rawValue)
        }
        XCTAssertEqual(tools(Self.tinted), ["color_grading", "color_calibration"])
        XCTAssertEqual(tools(Self.contrast), ["color_grading"], "contrast is no color")
    }

    /// Part of a photo, zoomed in, is worked out by the same rules.
    func testARegionIsGrayToo() throws {
        var edit = Self.start
        edit.update(Self.whiteBalance)
        let region = NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let prepared = try XCTUnwrap(RegionRender.prepare(source: Self.image, graph: edit, context: Self.context, region: region, scale: 1))
        XCTAssertLessThan(color(Pipeline.render(prepared.image, warp: prepared.warp, graph: prepared.graph, context: prepared.context).image), 2e-6)
    }

    /// Plans are kept for the next time: a gray photo and one in color with the same edit
    /// each get their own.
    func testPlansKnowWhetherThePhotoIsGray() {
        let edit = Self.start
        for _ in 0..<2 {
            XCTAssertFalse(Pipeline.plan(edit, isGray: true).steps.contains { $0.module is ColorCalibrationModule })
            XCTAssertTrue(Pipeline.plan(edit, isGray: false).steps.contains { $0.module is ColorCalibrationModule })
        }
    }

    // MARK: Pasting

    func testAColorPhotosEditWaitsUnused() {
        var source = Self.start
        source.update(Self.whiteBalance)
        source.update(Self.mixer)
        var pasted = Self.start
        pasted.paste(source)
        XCTAssertLessThan(color(render(pasted)), 2e-6)
        XCTAssertEqual(pasted.nodes["color_mixer"]?.settings, Self.mixer.settings, "it's still there")

        let photo = sampleImage(width: 80, height: 60)
        var again = Self.start
        again.paste(pasted)
        XCTAssertEqual(render(again, Self.inColor, photo), render(source, Self.inColor, photo))
    }

    // MARK: Proxies

    func proxy(_ image: ImageBuffer, _ change: (inout ProxyMetadata) -> Void = { _ in }, context: RenderContext = context) throws -> RenderContext {
        var metadata = ProxyMetadata(fullWidth: 800, fullHeight: 600, context: context)
        change(&metadata)
        return try ProxyCodec.decode(ProxyCodec.encode(Proxy(from: image, metadata: metadata, maxEdge: 40))).renderContext
    }

    func testTheProxyKnows() throws {
        XCTAssertTrue(try proxy(Self.image).isGray)
        XCTAssertFalse(try proxy(sampleImage(), context: Self.inColor).isGray)
        XCTAssertFalse(try proxy(Self.image, context: Self.inColor).isGray, "a color photo of something gray")
    }

    /// Proxies from before it was recorded: a gray raw's has three equal channels.
    func testOlderProxiesAreToldByTheirPixels() throws {
        XCTAssertTrue(try proxy(Self.image) { $0.isGray = nil }.isGray)
        XCTAssertFalse(try proxy(sampleImage()) { $0.isGray = nil }.isGray)
        XCTAssertFalse(try proxy(Self.image) { ($0.isGray, $0.sceneReferred) = (nil, false) }.isGray, "a black-and-white JPEG, until it's remade")
    }

    // MARK: Controls

    static func tools(_ graph: EditGraph, _ photo: RenderContext = context) -> UsableTools { UsableTools(graph, photo: photo) }

    /// The controls that are said to do nothing are the ones that change nothing.
    func testTheControlsThatDoNothing() {
        func plan(_ edit: EditGraph) -> [NodeID: Int] { Pipeline.plan(edit, isGray: true).keys(photo: 0) }
        // Everything on, so that each control shows, and a tint for what only changes color.
        var all = Self.start
        for tool in [Self.whiteBalance, Self.mixer, Self.tinted, DenoiseModule(), ToneEqualizerModule(), LocalContrastModule()] as [any Tool] {
            all.update(tool)
        }
        for control in EditControls.all {
            var edit = all
            let now = control.value(in: edit, context: Self.context), range = control.range
            control.set(now < (range.lowerBound + range.upperBound) / 2 ? range.upperBound : range.lowerBound, in: &edit, context: Self.context)
            XCTAssertNotEqual(edit, all, control.id)
            XCTAssertEqual(plan(edit) != plan(all), Self.tools(all).canUse(control), control.id)
            XCTAssertTrue(Self.tools(all, Self.inColor).shows(control), control.id)
        }
    }

    /// Whether a tool can be used is whether it would run, switched on: wherever the edit has
    /// it, and for one it doesn't have, wherever it would go.
    func testAToolThatCanBeUsedRuns() {
        var random = SeededRandom(149), found: [Bool: Int] = [:]
        for _ in 0..<200 {
            var order = Base.standardTools.map { NodeID($0) }.shuffled(using: &random)
            order.removeLast(Int.random(in: 0...6, using: &random))
            var edit = EditGraph(base: .list(order))
            if Bool.random(using: &random) { edit.update(Bool.random(using: &random) ? Self.tinted : Self.contrast) }
            if Bool.random(using: &random) { edit.setEnabled(false, "color_grading") }
            let tools = Self.tools(edit)
            for tool in [Self.whiteBalance, Self.mixer, LensModule()] as [any Tool] {
                let id = type(of: tool).tool
                var on = edit
                on.update(tool)
                let runs = Pipeline.plan(on, isGray: true).steps.contains { $0.node == NodeID(id) }
                XCTAssertEqual(tools.canUse(id), runs, "\(id) in \(order)")
                if id != .lensCorrection { found[runs, default: 0] += 1 }
            }
        }
        XCTAssertGreaterThan(found[true] ?? 0, 20)
        XCTAssertGreaterThan(found[false] ?? 0, 20)
    }

    /// One left out of the picture's way, with a tint of its own, does nothing where it is, and
    /// doesn't count for those after where it would go.
    func testAToolThatIsNotConnectedHasNoSay() {
        var edit = TestGraphs.graph([Self.whiteBalance, Self.tinted])
        edit.rewire(["color_calibration"])
        XCTAssertFalse(Self.tools(edit).canUse(.colorCalibration))
        edit.rewire(["color_grading", "color_calibration"])
        XCTAssertTrue(Self.tools(edit).canUse(.colorCalibration))
        XCTAssertTrue(Self.tools(edit).canUse(EditControls.temperature))
        XCTAssertTrue(Self.tools(edit).canUse(.colorMixer), "inserted after the tint")
        XCTAssertFalse(Self.tools(edit).canUse(EditControls.colorNoise), "and Denoise before it")
    }

    func testWhatAGrayPhotoShows() {
        let tools = Self.tools(Self.start)
        XCTAssertEqual(ToolGroup.allCases.filter(tools.shows), [.light, .tone, .grade, .detail, .geometry])
        XCTAssertEqual(Base.standardTools.filter { !tools.canUse($0) }, [.colorCalibration, .colorMixer])
        XCTAssertTrue(tools.canUse(ToolID(darktable: "hazeremoval")), "a module Lightmill doesn't have")
        XCTAssertEqual([1, 2, 4].map { tools.canUse(lensCorrection: $0) }, [false, true, true])
        XCTAssertEqual([1, 2, 4].map { Self.tools(Self.start, Self.inColor).canUse(lensCorrection: $0) }, [true, true, true])
        // A JPEG with one channel.
        let jpeg = Self.tools(.defaults(isRaw: false), Self.context.with { $0.sceneReferred = false })
        XCTAssertEqual(ToolGroup.allCases.filter(jpeg.shows), [.light, .tone, .grade, .detail, .geometry])
        XCTAssertFalse(EditControls.controls(of: .denoise).contains(where: jpeg.shows))
        for photo in [tools, jpeg] { XCTAssertEqual(EditControls.controls(of: .highlightsShadows).filter(photo.shows).count, 4) }
        XCTAssertTrue(ToolGroup.allCases.allSatisfy(Self.tools(Self.start, Self.inColor).shows))
    }

    /// The iPhone's dots. A pasted edit that differs only in what a gray photo has no use for
    /// isn't changed there, and is on a color photo.
    func testAChangeToColorIsNoneOnAGrayPhoto() {
        func changed(_ tool: any Tool, _ photo: RenderContext) -> Bool {
            var source = Self.start, edit = Self.start
            source.update(tool)
            edit.paste(source)
            if tool is LensModule { edit.update(tool) } // Each photo keeps its own.
            return Self.tools(edit, photo).isChanged(type(of: tool).tool, in: edit, from: Self.start)
        }
        var color = Self.start.settings(DenoiseModule.self), luminance = color, lens = LensModule()
        color.color = 0.9
        luminance.luminance = 0.4
        lens.corrections = 1
        for tool in [color, lens, Self.whiteBalance, Self.mixer] as [any Tool] {
            XCTAssertFalse(changed(tool, Self.context), "\(type(of: tool))")
            XCTAssertTrue(changed(tool, Self.inColor), "\(type(of: tool))")
        }
        lens.corrections = 5
        for tool in [luminance, lens, Self.contrast, HighlightsShadowsTests.tones(-1, 1)] as [any Tool] {
            XCTAssertTrue(changed(tool, Self.context), "\(type(of: tool))")
            XCTAssertTrue(changed(tool, Self.inColor), "\(type(of: tool))")
        }
        for tool in Base.standardTools {
            XCTAssertFalse(Self.tools(Self.start).isChanged(tool, in: Self.start, from: Self.start), tool.rawValue)
        }
        // Switched off, a tool that did something is changed; one that did nothing isn't.
        var off = Self.start
        for tool in [ToolID.sharpening, .denoise] { off.setEnabled(false, NodeID(tool)) }
        XCTAssertTrue(Self.tools(off).isChanged(.sharpening, in: off, from: Self.start))
        XCTAssertFalse(Self.tools(off).isChanged(.denoise, in: off, from: Self.start))
        XCTAssertTrue(Self.tools(off, Self.inColor).isChanged(.denoise, in: off, from: Self.start))
    }

    // MARK: Pages

    func testThePagesShowOnlyWhatWorks() {
        var pages = InspectorPages(page: .group(.detail))
        pages.tools = Self.tools(Self.start)
        XCTAssertEqual(pages.controls(changed: []).map(\.id), ["denoise.luminance", "sharpening.amount", "sharpening.radius", "sharpening.threshold"])
        XCTAssertEqual(InspectorPages.Page.all.filter { !pages.has($0) }, [.group(.color)])
        var pasted = Self.start
        pasted.update(Self.whiteBalance)
        XCTAssertEqual(pasted.changedControls(from: Self.start, context: Self.context).map(\.id), [])
        XCTAssertFalse(pasted.changedControls(from: Self.start, context: Self.inColor).isEmpty)
    }

    /// From a color photo to a gray one with Color open shows Light, and back, Color again.
    func testColorComesBackWithAColorPhoto() {
        let gray = Self.tools(Self.start), color = Self.tools(Self.start, Self.inColor)
        var pages = InspectorPages(page: .group(.color))
        XCTAssertEqual(pages.page, .group(.color))
        pages.tools = gray
        XCTAssertEqual(pages.page, .group(.light))
        XCTAssertEqual(pages.controls(changed: []).map(\.tool).first, .exposure)
        pages.tools = color
        XCTAssertEqual(pages.page, .group(.color))
        // Cropping in between changes nothing.
        pages.tools = gray
        pages.toggleCropping()
        XCTAssertTrue(pages.isCropping)
        pages.toggleCropping()
        XCTAssertEqual(pages.page, .group(.light))
        pages.tools = color
        XCTAssertEqual(pages.page, .group(.color))
        // Choosing another page does.
        pages.tools = gray
        pages.show(.group(.grade))
        pages.tools = color
        XCTAssertEqual(pages.page, .group(.grade))
    }

    /// ⌘3 on a gray photo does nothing, on any page.
    func testAPageThatIsNotThereCannotBeShown() {
        for page in InspectorPages.Page.all where page != .group(.color) {
            var pages = InspectorPages(page: page)
            pages.tools = Self.tools(Self.start)
            let before = pages
            pages.show(.group(.color))
            XCTAssertEqual(pages, before)
        }
    }

    /// In an edit whose own order has a tint before White Balance, the page comes and goes with
    /// the tint.
    func testATintBeforeWhiteBalanceBringsThePageBack() {
        var edit = TestGraphs.graph([Self.whiteBalance, Self.tinted])
        edit.rewire(["color_mixer", "color_grading", "color_calibration"])
        var pages = InspectorPages(page: .group(.color))
        pages.tools = Self.tools(edit)
        XCTAssertEqual(pages.controls(changed: []).map(\.id), ["color_calibration.temperature", "color_calibration.tint"])
        XCTAssertTrue(edit.changedControls(from: EditGraph(), context: Self.context).contains { $0.id == EditControls.temperature.id })
        edit.update(Self.contrast)
        pages.tools = Self.tools(edit)
        XCTAssertEqual(pages.page, .group(.light))
    }
}
