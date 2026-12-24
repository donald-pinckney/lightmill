import LightmillTestSupport
import XCTest
@testable import LightmillCore
@testable import LightmillGPU

/// Pieces of a large photo whose filters take their coarsest levels from a small copy of it
/// (`SmallCopy`), against the same pieces of a whole render. They aren't quite the same, and what's
/// allowed is what can't be seen: half a level (of 255) on average, 2 levels for 99 of 100 values,
/// and 3 for the tone of any area of 32 × 32 pixels.
final class GPUSmallCopyTests: XCTestCase {
    static let width = 2400, height = 1600
    /// A bright sky over dark land: brightness over 8 EV, with coarse and fine texture of up to
    /// 3 EV, and hard edges.
    static let photo = make { x, y in
        let u = Float(x) / Float(width), v = Float(y) / Float(height), land = v > 0.45 + 0.1 * sinf(u * 9) + 0.03 * sinf(u * 47)
        let coarse = sinf(u * 40 + 3 * sinf(v * 31)) * cosf(v * 53), h = SmallCopy.place(x, y), leaves = SmallCopy.place(x / 5, y / 5)
        let ev = land ? -4.5 + 2 * v + coarse + 1.5 * Float(leaves.x) + Float(h.y) : 2 - 3 * v + 0.4 * coarse
        return SIMD3(1.1, 1, land ? 0.7 : 1.4) * 0.18 * exp2f(ev)
    }

    static func make(_ color: @escaping (Int, Int) -> SIMD3<Float>) -> ImageBuffer {
        var image = ImageBuffer(width: width, height: height)
        image.pixels.withUnsafeMutableBufferPointer { out in
            let out = out.baseAddress!
            Parallel.forChunks(count: height, minChunk: 8) { rows in
                for y in rows { for x in 0..<width { (out + 4 * (y * width + x)).withMemoryRebound(to: SIMD4<Float>.self, capacity: 1) { $0.pointee = SIMD4(color(x, y), 1) } } }
            }
        }
        return image
    }

    var backend: GPUGraphTests.CountingBackend!
    var renderer: GPURenderer!
    /// The last one made, of the photo that's being tested.
    var copy: SmallCopy?

    override func setUpWithError() throws {
        guard let shared = GPUGraphTests.shared else { throw XCTSkip("no GPU backend on this machine") }
        backend = GPUGraphTests.CountingBackend(shared)
        renderer = GPURenderer(backend: backend)
        LensProfiles.shared.database = try LensDatabase(xml: [Data(GPUGeometryTests.xml.utf8)])
    }

    override func tearDown() { LensProfiles.shared.database = nil }

    static let tones: HighlightsShadowsModule = { var m = HighlightsShadowsModule(); (m.highlights, m.shadows) = (-1, 1); return m }()
    static let local: LocalContrastModule = { var m = LocalContrastModule(); m.detail = 0.6; return m }()
    static let crop: CropModule = { var m = CropModule(); (m.left, m.top, m.right, m.bottom) = (0.07, 0.05, 0.93, 0.91); return m }()
    static let turn: RotatePerspectiveModule = {
        var m = RotatePerspectiveModule()
        (m.rotation, m.lensShiftV) = (3.5, 0.05)
        return m.autoCropped(width: width, height: height)
    }()
    static let context = RenderContext().with { $0.noise = DenoiseModule.estimate(photo) }

    /// The part of 400 × 300 pixels (at full size) whose corner is this far along what can be.
    func part(_ x: Double, _ y: Double, of width: Int, _ height: Int) -> NormalizedRect {
        NormalizedRect(x: (x * Double(width - 400)).rounded() / Double(width), y: (y * Double(height - 300)).rounded() / Double(height),
                       width: 400 / Double(width), height: 300 / Double(height))
    }

