import LightmillTestSupport
import XCTest
@testable import LightmillCore

/// The small copy of a photo that a zoomed-in piece takes its filters' coarsest levels from.
/// How close pieces come to a whole render is in `GPUSmallCopyTests`, for large photos: here are
/// one small photo, and which edits use a copy.
final class SmallCopyTests: XCTestCase {
    static let tones: HighlightsShadowsModule = { var m = HighlightsShadowsModule(); (m.highlights, m.shadows) = (-1, 1); return m }()
    static let local: LocalContrastModule = { var m = LocalContrastModule(); m.detail = 0.6; return m }()
    static let crop: CropModule = { var m = CropModule(); (m.left, m.top, m.right, m.bottom) = (0.07, 0.05, 0.93, 0.91); return m }()

    // MARK: The copy

    func testSize() throws {
        func size(_ w: Int, _ h: Int, _ scale: Double) -> [Int]? {
            SmallCopy.Size(sourceWidth: w, sourceHeight: h, scale: scale, longest: SmallCopy.longest).map { [$0.width, $0.height, $0.halvings] }
        }
        XCTAssertEqual(size(6000, 4000, 1), [1500, 1000, 2])
        XCTAssertEqual(size(5760, 8640, 1), [720, 1080, 3])
        XCTAssertEqual(size(6000, 4000, 0.6), [900, 600, 2])
        XCTAssertNil(size(1500, 1000, 1), "it's no smaller than that")
        XCTAssertNil(size(6000, 4000, 0.25))
    }

    /// Each pixel is one of the photo's, from the area it stands for, and always the same one.
    func testPixelsAreThePhotosOwn() throws {
        var photo = ImageBuffer(width: 403, height: 298)
        for y in 0..<photo.height { for x in 0..<photo.width { photo.setRGB(x, y, SIMD3(Float(x), Float(y), 0.5)) } }
        let size = try XCTUnwrap(SmallCopy.Size(sourceWidth: photo.width, sourceHeight: photo.height, scale: 1, longest: 120))
        let copy = SmallCopy(of: photo, size: size).image
        XCTAssertEqual([copy.width, copy.height], [101, 75])
        var places: Set<SIMD2<Int>> = []
        for y in 0..<copy.height {
            for x in 0..<copy.width {
                let p = copy.rgb(x, y), dx = Double(p.x) / 403 * 101 - Double(x), dy = Double(p.y) / 298 * 75 - Double(y)
                XCTAssertEqual(p.x, p.x.rounded())
                XCTAssert(dx > -0.26 && dx < 1 && dy > -0.26 && dy < 1, "\(x), \(y) is from \(p)")
                places.insert(SIMD2(Int(p.x) - 4 * x, Int(p.y) - 4 * y))
            }
        }
        XCTAssertGreaterThan(places.count, 12, "not all from the same place, or stripes would line up with them")
        XCTAssertEqual(SmallCopy(of: photo, size: size).image, copy)
        XCTAssertEqual(SmallCopy(of: CompactImage(photo), size: size).image, copy)
        // The same in every version: a photo mustn't change because Lightmill did.
        XCTAssertEqual([SmallCopy.place(0, 0), SmallCopy.place(1, 0), SmallCopy.place(0, 1), SmallCopy.place(700, 500)].map { [Int($0.x * 65536), Int($0.y * 65536)] },
                       [[0, 0], [45147, 46453], [25405, 13466], [57561, 11732]])
    }

    /// At half the size, a piece's pixels are averages of 2 × 2, and so are the copy's.
    func testAtAReducedScale() throws {
        var photo = ImageBuffer(width: 400, height: 300)
        for y in 0..<photo.height { for x in 0..<photo.width { photo.setRGB(x, y, SIMD3(repeating: (x + y) % 2 == 0 ? 1 : 0)) } }
        let size = try XCTUnwrap(SmallCopy.Size(sourceWidth: photo.width, sourceHeight: photo.height, scale: 0.5, longest: 120))
        let copy = SmallCopy(of: photo, size: size).image
        XCTAssertEqual([copy.width, copy.height], [100, 75])
        for y in 1..<copy.height - 1 { for x in 1..<copy.width - 1 { XCTAssertEqual(copy.rgb(x, y).x, 0.5) } }
    }

