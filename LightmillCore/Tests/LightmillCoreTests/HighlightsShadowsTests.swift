@testable import LightmillCore
import LightmillTestSupport
import XCTest

final class HighlightsShadowsTests: XCTestCase {
    typealias Module = HighlightsShadowsModule

    static func tones(_ highlights: Float = 0, _ shadows: Float = 0, _ whites: Float = 0, _ blacks: Float = 0) -> Module {
        var m = Module()
        (m.highlights, m.shadows, m.whites, m.blacks) = (highlights, shadows, whites, blacks)
        return m
    }

    /// Each setting alone at both limits.
    static let single: [(name: String, module: Module, actsAbove: Bool)] = [-1, 1].flatMap { v in
        [("highlights \(v)", tones(v), true), ("shadows \(v)", tones(0, v), false),
         ("whites \(v)", tones(0, 0, v), true), ("blacks \(v)", tones(0, 0, 0, v), false)]
    }

    /// A gray picture from its brightness, in EV from middle gray.
    func picture(_ width: Int, _ height: Int, _ brightness: (Int, Int) -> Float) -> ImageBuffer {
        var image = ImageBuffer(width: width, height: height)
        for y in 0..<height { for x in 0..<width { image.setRGB(x, y, SIMD3(repeating: Module.middleGray * exp2f(brightness(x, y)))) } }
        return image
    }

    func processed(_ image: ImageBuffer, _ module: Module) -> ImageBuffer {
        var image = image
        module.process(&image, context: RenderContext())
        return image
    }

    func mean(_ values: [Float]) -> Float { values.reduce(0, +) / Float(values.count) }

    // MARK: The curve

    func testTheCurveAlwaysRisesAndKeepsMiddleGray() {
        var random = SeededRandom(146), all: [Module] = []
        // Every setting at its limits, past them, and anything between.
        for i in 0..<81 { all.append(Self.tones(Float(i % 3) - 1, Float(i / 3 % 3) - 1, Float(i / 9 % 3) - 1, Float(i / 27) - 1)) }
        all.append(Self.tones(-9, 9, -9, 9))
        for _ in 0..<500 {
            func any() -> Float { .random(in: -1...1, using: &random) }
            all.append(Self.tones(any(), any(), any(), any()))
        }
        var flattest: Float = 9
        for module in all {
            let curve = module.curve
            XCTAssertEqual(curve(0), 0)
            for i in -400..<400 { flattest = min(flattest, (curve(Float(i + 1) / 32) - curve(Float(i) / 32)) * 32) }
        }
        XCTAssertGreaterThanOrEqual(flattest, 0.25)
        XCTAssertLessThan(flattest, 0.26, "with both settings of a side at their limits")
    }

    func testEachSettingMovesItsOwnSide() {
        for (name, module, actsAbove) in Self.single {
            let curve = module.curve, up = module.highlights + module.shadows + module.whites + module.blacks > 0, side: Float = actsAbove ? 1 : -1
            for x in stride(from: Float(0.25), to: 12, by: 0.25) {
                XCTAssertEqual(curve(-side * x), -side * x, name)
                if x > 1 { XCTAssertEqual(curve(side * x) > side * x, up, "\(name) at \(side * x)") }
            }
        }
    }

    func testAtZeroNothingChanges() {
        let image = sampleImage()
        XCTAssertEqual(processed(image, Module()), image)
        XCTAssertEqual(Module().reach(longEdge: 6000), 0)
        for x in stride(from: Float(-12), to: 12, by: 0.3) { XCTAssertEqual(Module().curve(x), x, accuracy: 1e-5) }
    }

    // MARK: The filter