    func region(_ photo: ImageBuffer, _ graph: EditGraph, _ part: NormalizedRect, scale: Double = 1, longest: Int = SmallCopy.longest) throws -> PreparedRegion {
        let layout = try XCTUnwrap(RegionRender.layout(sourceWidth: photo.width, sourceHeight: photo.height, plan: TestGraphs.plan(graph, Self.context), context: Self.context,
                                                       region: part, scale: scale, longest: longest))
        // The copy is used again, as in the app: these take a while to make in a debug build.
        let cutOut = RegionRender.cutOut(photo, layout, small: copy)
        copy = cutOut.small ?? copy
        return RegionRender.prepare(cutOut: cutOut, layout: layout, graph: graph, context: Self.context)
    }

    func shown(_ region: PreparedRegion) throws -> (rgba: [UInt8], width: Int) {
        try renderer.render(region) { TestGraphs.plan($0, $1) }.image.shown(region.inner)
    }

    /// Color Grading on pixels that a raised black level and Shadows put around black (#202). Black
    /// raised this far shows the copy's differences more: Shadows brightness alone gets to 5 levels.
    func testColorsBelowBlack() throws {
        var graph = TestGraphs.graph([Self.turn])
        let settings: [(String, Float)] = [("exposure.exposure", 1.2), ("exposure.black_level", 0.015), ("highlights_shadows.shadows", 1),
                                           ("color_grading.hue_shift", 54), ("color_grading.shadows.brightness", 0.3)]
        for (id, value) in settings { EditControls.control(id)!.set(value, in: &graph, context: Self.context) }
        let whole = try renderer.render(Self.photo, graph: graph, context: Self.context).image
        let part = part(0.45, 0.4, of: whole.width, whole.height), truth = whole.shown(part).rgba
        let piece = try shown(region(Self.photo, graph, part)).rgba
        let off = zip(piece, truth).map { abs(Int($0) - Int($1)) }
        XCTAssertLessThanOrEqual(off.max()!, 8)
        XCTAssertLessThan(off.filter { $0 > 4 }.count, off.count / 5000)
    }

    /// Four pieces, from the middle to the corners, together.
    func check(_ graph: EditGraph, _ what: String, photo: ImageBuffer = photo, mean: Double = 0.5, most: Int = 2, area: Double = 3,
               file: StaticString = #filePath, line: UInt = #line) throws {
        let whole = try renderer.renderDisplay(photo, plan: TestGraphs.plan(graph, Self.context), context: Self.context, space: .displayP3, sourceKey: nil)
        var pieces: [UInt8] = [], truth: [UInt8] = []
        for (x, y) in [(0.45, 0.4), (0, 0), (1, 0.3), (0.8, 1)] as [(Double, Double)] {
            let part = part(x, y, of: whole.width, whole.height), region = try region(photo, graph, part)
            XCTAssertTrue(region.small != nil, what, file: file, line: line) // XCTAssertNotNil would write out the picture.
            pieces += try shown(region).rgba
            let x = Int((part.x * Double(whole.width)).rounded()), y = Int((part.y * Double(whole.height)).rounded())
            for row in y..<y + 300 { truth += whole.rgba[4 * (row * whole.width + x)..<4 * (row * whole.width + x + 400)] }
        }
        let difference = PictureDifference(pieces, truth, width: 400)
        XCTAssertLessThanOrEqual(difference.mean, mean, "\(what): \(difference)", file: file, line: line)
        XCTAssertLessThanOrEqual(difference.most, most, "\(what): \(difference)", file: file, line: line)
        XCTAssertLessThanOrEqual(difference.area, area, "\(what): \(difference)", file: file, line: line)
    }

    // MARK: Against the whole render

    func testPiecesMatchTheWhole() throws {
        let end = SigmoidModule.smooth
        for (name, filters) in [("tones", [Self.tones]), ("local", [Self.local]), ("both", [Self.tones, Self.local])] as [(String, [any Tool])] {
            try check(TestGraphs.graph(filters + [end]), name)
            try check(TestGraphs.graph(filters + [Self.crop, end]), "\(name), cropped")
            try check(TestGraphs.graph(filters + [Self.turn, FlipModule(orientation: 6), Self.crop, end]), "\(name), straightened, turned and cropped")
            var graph = TestGraphs.graph(filters + [Self.turn, FlipModule(orientation: 6), Self.crop, end])
            graph.rewire(["rotate_perspective", "orientation"] + (name == "tones" ? [] : ["local_contrast"]) + ["crop"] + (name == "local" ? [] : ["highlights_shadows"]) + ["tone_mapping"])
            try check(graph, "\(name), on the other side of Crop")
        }
        try check(TestGraphs.graph([DenoiseModule(), TestGraphs.bright, Self.tones, Self.crop, Self.local, SharpenModule(), end]), "with the tools a raw starts with")
    }

