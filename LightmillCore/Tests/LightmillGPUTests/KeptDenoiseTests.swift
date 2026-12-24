import LightmillTestSupport
import XCTest
@testable import LightmillCore
@testable import LightmillGPU

/// What Denoise makes stays on the GPU between the editor's renders, a mask's from before it's
/// mixed in (`PipelinePlan.kept`, #203). So moving a mask denoises nothing again, and what's shown
/// is still what a renderer that keeps nothing shows, to the bit.
final class KeptDenoiseTests: XCTestCase {
    static let mask = NodeID("radial_gradient-1")
    static let sizes = [(240, 160), (120, 80), (160, 240)]
    /// Two photos of each size, noisy.
    static let photos: [[ImageBuffer]] = [noisy(seed: 0, light: 1), noisy(seed: 1, light: 0.7)]
    static func noisy(seed: UInt64, light: Float) -> [ImageBuffer] {
        sizes.map { (width, height) -> ImageBuffer in
            var image = GPUGraphTests.image(width: width, height: height), random = SeededRandom(seed)
            for i in image.pixels.indices where i % 4 != 3 {
                let noise = Float.random(in: 0.9...1.1, using: &random)
                image.pixels[i] *= noise * light
            }
            return image
        }
    }
    static func context(_ image: ImageBuffer, scale: Float = 1) -> RenderContext {
        RenderContext().with { ($0.noise, $0.scale) = (DenoiseModule.estimate(image), scale) }
    }

    static func ofMask(_ id: String, _ value: Float, in graph: inout EditGraph) {
        EditControls.controls(ofMask: mask).first { $0.id == id }!.set(value, in: &graph, context: RenderContext())
    }
    static func denoise(luminance: Float, color: Float, in graph: inout EditGraph) {
        var m = DenoiseModule()
        (m.luminance, m.color) = (luminance, color)
        graph.update(m)
    }
    /// A raw's default edit, and a mask that's brighter and has less noise.
    static let edit: EditGraph = {
        var graph = EditGraph.defaults(isRaw: true)
        graph.update(RadialGradientModule(), of: mask)
        ofMask("exposure.exposure", 0.5, in: &graph)
        ofMask("denoise.luminance", 0.5, in: &graph)
        return graph
    }()
    static func ownDenoise(_ graph: EditGraph) -> NodeID { graph.path().first { $0.mask == mask && graph.nodes[$0]!.tool == .denoise }! }

    var backend: GPUGraphTests.CountingBackend!
    var renderer: GPURenderer!

    override func setUpWithError() throws {
        guard let shared = GPUGraphTests.shared else { throw XCTSkip("no GPU backend on this machine") }
        backend = GPUGraphTests.CountingBackend(shared)
        renderer = GPURenderer(backend: backend)
    }

    // MARK: What runs

    /// How often Denoise runs, and pictures go to the GPU, for each change.
    func testADragDenoisesNothingThatHasntChanged() throws {
        let photo = Self.photos[0][0], context = Self.context(photo)
        var graph = Self.edit
        func check(_ denoised: Int, uploads: Int = 0, _ what: String, line: UInt = #line, _ change: (inout EditGraph) throws -> Void) throws {
            try change(&graph)
            backend.kernels = []
            let shown = try renderer.renderDisplay(photo, graph: graph, context: context, space: .sRGB, sourceKey: "photo")
            XCTAssertEqual(backend.kernels.filter { $0 == .dnFinish }.count, denoised, what, line: line)
            // Only color takes two passes.
            if denoised == 1 { XCTAssertEqual(backend.kernels.filter { $0 == .dnShrink }.count, DenoiseModule.levels, what, line: line) }
            XCTAssertEqual(renderer.lastStats.transfers, uploads, what, line: line)
            XCTAssertEqual(shown.rgba, try GPURenderer(backend: backend.backend).renderDisplay(photo, graph: graph, context: context, space: .sRGB).rgba, what, line: line)
        }
        func move(_ graph: inout EditGraph) { var m = graph.settings(RadialGradientModule.self, of: Self.mask); m.center.x += 0.05; graph.update(m, of: Self.mask) }
        try check(2, uploads: 1, "the first") { _ in }
        for _ in 0..<3 { try check(0, "the mask's handle", move) }
        try check(0, "its Exposure") { Self.ofMask("exposure.exposure", 1, in: &$0) }
        try check(0, "how much of its Denoise") { $0.nodes[Self.ownDenoise($0)]!.opacity = 0.7 }
        for value in [0.6, 0.7] as [Float] { try check(1, "its Luminance") { Self.ofMask("denoise.luminance", value, in: &$0) } }
        try check(2, uploads: 1, "the photo's Color") { Self.denoise(luminance: 0, color: 0.7, in: &$0) }
        try check(0, "the photo's Exposure") { var e = ExposureModule(); e.exposure = 1; $0.update(e) }
        try check(0, "the mask off") { $0.setEnabled(false, Self.mask) }
        try check(1, "and on again") { $0.setEnabled(true, Self.mask) }
        // Then the mask's is mixed with the photo itself, which has to be there too.
        try check(1, uploads: 1, "the photo's Denoise off") { $0.setEnabled(false, NodeID(.denoise)) }
        try check(0, "the handle after that", move)
        try check(1, "its Luminance after that") { Self.ofMask("denoise.luminance", 0.4, in: &$0) }
    }