    /// With one setting moved, wide areas on the other side of middle gray stay, also beside a
    /// strong edge. When the coarsest level was the curve of the average, not the average of
    /// the curve, the land under a bright sky got lighter with Highlights down.
    func testTheOtherSideStaysPut() {
        let w = 600, h = 400
        for step in [Float(2), 4, 6] {
            let image = picture(w, h) { x, y in (x < w / 2 ? -step : step) / 2 + 0.1 * sinf(Float(x) * 0.8) * sinf(Float(y) * 0.6) }
            let before = Module.brightness(image)
            for (name, module, actsAbove) in Self.single {
                let after = Module.brightness(processed(image, module))
                func change(_ xs: Range<Int>) -> Float { mean((0..<h).flatMap { y in xs.map { after[y * w + $0] - before[y * w + $0] } }) }
                let stays = actsAbove ? 0..<w / 2 : w / 2..<w
                XCTAssertEqual(change(stays), 0, accuracy: 0.03, "\(name) at a \(step) EV edge")
                // The strip right beside the edge nearly does too, 1/12 of the photo wide.
                let strip = actsAbove ? w / 2 - 50..<w / 2 : w / 2..<w / 2 + 50
                XCTAssertEqual(change(strip), 0, accuracy: 0.05, "\(name) beside a \(step) EV edge")
            }
            let moved = Module.brightness(processed(image, Self.tones(-1)))
            XCTAssertLessThan(moved[h / 2 * w + w * 3 / 4] - before[h / 2 * w + w * 3 / 4], -0.05 * step, "and the sky gets darker")
        }
    }

    /// What was lighter stays lighter: of areas an EV apart, almost all, wherever they are in the
    /// photo. Closer ones can swap where the curve is flat, since each depends on what's around it.
    func testOrderIsKept() {
        let w = 900, h = 600, side = 24, image = TestScene.make(width: w, height: h)
        func areas(_ image: ImageBuffer) -> [Float] {
            let x = Module.brightness(image)
            return (0..<h / side).flatMap { r in (0..<w / side).map { c in mean((0..<side * side).map { x[(r * side + $0 / side) * w + c * side + $0 % side] }) } }
        }
        let before = areas(image)
        for module in [Self.tones(-1, 1), Self.tones(-1, 1, -1, 1), Self.tones(1, -1, 1, -1), Self.tones(-1, 1, 1, -1)] {
            let after = areas(processed(image, module))
            for (apart, limit) in [(0.5, 0.005), (1, 0.001)] as [(Float, Double)] {
                var pairs = 0, swapped = 0
                for a in before.indices {
                    for b in before.indices where before[a] - before[b] >= apart {
                        pairs += 1
                        if after[a] < after[b] { swapped += 1 }
                    }
                }
                XCTAssertLessThan(Double(swapped) / Double(pairs), limit, "\(apart) EV apart, \(module)")
            }
        }
    }

    /// Differences keep their size up to 0.6 EV in the shadows and 0.3 EV in the highlights, so
    /// that more of the highlights is left to change.
    func testTextureIsKept() {
        let w = 480, h = 320
        /// How much is left of a pattern this strong, at this brightness.
        func kept(_ difference: Float, at brightness: Float, _ module: Module) -> Float {
            let image = picture(w, h) { x, y in brightness + ((x / 4 + y / 4) % 2 == 0 ? difference : -difference) / 2 }
            func spread(_ image: ImageBuffer) -> Float {
                let x = Module.brightness(image), middle = (100..<220).flatMap { y in (100..<380).map { x[y * w + $0] } }, mean = mean(middle)
                return sqrtf(self.mean(middle.map { ($0 - mean) * ($0 - mean) }))
            }
            return spread(processed(image, module)) / spread(image)
        }
        let highlights = Self.tones(-1), shadows = Self.tones(0, 1)
        for left in [kept(0.25, at: 2, highlights), kept(0.25, at: -2, shadows)] { XCTAssertGreaterThan(left, 0.9) }
        XCTAssertGreaterThan(kept(1.2, at: -2, shadows), 0.7)
        XCTAssertLessThan(kept(1.2, at: 2, highlights), 0.6)
    }

    /// Only the brightness changes.
    func testColorIsKept() {
        let image = sampleImage(), after = processed(image, Self.tones(-1, 1, 0.5, -0.5))
        var changed = 0
        for (a, b) in zip(stride(from: 0, to: image.pixels.count, by: 4).map { SIMD4(image.pixels[$0..<$0 + 4]) }, stride(from: 0, to: image.pixels.count, by: 4).map { SIMD4(after.pixels[$0..<$0 + 4]) }) {
            XCTAssertEqual(a.w, b.w)
            guard a.y > 1e-4 else { continue }
            let k = b.y / a.y
            if abs(k - 1) > 0.02 { changed += 1 }
            XCTAssertEqual(b.x, a.x * k, accuracy: 1e-4 * max(1, abs(b.x)))
            XCTAssertEqual(b.z, a.z * k, accuracy: 1e-4 * max(1, abs(b.z)))
        }
        XCTAssertGreaterThan(changed, image.pixelCount / 4)
    }