    /// A lens that darkens the corners a lot: 0.6 EV, which the small copy has to brighten too.
    func testThroughALens() throws {
        var lens = LensModule()
        (lens.camera, lens.cropFactor, lens.lens, lens.focalLength, lens.aperture) = ("Testco 1", 1.5, "Testco 20mm F4", 20, 4)
        XCTAssertNotNil(lens.correction()?.vignetting)
        try check(TestGraphs.graph([lens, Self.tones, Self.local, SigmoidModule.smooth]), "a lens")
        try check(TestGraphs.graph([lens, Self.turn, Self.tones, Self.crop, Self.local, SigmoidModule.smooth]), "a lens, straightened and cropped")
    }

    func testOtherOrdersAndMasks() throws {
        let tools: [any Tool] = [Self.turn, TestGraphs.bright, Self.tones, Self.crop, Self.local, SharpenModule(), SigmoidModule.smooth]
        var graph = TestGraphs.graph(tools)
        graph.rewire(["rotate_perspective", "sharpening", "highlights_shadows", "exposure", "crop", "tone_mapping", "local_contrast"])
        try check(graph, "an order of its own")

        graph = TestGraphs.graph(tools)
        var other = Self.tones
        (other.highlights, other.shadows, other.whites) = (0.3, -0.5, -0.5)
        graph.nodes["other"] = TestGraphs.node(other)
        graph.nodes["more"] = TestGraphs.node(Self.local)
        graph.rewire(["rotate_perspective", "exposure", "highlights_shadows", "other", "crop", "local_contrast", "more", "tone_mapping"])
        try check(graph, "each twice")

        for (node, from) in [("highlights_shadows", .photo), ("highlights_shadows", "exposure"), ("local_contrast", .photo), ("local_contrast", "crop")] as [(NodeID, NodeID)] {
            try check(TestGraphs.masking(node, from: from, in: TestGraphs.graph(tools)), "a mask from \(from) on \(node)")
        }
        graph = TestGraphs.graph(tools)
        graph.nodes["highlights_shadows"]!.opacity = 0.5
        try check(graph, "at half opacity")
    }