    // MARK: Never the wrong picture

    /// Any changes, to the edit, the photo, its size, the zoom and where the view is, with room
    /// for everything, for a few pictures and for none.
    func testWhatsShownIsNeverAnOldPicture() throws {
        for (limit, seed) in [(512 << 20, 1), (2 << 20, 2), (0, 3)] as [(Int, UInt64)] {
            let renderer = GPURenderer(backend: backend, keeping: limit), other = GPURenderer(backend: backend.backend)
            var random = SeededRandom(seed), graph = Self.edit, before = graph, photo = 0, size = 0, scale: Float = 1
            var piece: (x: Double, y: Double, scale: Double)?, reused = 0, fewer = 0
            func some(_ range: ClosedRange<Float> = 0...1) -> Float { Bool.random(using: &random) ? 0 : Float.random(in: range, using: &random) }
            for step in 0..<250 {
                let last = graph
                switch Int.random(in: 0..<20, using: &random) {
                case 0: photo = 1 - photo
                case 1: size = Int.random(in: 0..<3, using: &random)
                case 2: scale = Bool.random(using: &random) ? 1 : 0.5
                case 3: piece = nil
                case 4:
                    let x = Double.random(in: 0...0.6, using: &random), y = Double.random(in: 0...0.6, using: &random)
                    piece = (x, y, Bool.random(using: &random) ? 1 : 0.7)
                case 5, 6, 7, 8:
                    var m = RadialGradientModule()
                    m.center.x = Float.random(in: 0...1, using: &random)
                    m.center.y = Float.random(in: 0...1, using: &random)
                    graph.update(m, of: Self.mask)
                case 9, 10: Self.ofMask("denoise.luminance", some(), in: &graph)
                case 11: Self.ofMask("denoise.color", some(), in: &graph)
                case 12: Self.ofMask("exposure.exposure", some(-2...2), in: &graph)
                case 13: Self.denoise(luminance: some(), color: some(), in: &graph)
                case 14: var e = ExposureModule(); e.exposure = some(-2...2); graph.update(e)
                case 15: for id in graph.path() where graph.nodes[id]?.tool == .denoise { graph.nodes[id]!.opacity = Bool.random(using: &random) ? 1 : 0.6 }
                case 16: let id = [Self.mask, NodeID(.denoise)].randomElement(using: &random)!; if graph.nodes[id] != nil { graph.setEnabled(!graph.nodes[id]!.isOn, id) }
                case 17: var c = CropModule(); (c.left, c.top) = (some(0...0.3), some(0...0.3)); graph.update(c)
                case 18: graph.update(GPUSmallCopyTests.tones)
                default: graph = before // Undo.
                }
                if graph != last { before = last }
                let image = Self.photos[photo][size], context = Self.context(image, scale: scale), what = "limit \(limit), step \(step)"
                backend.kernels = []
                let got: [UInt8], want: [UInt8]
                if let piece {
                    // Named as the app does. The filters take their coarse levels from a small copy.
                    let plan = Pipeline.plan(graph, for: context)
                    let layout = try XCTUnwrap(RegionRender.layout(sourceWidth: image.width, sourceHeight: image.height, plan: plan, context: context,
                                                                   region: NormalizedRect(x: piece.x, y: piece.y, width: 0.3, height: 0.3), scale: piece.scale, longest: 90))
                    let region = RegionRender.prepare(cutOut: RegionRender.cutOut(image, layout), layout: layout, graph: graph, context: context)
                    func show(_ renderer: GPURenderer, _ key: String?, small: String?) throws -> [UInt8] {
                        var shown: GPUBuffer?
                        let size = try renderer.renderDisplay(region, space: .sRGB, sourceKey: key, smallKey: small) { buffer, _, _ in shown = buffer }
                        return backend.readBytes(shown!, count: size.width * size.height * 4)
                    }
                    got = try show(renderer, "\(photo) \(size)|\(layout.hashValue)", small: "\(photo) \(size)|small")
                    reused += renderer.lastStats.reused
                    fewer += backend.kernels.filter { $0 == .dnFinish }.count
                    want = try show(other, nil, small: nil)
                } else {
                    got = try renderer.renderDisplay(image, graph: graph, context: context, space: .sRGB, sourceKey: "\(photo) \(size)").rgba
                    reused += renderer.lastStats.reused
                    fewer += backend.kernels.filter { $0 == .dnFinish }.count
                    want = try other.renderDisplay(image, graph: graph, context: context, space: .sRGB).rgba
                }
                XCTAssertTrue(got == want, what)
            }
            XCTAssertGreaterThan(reused, 150, "limit \(limit)")
            XCTAssertGreaterThan(fewer, 50, "limit \(limit)")
        }
    }