    // MARK: Which edits use one

    /// Made for zoomed-in pieces of large photos with one of the two tools on, and only then. An
    /// edit whose order it can't follow is cut out as before, with all that its filters look at.
    func testWhenItsUsed() throws {
        func small(_ graph: EditGraph, _ size: (Int, Int) = (6000, 4000), scale: Double = 1) throws -> RegionRender.Layout.Small? {
            let plan = TestGraphs.plan(graph, RenderContext())
            func layout(_ longest: Int) throws -> RegionRender.Layout {
                try XCTUnwrap(RegionRender.layout(sourceWidth: size.0, sourceHeight: size.1, plan: plan, context: RenderContext(),
                                                  region: NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), scale: scale, longest: longest))
            }
            let with = try layout(SmallCopy.longest), without = try layout(.max)
            XCTAssertNil(without.small)
            if with.small == nil {
                XCTAssertEqual(with, without)
            } else {
                XCTAssertLessThan(with.source.width * with.source.height, without.source.width * without.source.height)
            }
            return with.small
        }
        let all: [any Tool] = [TestGraphs.turned, FlipModule(orientation: 6), TestGraphs.bright, Self.tones, Self.crop, Self.local, SigmoidModule.smooth]
        XCTAssertNil(try small(TestGraphs.graph([TestGraphs.bright, Self.crop, HighlightsShadowsModule(), SigmoidModule.smooth])), "neither tool does anything")
        let used = try XCTUnwrap(small(TestGraphs.graph(all)))
        XCTAssertEqual(Set(used.places.keys), ["highlights_shadows", "local_contrast"])
        XCTAssertEqual(used.level, 2 + SmallCopy.unusedLevels)
        XCTAssertEqual(try small(TestGraphs.graph([Self.tones]))?.places.count, 1)
        XCTAssertNil(try small(TestGraphs.graph(all), (1400, 1000)))
        XCTAssertNil(try small(TestGraphs.graph(all), scale: 0.2))

        // A crop so tight that Local Contrast's areas are small ones.
        var tight = CropModule()
        (tight.left, tight.top, tight.right, tight.bottom) = (0.4, 0.4, 0.5, 0.5)
        XCTAssertNil(try small(TestGraphs.graph([tight, Self.local])))
        XCTAssertEqual(try small(TestGraphs.graph([Self.tones, tight, Self.local]))?.places.keys.map(\.rawValue), ["highlights_shadows"])

        // Other orders that it can follow.
        var graph = TestGraphs.graph(all + [SharpenModule()])
        graph.rewire(["rotate_perspective", "orientation", "sharpening", "highlights_shadows", "exposure", "crop", "tone_mapping", "local_contrast"])
        XCTAssertEqual(try small(graph)?.places.count, 2)
        graph.nodes["more"] = TestGraphs.node(Self.tones)
        graph.connect("highlights_shadows", "more")
        graph.connect("more", "exposure")
        XCTAssertEqual(try small(graph)?.places.count, 3)
        graph = TestGraphs.graph(all)
        graph.rewire(["rotate_perspective", "orientation", "local_contrast", "crop", "highlights_shadows"])
        XCTAssertEqual(try small(graph)?.places.count, 2, "on the other side of Crop")
        XCTAssertEqual(try small(TestGraphs.masking("highlights_shadows", from: .photo, in: TestGraphs.graph(all)))?.places.count, 2)
        XCTAssertEqual(try small(TestGraphs.masking("local_contrast", from: "crop", in: TestGraphs.graph(all)))?.places.count, 2)

