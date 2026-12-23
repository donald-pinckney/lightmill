@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// Photos from monochrome cameras: gray in the graph, and left gray by every tool but Color
/// Grading's tints (#134).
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
    static let start = EditHistory.sceneReferredDefaults()

    func graph(_ history: EditHistory) -> EditGraph { EditGraph(darktable: history, isRaw: true) }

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
        let now = render(graph(Self.start)), before = FrozenPipeline.render(Self.image, history: Self.start, context: Self.inColor).image
        let worst = zip(now.pixels, before.pixels).map { abs($0 - $1) }.max()!
        XCTAssertLessThan(worst, 2e-6)
        XCTAssertLessThan(color(now), 2e-6)
    }

    func testColorToolsLeaveItAlone() {
        var history = Self.start
        history.update(Self.whiteBalance)
        XCTAssertGreaterThan(color(render(graph(history), Self.inColor)), 0.1, "they'd tint it")
        history.update(Self.mixer)
        var denoise = DenoiseModule()
        (denoise.luminance, denoise.color) = (0, 1)
        history.update(denoise)
        XCTAssertEqual(render(graph(history)), render(graph(Self.start)))
        XCTAssertEqual(Pipeline.plan(graph(history), isGray: true).notes, [])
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
        for tool in ToolFormatTests.edited where !(tool is ColorBalanceRGBModule) {
            XCTAssertLessThan(color(render(TestGraphs.graph([tool]))), 1e-5, "\(type(of: tool))")
        }
        XCTAssertLessThan(color(render(TestGraphs.graph([Self.contrast]))), 1e-5)
    }

    func testATintIsColor() {
        var history = Self.start
        history.update(Self.tinted)
        XCTAssertGreaterThan(color(render(graph(history))), 0.02)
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
        var history = Self.start
        history.update(Self.whiteBalance)
        let region = NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        let prepared = try XCTUnwrap(RegionRender.prepare(source: Self.image, graph: graph(history), context: Self.context, region: region, scale: 1))
        XCTAssertLessThan(color(Pipeline.render(prepared.image, warp: prepared.warp, graph: prepared.graph, context: prepared.context).image), 2e-6)
    }

    /// Plans are kept for the next time: a gray photo and one in color with the same edit
    /// each get their own.
    func testPlansKnowWhetherThePhotoIsGray() {
        let edit = graph(Self.start)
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
        let pasted = Self.start.pasting(source)
        XCTAssertLessThan(color(render(graph(pasted))), 2e-6)
        XCTAssertEqual(graph(pasted).nodes["color_mixer"]?.settings, Self.mixer.settings, "it's still there")

        let photo = sampleImage(width: 80, height: 60)
        XCTAssertEqual(render(graph(Self.start.pasting(pasted)), Self.inColor, photo), render(graph(source), Self.inColor, photo))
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
        XCTAssertFalse(try proxy(Self.image) { ($0.isGray, $0.sceneReferred) = (nil, false) }.isGray, "a black-and-white JPEG")
    }

    // MARK: Controls

    /// The controls that are said not to apply are the ones that change nothing.
    func testTheControlsThatDontApply() {
        func plan(_ history: EditHistory) -> [NodeID: Int] { Pipeline.plan(graph(history), isGray: true).keys(photo: 0) }
        // Everything on, so that each control shows, and a tint for what only changes color.
        var all = Self.start
        for tool in [Self.whiteBalance, Self.mixer, Self.tinted, DenoiseModule(), ToneEqualizerModule(), LocalContrastModule()] as [any DarktableModule] {
            all.record(tool.historyItem())
        }
        for control in EditControls.all {
            var history = all
            let now = control.value(in: history, context: Self.context), range = control.range
            control.set(now < (range.lowerBound + range.upperBound) / 2 ? range.upperBound : range.lowerBound, in: &history, context: Self.context)
            XCTAssertNotEqual(history, all, control.id)
            XCTAssertEqual(plan(history) != plan(all), control.applies(to: Self.context), control.id)
            XCTAssertTrue(control.applies(to: Self.inColor), control.id)
        }
        let unavailable = Set(EditControls.all.map(\.operation)).filter { EditControls.isUnavailable($0, for: Self.context) }
        XCTAssertEqual(unavailable, [ColorCalibrationModule.operation, ColorEqualizerModule.operation])
        XCTAssertFalse(EditControls.isUnavailable(ColorCalibrationModule.operation, for: Self.inColor))
        XCTAssertFalse(EditControls.isUnavailable("hazeremoval", for: Self.context), "a module Lightmill doesn't have")
    }

    func testTheInspectorPassesThemOver() {
        XCTAssertEqual(InspectorPages(page: .group(.color)).controls(changed: [], photo: Self.context).map(\.id), [])
        XCTAssertEqual(InspectorPages(page: .group(.detail)).controls(changed: [], photo: Self.context).map(\.id),
                       ["denoise.luminance", "sharpening.amount", "sharpening.radius", "sharpening.threshold"])
        var pasted = Self.start
        pasted.update(Self.whiteBalance)
        XCTAssertEqual(pasted.changedControls(from: Self.start, context: Self.context).map(\.id), [])
        XCTAssertFalse(pasted.changedControls(from: Self.start, context: Self.inColor).isEmpty)
    }
}