    /// A render that failed leaves nothing for the next one.
    func testARenderThatFailedKeepsNothing() throws {
        let photo = Self.photos[0][0], context = Self.context(photo)
        var graph = Self.edit
        func render() throws -> [UInt8] { try renderer.renderDisplay(photo, graph: graph, context: context, space: .sRGB, sourceKey: "photo").rgba }
        _ = try render()
        Self.ofMask("denoise.luminance", 1, in: &graph)
        backend.fails = true
        XCTAssertThrowsError(try render())
        backend.fails = false
        backend.kernels = []
        XCTAssertEqual(try render(), try GPURenderer(backend: backend.backend).renderDisplay(photo, graph: graph, context: context, space: .sRGB).rgba)
        XCTAssertEqual(backend.kernels.filter { $0 == .dnFinish }.count, 1)
    }

    // MARK: Memory

    /// No more than the limit, or than the last two photos need, if that's more. The oldest goes.
    func testWhatsKeptStaysWithinTheLimit() throws {
        let photo = Self.photos[0][0], context = Self.context(photo), each = photo.pixelCount * 16
        var graph = Self.edit
        for (limit, photos) in [(0, 2), (4 * each, 2), (7 * each, 3), (8 * each, 4), (100 * each, 6)] {
            let renderer = GPURenderer(backend: backend, keeping: limit)
            for key in 0..<6 {
                for x in [0.2, 0.4] as [Float] { // Changing the edit takes no more.
                    var m = RadialGradientModule()
                    m.center.x = x
                    graph.update(m, of: Self.mask)
                    Self.ofMask("denoise.luminance", x, in: &graph)
                    _ = try renderer.renderDisplay(photo, graph: graph, context: context, space: .sRGB, sourceKey: "\(key)")
                    let kept = min(key + 1, photos)
                    XCTAssertEqual(renderer.keptSources, (0..<kept).map { "\(key - $0)" }, "\(limit)")
                    XCTAssertEqual(renderer.keptBytes, 2 * kept * each, "\(limit)")
                }
            }
            // An export keeps nothing, and what's there stays.
            let sources = renderer.keptSources
            _ = try renderer.render(Self.photos[1][2], graph: graph, context: Self.context(Self.photos[1][2]))
            XCTAssertEqual(renderer.keptSources, sources)
            XCTAssertEqual(renderer.keptBytes, 2 * photos * each)
            renderer.forget(sourceKey: "5")
            XCTAssertEqual(renderer.keptBytes, 2 * (photos - 1) * each)
        }
    }
}