    /// Black, and the slightly negative values that raws have, stay about black.
    func testBlackIsNoTrouble() {
        var image = sampleImage()
        for x in 0..<image.width { image.setRGB(x, 3, x % 2 == 0 ? .zero : SIMD3(-0.001, 0.0005, -0.002)) }
        let after = processed(image, Self.tones(-1, 1, -1, 1))
        XCTAssertTrue(after.pixels.allSatisfy(\.isFinite))
        for x in stride(from: 0, to: image.width, by: 2) { XCTAssertEqual(after.rgb(x, 3), .zero) }
        XCTAssertGreaterThan(after.rgb(5, 3).min(), -0.05)
    }

    // MARK: Sizes

    /// At half the size, an edit looks as it does at full size, within what the proxy tests
    /// allow (`ProxyTests`).
    func testAHalfSizeRenderLooksTheSame() {
        let full = TestScene.make(width: 2048, height: 1366, illuminantKelvin: 3200), half = full.resampled(maxEdge: 1024)
        let context = RenderContext(asShotIlluminant: Chromaticity.planckian(kelvin: 3200)).with { $0.noise = DenoiseModule.estimate(full) }
        for module in [Self.tones(-1, 1), Self.tones(1, -1, 1, -1), Self.tones(-1, 1, -1, 1)] {
            var graph = EditGraph.defaults(isRaw: true)
            graph.update(module)
            let large = Pipeline.render(full, graph: graph, context: context).image.resampled(maxEdge: 1024)
            let small = Pipeline.render(half, graph: graph, context: context.with { $0.scale = 0.5 }).image
            let levels = zip(OutputEncoder.rgba8(small), OutputEncoder.rgba8(large)).map { abs(Int($0) - Int($1)) }
                .enumerated().filter { $0.offset % 4 != 3 }.map(\.element).sorted()
            XCTAssertLessThan(Double(levels.reduce(0, +)) / Double(levels.count), 1.5, "\(module)")
            XCTAssertLessThanOrEqual(levels[levels.count * 99 / 100], 8, "\(module)")
        }
    }

    // MARK: In an edit

    /// It isn't a darktable module: an edit that has it renders, says nothing about it, and is
    /// written for darktable without it.
    func testAnEditThatHasIt() {
        let plain = EditGraph(darktable: EditHistory(.defaults(isRaw: true)), isRaw: true)
        var graph = plain
        graph.update(Self.tones(-1, 1))
        XCTAssertEqual(graph.links, plain.links, "it's in every edit from the start, off")
        let plan = Pipeline.plan(graph)
        let steps = plan.steps.map(\.node), at = steps.firstIndex(of: "highlights_shadows")
        XCTAssertEqual(at, steps.firstIndex(of: "exposure").map { $0 + 1 })
        XCTAssertEqual(plan.notes, Pipeline.plan(plain).notes)
        let (history, notes) = graph.forDarktable()
        XCTAssertEqual(history, plain.forDarktable().history)
        XCTAssertEqual(notes.map(\.instance.operation), ["highlights_shadows"], "and the notes say so")
    }

    /// The panel's switch and Reset work on it, though darktable has no module for it.
    func testItIsSwitchedAndReset() {
        let start = EditGraph.defaults(isRaw: true), id = NodeID(.highlightsShadows)
        var graph = start
        graph.setEnabled(true, id)
        XCTAssertTrue(graph.isEnabled(id))
        XCTAssertEqual(graph.settings(Module.self), Module())
        graph.update(Self.tones(-1, 1))
        graph.reset(id, to: start)
        XCTAssertFalse(graph.isEnabled(id))
        XCTAssertEqual(graph.settings(Module.self), Module())
    }

    /// Its settings from a newer Lightmill are kept and it's skipped, as for any tool.
    func testNewerSettingsAreNoted() {
        var graph = TestGraphs.graph([Self.tones(-1)])
        graph.nodes["highlights_shadows"]!.settings.version = 9
        let plan = Pipeline.plan(graph)
        XCTAssertEqual(plan.steps.map(\.node), [])
        XCTAssertEqual(plan.notes.map(\.kind), [.unreadable])
    }
}