    /// Through masks that are drawn on the photo.
    func testThroughGradients() throws {
        let filters: [any Tool] = [Self.tones, Self.local, SigmoidModule.smooth], straightened: [any Tool] = [Self.turn, FlipModule(orientation: 6), Self.crop]
        for (name, geometry) in [("standing", []), ("straightened, turned and cropped", straightened)] as [(String, [any Tool])] {
            for node in ["highlights_shadows", "local_contrast"] as [NodeID] {
                for (i, mask) in GPUGradientTests.masks.enumerated() {
                    let graph = GPUGradientTests.masking(node, mask, in: TestGraphs.graph(geometry + filters)), what = "\(name), \(node) through \(i)"
                    try check(graph, what)
                    // In the small copy it's the whole photo's.
                    let small = try XCTUnwrap(region(Self.photo, graph, NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)).small)
                    let copy = try XCTUnwrap(Pipeline.mask(of: "mask", photo: small.image, graph: small.graph, context: small.context))
                    let whole = try XCTUnwrap(Pipeline.mask(of: "mask", photo: Self.photo, graph: graph, context: Self.context))
                    for (u, v) in [(0.1, 0.2), (0.4, 0.4), (0.5, 0.7), (0.9, 0.6)] {
                        func value(_ mask: ImageBuffer) -> Float { mask.rgb(Int(u * Double(mask.width)), Int(v * Double(mask.height))).x }
                        XCTAssertEqual(value(copy), value(whole), accuracy: 0.01, "\(what), \(u), \(v)")
                    }
                }
            }
        }
    }

    /// A mask's own tools beside the photo's. With Crop before the photo is straightened there's
    /// no copy, and all that the filters look at is cut out.
    func testAMasksOwnTools() throws {
        var graph = TestGraphs.graph([Self.turn, FlipModule(orientation: 6), Self.tones, Self.crop, Self.local, SigmoidModule.smooth])
        graph.update(GPUGradientTests.radial, of: "mask")
        for control in EditControls.controls(ofMask: "mask") {
            control.set(control.defaultValue + 0.15 * (control.range.upperBound - control.defaultValue), in: &graph, context: Self.context)
        }
        let middle = NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        XCTAssertEqual(try region(Self.photo, graph, middle).small?.places.count, 4, "the photo's two and the mask's")
        try check(graph, "the standard order")

        graph.rewire(["crop"] + graph.path().filter { $0 != "crop" })
        let whole = try renderer.render(Self.photo, plan: TestGraphs.plan(graph, Self.context), context: Self.context).image
        let part = part(0.45, 0.4, of: whole.width, whole.height), piece = try region(Self.photo, graph, part)
        XCTAssertTrue(piece.small == nil)
        let difference = try PictureDifference(shown(piece).rgba, whole.shown(part).rgba, width: 400)
        XCTAssertLessThanOrEqual(difference.most, 1, "\(difference)")
    }

    /// Stripes are the hardest: a pixel says nothing about the area it stands for. They get wider
    /// limits, and would be off by 18 levels if the copy's pixels were evenly spaced.
    func testStripes() throws {
        for period in fullTests ? [4, 7.3, 16] : [7.3] {
            let stripes = Self.make { x, y in
                SIMD3(repeating: 0.12 * exp2f(((Double(x) / period).truncatingRemainder(dividingBy: 1) < 0.5 ? 1.5 : -1.5) + 2 * Float(x + y) / 4000 - 1))
            }
            copy = nil
            try check(TestGraphs.graph([Self.tones, Self.local, SigmoidModule.smooth]), "stripes of \(period)", photo: stripes, mean: 1.5, most: 5, area: 6)
        }
    }

    /// At 60%, where every pixel is an average already. It's compared with a piece that has all
    /// around it that its filters look at: the way it was done before there was a small copy.
    func testAtAReducedScale() throws {
        let graph = TestGraphs.graph([Self.tones, Self.crop, Self.local, SigmoidModule.smooth])
        var pieces: [UInt8] = [], before: [UInt8] = [], width = 0
        for (x, y) in [(0.3, 0.4), (0.7, 0.6)] {
            let part = NormalizedRect(x: x, y: y, width: 0.25, height: 0.25)
            let region = try region(Self.photo, graph, part, scale: 0.7), all = try self.region(Self.photo, graph, part, scale: 0.7, longest: .max)
            XCTAssertTrue(region.small != nil)
            XCTAssertTrue(all.small == nil)
            let (a, w) = try shown(region), (b, other) = try shown(all)
            XCTAssertEqual(w, other)
            (pieces, before, width) = (pieces + a, before + b, w)
        }
        let difference = PictureDifference(pieces, before, width: width)
        // They're resampled on different grids, so single pixels differ.
        XCTAssertLessThan(difference.area, 3, "\(difference)")
    }

    // MARK: While editing

    /// Moving the view over the photo changes no pixel by more than a level.
    func testMovingTheView() throws {
        for tools in [[Self.tones], [Self.local], [Self.turn, Self.tones, Self.crop, Self.local]] as [[any Tool]] {
            let graph = TestGraphs.graph(tools + [SigmoidModule.smooth])
            let (w, h) = RegionRender.outputSize(sourceWidth: Self.width, sourceHeight: Self.height, graph: graph, context: Self.context)
            /// A view of 500 × 400 pixels at x, y, and of that the part at dx, dy.
            func view(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int, _ width: Int, _ height: Int) throws -> [UInt8] {
                let part = NormalizedRect(x: Double(x) / Double(w), y: Double(y) / Double(h), width: 500 / Double(w), height: 400 / Double(h))
                let region = try region(Self.photo, graph, part), image = try renderer.render(region).image
                let x = Int((region.inner.x * Double(image.width)).rounded()), y = Int((region.inner.y * Double(image.height)).rounded())
                return image.cropped(x: x + dx, y: y + dy, width: width, height: height).shown().rgba
            }
            for (dx, dy) in [(1, 1), (40, 30), (211, 133)] {
                // What the two views have in common.
                let before = try view(611, 503, dx, dy, 500 - dx, 400 - dy), after = try view(611 + dx, 503 + dy, 0, 0, 500 - dx, 400 - dy)
                let difference = PictureDifference(before, after, width: 500 - dx)
                XCTAssertLessThanOrEqual(difference.largest, 1, "\(tools.count) tools by \(dx), \(dy): \(difference)")
            }
        }
    }

    /// While a slider moves, nothing large is made or sent to the GPU, and while the view does,
    /// only the piece is. A photo that closes leaves nothing.
    func testWhatsKept() throws {
        var graph = TestGraphs.graph([DenoiseModule(), TestGraphs.bright, Self.tones, Self.crop, Self.local, SigmoidModule.smooth])
        func render(_ x: Double) throws {
            let region = try region(Self.photo, graph, part(x, 0.5, of: 2064, 1376))
            backend.made = []
            try renderer.renderDisplay(region, space: .sRGB, sourceKey: "photo \(x)", smallKey: "photo") { _, _, _ in }
        }
        try render(0.4)
        let made = backend.made.reduce(0, +)
        XCTAssertLessThan(made, 200_000_000, "a whole photo of these takes more than that")
        for exposure in [0.1, 0.2] {
            graph.nodes["exposure"]!.settings.values["exposure"] = .number(exposure)
            try render(0.4)
            XCTAssertEqual(backend.made.filter { $0 > 100_000 }, [])
            XCTAssertTrue(renderer.lastStats.reusedSource)
        }
        XCTAssertEqual(renderer.keptSources, ["photo 0.4", "photo"])
        try render(0.42)
        XCTAssertEqual(Set(renderer.keptSources), ["photo 0.42", "photo 0.4", "photo"])
        renderer.forget(sourceKey: "photo")
        XCTAssertEqual(Set(renderer.keptSources), ["photo 0.42", "photo 0.4"])
    }

    // MARK: On the CPU too

    /// The CPU renders a piece the same way, and is the reference.
    func testMatchesTheCPU() throws {
        let photo = GPUGraphTests.image(width: 720, height: 480)
        var turn = RotatePerspectiveModule()
        turn.rotation = 3.5
        for warps in [[], [turn.autoCropped(width: 720, height: 480), FlipModule(orientation: 6)]] as [[any Tool]] {
            for masked in [nil, "highlights_shadows", "local_contrast"] as [NodeID?] {
                var graph = TestGraphs.graph(warps + [DenoiseModule(), Self.tones, Self.crop, Self.local, SigmoidModule.smooth])
                if let masked { graph = TestGraphs.masking(masked, from: .photo, in: graph) }
                if masked == "local_contrast" { graph.nodes["mask"] = TestGraphs.node(GPUGradientTests.radial) }
                let region = try XCTUnwrap(RegionRender.prepare(source: photo, graph: graph, plan: TestGraphs.plan(graph, Self.context), context: Self.context,
                                                                region: NormalizedRect(x: 0.3, y: 0.4, width: 0.2, height: 0.2), scale: 1, longest: 400))
                XCTAssertTrue(region.small != nil)
                let gpu = try renderer.render(region) { TestGraphs.plan($0, $1) }.image
                let cpu = Pipeline.render(region) { TestGraphs.plan($0, $1) }.image
                XCTAssertEqual([gpu.width, gpu.height], [cpu.width, cpu.height])
                let what = "\(warps.count) warps, a mask on \(masked?.rawValue ?? "none")", off = zip(gpu.pixels, cpu.pixels).map { abs($0 - $1) }
                // A straightened piece has a few samples right on an edge (`GPUGeometryTests`).
                XCTAssertLessThanOrEqual(off.filter { !($0 <= 2e-5) }.count, warps.isEmpty ? 0 : off.count / 1000, what)
                XCTAssertLessThan(off.max() ?? 0, 0.05, what)
            }
        }
    }
}
