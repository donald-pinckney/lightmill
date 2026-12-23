import LightmillTestSupport
import XCTest
@testable import LightmillCore

/// The two masks that are drawn on the photo, on the CPU. (`GPUGradientTests` has the GPU's.)
final class GradientMaskTests: XCTestCase {
    static func linear(_ start: SIMD2<Float>, _ end: SIMD2<Float>) -> LinearGradientModule {
        var m = LinearGradientModule()
        (m.start, m.end) = (start, end)
        return m
    }

    static func radial(_ center: SIMD2<Float> = SIMD2(0.5, 0.5), _ radius: SIMD2<Float> = SIMD2(0.25, 0.25), rotation: Float = 0,
                       feather: Float = 0.5, inverted: Bool = false) -> RadialGradientModule {
        var m = RadialGradientModule()
        (m.center, m.radius, m.rotation, m.feather, m.isInverted) = (center, radius, rotation, feather, inverted)
        return m
    }

    /// The mask on a photo of this size.
    static func mask(_ tool: some GradientMask, _ width: Int, _ height: Int, part: NormalizedRect = .full) -> [[Float]] {
        var image = ImageBuffer(width: width, height: height)
        tool.process(&image, context: RenderContext().with { $0.photoPart = part })
        return (0..<height).map { y in (0..<width).map { image.rgb($0, y).x } }
    }

    // MARK: Values

    func testALinearGradientsValues() {
        // Pixels' centers are at 0.5, 1.5 and so on: these ends are at the centers of 10 and 90.
        let across = Self.mask(Self.linear(SIMD2(0.105, 0.3), SIMD2(0.905, 0.3)), 100, 40)
        for row in across { XCTAssertEqual(row, across[0]) }
        XCTAssertEqual(across[0][0...10].min(), 1)
        XCTAssertEqual(across[0][90...].max(), 0)
        XCTAssertEqual(across[0][50], 0.5, accuracy: 1e-5)
        XCTAssertEqual(across[0][30], 0.84375, accuracy: 1e-5) // A quarter of the way: 1 − ¼² · (3 − 2 · ¼).
        for x in 11..<90 { XCTAssertLessThan(across[0][x], across[0][x - 1]) }

        // Turned around, and at an angle: 3 along and 4 down on a photo that isn't square.
        let back = Self.mask(Self.linear(SIMD2(0.905, 0.3), SIMD2(0.105, 0.3)), 100, 40)
        for x in 0..<100 { XCTAssertEqual(back[7][x], 1 - across[7][x], accuracy: 1e-5) }
        let slanted = Self.mask(Self.linear(SIMD2(0.1025, 0.105), SIMD2(0.2525, 0.505)), 200, 100)
        XCTAssertEqual(slanted[30][35], 0.5, accuracy: 1e-5, "the middle")
        XCTAssertEqual(slanted[27][39], 0.5, accuracy: 1e-5, "across from it, at a right angle in pixels")
        XCTAssertEqual(slanted[33][31], 0.5, accuracy: 1e-5)
    }