        // And those that it can't.
        for (order, why) in [
            (["highlights_shadows", "rotate_perspective", "orientation", "crop"], "before the photo is straightened"),
            (["rotate_perspective", "highlights_shadows", "orientation", "crop"], "before it's turned"),
            (["orientation", "rotate_perspective", "highlights_shadows", "crop"], "straightened after it's turned"),
            (["crop", "rotate_perspective", "orientation", "local_contrast"], "straightened after it's cropped"),
        ] as [([NodeID], String)] {
            graph = TestGraphs.graph(all)
            graph.rewire(order)
            XCTAssertNil(try small(graph), why)
        }
        // A filter that only a mask needs.
        graph = TestGraphs.masking("exposure", from: "highlights_shadows", in: TestGraphs.graph(all))
        graph.connect(.photo, "highlights_shadows")
        graph.rewire(["rotate_perspective", "orientation", "exposure", "crop", "local_contrast", "tone_mapping"])
        XCTAssertNil(try small(graph))
    }

    /// The copy doesn't depend on where the piece is, so it's made once.
    func testItsUsedAgainWhereverThePieceIs() throws {
        let photo = RegionRenderTests.source(width: 720, height: 480), graph = TestGraphs.graph([Self.tones, Self.crop, Self.local]), context = RenderContext()
        let plan = Pipeline.plan(graph, for: context)
        func layout(_ x: Double, scale: Double = 1) throws -> RegionRender.Layout {
            try XCTUnwrap(RegionRender.layout(sourceWidth: 720, sourceHeight: 480, plan: plan, context: context,
                                              region: NormalizedRect(x: x, y: 0.1, width: 0.1, height: 0.1), scale: scale, longest: 400))
        }
        let first = RegionRender.cutOut(photo, try layout(0.1)), marked = SmallCopy(of: ImageBuffer(width: 720, height: 480), size: first.small!.size)
        XCTAssertNotEqual(marked.image, first.small!.image)
        let next = try layout(0.7)
        XCTAssertNotEqual(next, try layout(0.1))
        XCTAssertEqual(RegionRender.cutOut(photo, next, small: marked).small?.image, marked.image)
        XCTAssertNotEqual(RegionRender.cutOut(photo, try layout(0.7, scale: 0.8), small: marked).small?.image, marked.image, "another zoom")
        XCTAssertEqual(try layout(0.1).small?.size, next.small?.size)
    }

    // MARK: On the CPU

    /// A piece on the CPU, against the whole render: straightened, turned and cropped, through a
    /// lens that darkens the corners a lot.
    func testAPieceMatchesTheWholeOnTheCPU() throws {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
        defer { LensProfiles.shared.database = nil }
        let photo = RegionRenderTests.source(width: 720, height: 480)
        let lens = try XCTUnwrap(LensModule(camera: CameraInfo(make: "Testco", model: "Testco Mirrorless 1", lens: "Testco TM 20-60mm F4 Zoom", focalLength: 20, aperture: 4),
                                            width: 720, height: 480, database: LensProfiles.shared.database!))
        var turn = RotatePerspectiveModule()
        turn.rotation = 3.5
        let graph = TestGraphs.graph([lens, turn.autoCropped(width: 720, height: 480), FlipModule(orientation: 6), Self.tones, Self.crop, Self.local, SigmoidModule.smooth])
        let context = RenderContext(), plan = Pipeline.plan(graph, for: context), whole = Pipeline.render(photo, graph: graph, context: context).image
        for (x, y) in [(0.0, 0.0), (0.45, 0.6)] {
            let part = NormalizedRect(x: (x * Double(whole.width)).rounded() / Double(whole.width), y: (y * Double(whole.height)).rounded() / Double(whole.height),
                                      width: 160 / Double(whole.width), height: 160 / Double(whole.height))
            let region = try XCTUnwrap(RegionRender.prepare(source: photo, graph: graph, plan: plan, context: context, region: part, scale: 1, longest: 400))
            XCTAssertTrue(region.small != nil)
            let piece = Pipeline.render(region).image.shown(region.inner), truth = whole.shown(part)
            let difference = PictureDifference(piece.rgba, truth.rgba, width: 160)
            XCTAssertLessThan(difference.mean, 0.5, "\(difference)")
            XCTAssertLessThanOrEqual(difference.most, 2, "\(difference)")
            XCTAssertLessThan(difference.area, 3, "\(difference)")
        }
    }
}