    func testARadialGradientsValues() {
        // Its center is pixel 100, 60, and its radii are 40 and 20 pixels.
        let tool = Self.radial(SIMD2(100.5 / 200, 60.5 / 120), SIMD2(0.2, 0.1))
        let mask = Self.mask(tool, 200, 120)
        for (x, y, value) in [(100, 60, 1), (120, 60, 1), (100, 70, 1), (130, 60, 0.5), (70, 60, 0.5), (100, 45, 0.5), (140, 60, 0), (100, 80, 0), (0, 0, 0)] as [(Int, Int, Float)] {
            XCTAssertEqual(mask[y][x], value, accuracy: 1e-5, "\(x), \(y)")
        }
        // A quarter turn swaps the radii, and an eighth counter-clockwise lifts its right end.
        var turned = tool
        turned.rotation = 90
        XCTAssertEqual(Self.mask(turned, 200, 120)[90][100], 0.5, accuracy: 1e-4)
        turned.rotation = 45
        let eighth = Self.mask(turned, 200, 120)
        XCTAssertGreaterThan(eighth[60 - 18][100 + 18], 0.8)
        XCTAssertEqual(eighth[60 + 18][100 + 18], 0)

        // Outside and inside add up to 1, exactly.
        var inverse = tool
        inverse.isInverted = true
        XCTAssertEqual(Self.mask(inverse, 200, 120), mask.map { $0.map { 1 - $0 } })

        // A feather of 0 has an edge a pixel wide, and one of 1 is soft from the center on.
        var edge = tool
        edge.feather = 0
        let hard = Self.mask(edge, 200, 120)
        XCTAssertEqual([hard[60][138], hard[60][140]], [1, 0])
        XCTAssertLessThan(hard.joined().filter { $0 > 0 && $0 < 1 }.count, 250, "about as many as it's long")
        edge.feather = 1
        XCTAssertEqual(Self.mask(edge, 200, 120)[60][120], 0.5, accuracy: 1e-5)
    }

    /// Two equal radii make a circle, on a photo that lies or stands.
    func testACircleIsRound() {
        for (w, h) in [(300, 200), (200, 300)] {
            let mask = Self.mask(Self.radial(rotation: 30, feather: 0), w, h)
            let columns = (0..<w).filter { x in mask.contains { $0[x] >= 0.5 } }, rows = mask.indices.filter { mask[$0].contains { $0 >= 0.5 } }
            XCTAssertEqual(columns.count, rows.count)
            XCTAssertEqual(columns.count, 149, accuracy: 1)
            for turn in stride(from: 0, to: 2 * Double.pi, by: 0.1) {
                func at(_ r: Double) -> Float { mask[Int(Double(h) / 2 + r * sin(turn))][Int(Double(w) / 2 + r * cos(turn))] }
                XCTAssertEqual([at(73), at(77)], [1, 0], "\(turn)")
            }
        }
    }

    // MARK: Anything a stored edit can hold

    static let hostile: [any GradientMask] = {
        let numbers: [Float] = [0, -0.0, 0.5, 1, -3, 1e-30, 1e-45, 1e20, -1e38, .greatestFiniteMagnitude, .nan, .infinity, -.infinity]
        var random = SeededRandom(160)
        func number() -> Float { numbers.randomElement(using: &random)! }
        func point() -> SIMD2<Float> { SIMD2(number(), number()) }
        return (0..<800).flatMap { _ -> [any GradientMask] in
            [linear(point(), point()), radial(point(), point(), rotation: number(), feather: number(), inverted: .random(using: &random))]
        } + [linear(SIMD2(0.3, 0.3), SIMD2(0.3, 0.3)), radial(SIMD2(0.5, 0.5), SIMD2(0, 0)), radial(SIMD2(0.5, 0.5), SIMD2(0, 1), inverted: true)]
    }()

    func testAnyNumbersGiveAMask() {
        for tool in Self.hostile {
            for part in [.full, NormalizedRect(x: 0.4, y: 0.9, width: 0.01, height: 0.1)] {
                let mask = Self.mask(tool, 17, 11, part: part)
                XCTAssertFalse(mask.joined().contains { !($0 >= 0 && $0 <= 1) }, "\(tool)")
            }
        }
        XCTAssertEqual(Set(Self.mask(Self.linear(SIMD2(0.3, 0.3), SIMD2(0.3, 0.3)), 9, 9).joined()), [0], "no length")
        XCTAssertEqual(Set(Self.mask(Self.radial(SIMD2(0.5, 0.5), SIMD2(0, 0.5)), 9, 9).joined()), [0], "no inside")
        XCTAssertEqual(Set(Self.mask(Self.radial(SIMD2(0.5, 0.5), SIMD2(0, 0.5), inverted: true), 9, 9).joined()), [1], "all outside")
    }

    /// One that can't be read leaves out its tool, not the photo.
    func testANumberThatIsntOneIsReported() {
        var graph = Self.masking("exposure", Self.linear(SIMD2(0, 0), SIMD2(1, 1)), in: TestGraphs.graph([TestGraphs.bright]))
        graph.nodes["mask"]!.settings.values[setting: "end.x"] = .number(1e300)
        let result = Pipeline.render(Self.photo, graph: graph)
        assertIdentical(result.image, Self.photo)
        XCTAssertEqual(result.notes.count, 1)
    }

    // MARK: On a tool

    static let photo = GraphRenderTests.smooth(width: 240, height: 160)
    static let turn: RotatePerspectiveModule = {
        var m = RotatePerspectiveModule()
        (m.rotation, m.lensShiftV) = (4, 0.06)
        return m.autoCropped(width: 240, height: 160)
    }()
    static let crop: CropModule = { var m = CropModule(); (m.left, m.top, m.right, m.bottom) = (0.1, 0.2, 0.8, 0.9); return m }()

    static func masking(_ node: NodeID, _ mask: any Tool, in graph: EditGraph) -> EditGraph {
        var graph = graph
        graph.nodes["mask"] = TestGraphs.node(mask)
        graph.connect(.photo, "mask")
        graph.connect("mask", node, Link.mask)
        return graph
    }

    /// Exposure through a mask is the photo and the exposed photo, mixed by it.
    func testAMaskedExposure() {
        for tool in [Self.linear(SIMD2(0.2, 0), SIMD2(0.6, 0.7)), Self.radial(SIMD2(0.3, 0.4), SIMD2(0.2, 0.3), rotation: 20)] as [any GradientMask] {
            let image = Pipeline.render(Self.photo, graph: Self.masking("exposure", tool, in: TestGraphs.graph([TestGraphs.bright]))).image
            var mask = Self.photo, bright = Self.photo
            tool.process(&mask, context: RenderContext())
            TestGraphs.bright.process(&bright, context: RenderContext())
            assertIdentical(image, mixed(Self.photo, bright, mask))
        }
    }

    /// Cropping, turning and flipping the photo leave a mask on the same part of the scene:
    /// adjusted, then cropped, is the same as the other way round.
    func testAMaskStaysOnTheScene() {
        let circle = Self.radial(SIMD2(0.4, 0.55), SIMD2(0.2, 0.12), rotation: 25)
        let first = Pipeline.render(Self.photo, graph: Self.masking("exposure", circle, in: TestGraphs.graph([TestGraphs.bright]))).image
        for (tools, tolerance) in [([Self.crop], 1e-5), ([FlipModule(orientation: 6)], 1e-5), ([FlipModule(orientation: 5), Self.crop], 1e-5), ([Self.turn], 0.01),
                                   ([Self.turn, FlipModule(orientation: 6), Self.crop], 0.01)] as [([any Tool], Float)] {
            var after = TestGraphs.graph(tools + [TestGraphs.bright])
            after.rewire(tools.map { NodeID(type(of: $0).tool) } + ["exposure"])
            let whole = Pipeline.render(first, graph: TestGraphs.graph(tools)).image
            let image = Pipeline.render(Self.photo, graph: Self.masking("exposure", circle, in: after)).image
            XCTAssertLessThanOrEqual(GraphRenderTests.difference(image, whole, border: 2), tolerance, "\(tools.count) tools")
        }
    }

    /// A circle on a photo that's turned stays one: as wide as it's high.
    func testACircleStaysRoundWhenThePhotoTurns() throws {
        var turned = RotatePerspectiveModule()
        turned.rotation = 12
        for tools in [[FlipModule(orientation: 6)], [turned.autoCropped(width: 240, height: 160)]] as [[any Tool]] {
            let graph = Self.masking("exposure", Self.radial(SIMD2(0.5, 0.5), SIMD2(0.15, 0.15), feather: 0), in: TestGraphs.graph(tools + [TestGraphs.bright]))
            let mask = try XCTUnwrap(Pipeline.mask(of: "mask", photo: Self.photo, graph: graph))
            let inside = (0..<mask.pixelCount).filter { mask.pixels[4 * $0] >= 0.5 }.map { (x: $0 % mask.width, y: $0 / mask.width) }
            let width = inside.map(\.x).max()! - inside.map(\.x).min()!, height = inside.map(\.y).max()! - inside.map(\.y).min()!
            XCTAssertEqual(width, height, accuracy: 1)
            XCTAssertEqual(width, 71, accuracy: 2)
        }
    }

    /// A gradient lies on the photo as decoded, whatever it's linked to. Where a picture belongs, it
    /// stands for the photo.
    func testOnlyThePhotoMatters() {
        let tools = TestGraphs.graph([TestGraphs.bright, Self.crop, SharpenModule()])
        let graph = Self.masking("sharpening", Self.linear(SIMD2(0, 0), SIMD2(1, 1)), in: tools)
        var linked = graph, loose = graph, between = tools
        linked.connect("crop", "mask")
        loose.links = loose.links.filter { $0.to != "mask" }
        let image = Pipeline.render(Self.photo, graph: graph).image
        assertIdentical(Pipeline.render(Self.photo, graph: linked).image, image)
        assertIdentical(Pipeline.render(Self.photo, graph: loose).image, image)
        between.nodes["mask"] = TestGraphs.node(LinearGradientModule())
        between.rewire(["exposure", "mask", "crop", "sharpening"])
        assertIdentical(Pipeline.render(Self.photo, graph: between).image,
                        Pipeline.render(Self.photo, graph: TestGraphs.graph([Self.crop, SharpenModule()])).image)
    }

    // MARK: Sizes and pieces

    func testASmallRenderMatchesALargeOne() {
        for tool in [Self.linear(SIMD2(0.2, 0.1), SIMD2(0.5, 0.8)), Self.radial(SIMD2(0.6, 0.4), SIMD2(0.3, 0.1), rotation: 30),
                     Self.radial(SIMD2(0.6, 0.4), SIMD2(0.3, 0.1), feather: 0)] as [any GradientMask] {
            var large = ImageBuffer(width: 1200, height: 800)
            tool.process(&large, context: RenderContext())
            let shrunk = large.resampled(maxEdge: 300), small = Self.mask(tool, 300, 200).joined()
            let off = zip(small, stride(from: 0, to: shrunk.pixels.count, by: 4)).map { abs($0 - shrunk.pixels[$1]) }
            let isHard = (tool as? RadialGradientModule)?.feather == 0
            XCTAssertLessThan(off.max()!, isHard ? 1 : 2e-3)
            XCTAssertLessThan(off.reduce(0, +) / Float(off.count), isHard ? 5e-3 : 5e-4)
        }
    }

    /// Each side of the crop, straightened or not. (`GPUSmallCopyTests` has the tools that take
    /// their coarsest levels from a small copy of the photo.)
    func testAZoomedInPieceMatches() throws {
        let tools: [any Tool] = [FlipModule(orientation: 6), TestGraphs.bright, GraphRenderTests.edited(CropModule.self), SharpenModule(), SigmoidModule.smooth]
        for (name, warps) in [("standing", []), ("straightened", [TestGraphs.turned])] as [(String, [any Tool])] {
            for (node, tool) in [("exposure", Self.linear(SIMD2(0.3, 0.2), SIMD2(0.7, 0.9))), ("sharpening", Self.radial(rotation: 15)),
                                 ("tone_mapping", Self.radial(SIMD2(0.4, 0.5), inverted: true))] as [(NodeID, any GradientMask)] {
                try assertRegionMatches(Self.masking(node, tool, in: TestGraphs.graph(warps + tools)), tolerance: 2e-3, "\(name), on \(node)")
            }
        }
    }

    // MARK: Showing it

    func testTheMaskAsAPicture() throws {
        let circle = Self.radial(SIMD2(0.4, 0.55), SIMD2(0.2, 0.12), rotation: 25)
        var graph = Self.masking("exposure", circle, in: TestGraphs.graph([Self.turn, FlipModule(orientation: 6), TestGraphs.bright, Self.crop, SigmoidModule.smooth]))
        let mask = try XCTUnwrap(Pipeline.mask(of: "mask", photo: Self.photo, graph: graph))
        let size = RegionRender.outputSize(sourceWidth: 240, sourceHeight: 160, graph: graph, context: RenderContext())
        XCTAssertEqual([mask.width, mask.height], [size.width, size.height])
        // Where each pixel comes from, the gradient has that value.
        let points = PointMap(graph, width: 240, height: 160, context: RenderContext()), whole = circle.gradient(width: 24000, height: 16000, part: .full)
        for (x, y) in [(5, 5), (40, 60), (30, 90), (60, 100)] {
            let p = points.onPhoto(SIMD2((Double(x) + 0.5) / Double(size.width), (Double(y) + 0.5) / Double(size.height)))
            XCTAssertEqual(mask.rgb(x, y).x, whole.value(Float(p.x * 24000 - 0.5), Float(p.y * 16000 - 0.5)), accuracy: 5e-3)
        }
        // It needs no tool that uses it.
        var unused = graph
        unused.links = unused.links.filter { $0.from != "mask" }
        assertIdentical(try XCTUnwrap(Pipeline.mask(of: "mask", photo: Self.photo, graph: unused)), mask)
        // One that's off, or isn't a mask, has none to show.
        XCTAssertNil(Pipeline.mask(of: "exposure", photo: Self.photo, graph: graph))
        XCTAssertNil(Pipeline.mask(of: "nothing", photo: Self.photo, graph: graph))
        graph.nodes["mask"]!.enabled = false
        XCTAssertNil(Pipeline.mask(of: "mask", photo: Self.photo, graph: graph))
    }

    // MARK: Points

    func testPointsGoToThePhotoAndBack() throws {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
        defer { LensProfiles.shared.database = nil }
        let context = RenderContext(fileOrientation: 6), lens = GraphRenderTests.edited(LensModule.self)
        for tools in [[], [Self.crop], [FlipModule()], [lens], [Self.turn], [lens, Self.turn, FlipModule(), TestGraphs.bright, Self.crop, SigmoidModule.smooth]] as [[any Tool]] {
            let map = PointMap(TestGraphs.graph(tools), width: 2400, height: 1600, context: context)
            // Outside of what's shown too, as a handle can be.
            for x in stride(from: -0.3, through: 1.3, by: 0.2) {
                for y in stride(from: -0.3, through: 1.3, by: 0.2) {
                    let point = SIMD2(x, y), back = try XCTUnwrap(map.onFinished(map.onPhoto(point)), "\(tools.count) tools, \(point)")
                    XCTAssertLessThan(abs(back.x - x) + abs(back.y - y), 1e-6, "\(tools.count) tools, \(point)")
                }
            }
        }
        // By hand: a crop, and a photo that's turned counter-clockwise.
        let cropped = PointMap(TestGraphs.graph([Self.crop]), width: 1000, height: 1000, context: RenderContext())
        XCTAssertLessThan(distance(cropped.onPhoto(SIMD2(0, 0)), SIMD2(0.1, 0.2)), 1e-9)
        XCTAssertLessThan(distance(cropped.onPhoto(SIMD2(1, 1)), SIMD2(0.8, 0.9)), 1e-9)
        let standing = PointMap(TestGraphs.graph([FlipModule()]), width: 300, height: 200, context: context)
        XCTAssertLessThan(distance(standing.onPhoto(SIMD2(0, 0)), SIMD2(1, 0)), 1e-9)
        XCTAssertLessThan(distance(standing.onPhoto(SIMD2(1, 0)), SIMD2(1, 1)), 1e-9)
    }

    private func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { max(abs(a.x - b.x), abs(a.y - b.y)) }
}
