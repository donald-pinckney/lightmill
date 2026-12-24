@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// A mask's handles over the photo: where they are, what a press takes hold of, and that a drag
/// puts the shape under the pointer.
final class MaskShapeTests: XCTestCase {
    typealias Point = SIMD2<Double>

    override func setUpWithError() throws { LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)]) }
    override func tearDown() { LensProfiles.shared.database = nil }

    static let view = Point(900, 620)

    /// The photo framed in every way, fitted to the view and zoomed in to different places.
    static let photos: [(name: String, photo: PhotoOnScreen)] = {
        let lens = GraphRenderTests.edited(LensModule.self), context = RenderContext(fileOrientation: 6)
        let framings: [(String, [any Tool])] = [("whole", []), ("cropped", [GradientMaskTests.crop]), ("turned", [FlipModule()]), ("mirrored", [FlipModule(orientation: 1)]),
                                                ("straightened", [GradientMaskTests.turn]), ("all", [lens, GradientMaskTests.turn, FlipModule(), GradientMaskTests.crop])]
        return framings.flatMap { name, tools in
            [Viewport(margin: 26), Viewport(zoom: 1.8, pan: Point(-60, 90), margin: 26), Viewport(zoom: 8, pan: Point(900, -1300))].map { viewport in
                ("\(name), \(viewport.zoom)x", PhotoOnScreen(PointMap(TestGraphs.graph(tools), width: 2400, height: 1600, context: context), viewport, in: view))
            }
        }
    }()

    /// The mask in an edit, and its outline, with the pointer dragged over the photo.
    struct Dragged {
        var shape: MaskShape
        let photo: PhotoOnScreen
        var outline: MaskOutline { MaskOutline(shape, on: photo) }
        func knob(_ handle: MaskHandle) -> Point? { outline.knobs.first { $0.handle == handle }?.point }

        mutating func drag(_ handle: MaskHandle, from a: Point, by moves: [Point]) {
            var drag = MaskDrag(handle, of: "mask", shape: shape, at: a, on: photo)
            for move in moves { if let shape = drag.shape(at: a + move, on: photo) { self.shape = shape } }
        }
    }

    /// A gradient drawn over about the middle of what the view shows, so its handles are there.
    static func drawn(_ tool: ToolID, on photo: PhotoOnScreen, _ random: inout SeededRandom) throws -> Dragged {
        func point(_ spread: Double) -> Point { view / 2 + Point(.random(in: -0.5...0.5, using: &random), .random(in: -0.5...0.5, using: &random)) * spread }
        let a = point(150)
        var b = point(500)
        if length(b - a) < 90 { b = a + Point(90, 60) }
        var drag = MaskDrag(drawing: tool, at: a, on: photo)
        XCTAssertNil(drag.shape(at: a, on: photo), "a click draws nothing")
        XCTAssertNil(drag.shape(at: a + Point(1, 1), on: photo))
        let dragged = Dragged(shape: try XCTUnwrap(drag.shape(at: b, on: photo)), photo: photo)
        // It lies where the pointer went.
        assertNear(dragged.knob(tool == .linearGradient ? .start : .center), a, "where it began")
        if tool == .linearGradient { assertNear(dragged.knob(.end), b, "where it ended") }
        else { XCTAssertLessThan(distance(b, dragged.outline, .edge), 1, "on its edge") }
        // Back near where it began, it follows still.
        XCTAssertNotNil(drag.shape(at: a + Point(1, 1), on: photo))
        return dragged
    }

    static func assertNear(_ a: Point?, _ b: Point, within: Double = 0.05, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let a else { return XCTFail("nowhere: \(what)", file: file, line: line) }
        XCTAssertLessThan(length(a - b), within, "\(what): \(a), not \(b)", file: file, line: line)
    }

    static func distance(_ point: Point, _ outline: MaskOutline, _ handle: MaskHandle) -> Double {
        var nearest = Double.infinity
        for line in outline.lines where line.handle == handle {
            for (a, b) in zip(line.points, line.points.dropFirst()) {
                let along = b - a, t = dot(point - a, along) / dot(along, along)
                nearest = min(nearest, length(a + along * min(max(t, 0), 1) - point))
            }
        }
        return nearest
    }

    // MARK: Drags

    /// Each handle ends as far from the pointer as it was taken, and what it doesn't move stays.
    func testDraggingALinearGradient() throws {
        var random = SeededRandom(158)
        for (name, photo) in Self.photos {
            for _ in 0..<6 {
                let drawn = try Self.drawn(.linearGradient, on: photo, &random)
                let start = try XCTUnwrap(drawn.knob(.start)), end = try XCTUnwrap(drawn.knob(.end)), move = Point(37, -52)
                for (handle, moved) in [(.start, [true, false]), (.end, [false, true]), (.line, [true, true])] as [(MaskHandle, [Bool])] {
                    var dragged = drawn
                    // The view can be zoomed in on the way.
                    dragged.drag(handle, from: try XCTUnwrap(drawn.knob(handle)), by: [Point(5, 5), Point(-200, 80), move])
                    // A lens's distortion, or a perspective, bends what's moved as a whole a little.
                    let within = handle == .line ? 12 : 0.05
                    Self.assertNear(dragged.knob(.start), start + (moved[0] ? move : .zero), within: within, "\(name), \(handle) moves the start")
                    Self.assertNear(dragged.knob(.end), end + (moved[1] ? move : .zero), within: within, "\(name), \(handle) moves the end")
                }
            }
        }
    }

    func testDraggingARadialGradient() throws {
        var random = SeededRandom(159)
        for (name, photo) in Self.photos {
            for _ in 0..<6 {
                var drawn = try Self.drawn(.radialGradient, on: photo, &random)
                guard case .radial(let circle) = drawn.shape else { return XCTFail() }
                let center = try XCTUnwrap(drawn.knob(.center))
                /// What's changed of the shape, which must be only this.
                func radial(_ shape: MaskShape, _ same: [PartialKeyPath<RadialGradientModule>], from before: RadialGradientModule, _ what: String) -> RadialGradientModule {
                    guard case .radial(let radial) = shape else { XCTFail(); return before }
                    for key in same {
                        XCTAssertTrue((radial[keyPath: key] as? SIMD2<Float>) == (before[keyPath: key] as? SIMD2<Float>) && (radial[keyPath: key] as? Float) == (before[keyPath: key] as? Float), "\(what) leaves \(key)")
                    }
                    return radial
                }
                // Out along one side: only that axis is longer, and its end is there.
                let side = try XCTUnwrap(drawn.knob(.side(2))), out = (side - center) * 0.4
                var dragged = drawn
                dragged.drag(.side(2), from: side, by: [Point(9, 9), out])
                Self.assertNear(dragged.knob(.side(2)), side + out, within: 3, "\(name), a side")
                let stretched = radial(dragged.shape, [\.center, \.rotation, \.feather, \.radius.y], from: circle, name)
                XCTAssertGreaterThan(stretched.radius.x, circle.radius.x * 1.2, name)
                drawn = dragged
                // Turned until its first axis is under the pointer: by the knob, from beside it.
                let knob = try XCTUnwrap(drawn.knob(.rotation)), to = center + Point(knob.y - center.y, center.x - knob.x)
                dragged.drag(.rotation, from: knob, by: [Point(3, 3), to - knob])
                let turned = radial(dragged.shape, [\.center, \.radius, \.feather], from: stretched, name)
                let shift = abs(remainder(Double(turned.rotation - stretched.rotation), 180))
                XCTAssertEqual(shift, 90, accuracy: 4, "\(name), a quarter turn")
                // The knob and the pointer are on the same side, seen from the middle.
                let now = try XCTUnwrap(dragged.knob(.rotation)) - center
                XCTAssertGreaterThan(dot(now, to - center) / length(now) / length(to - center), 0.99, name)
                drawn = dragged
                // Its edge goes with the pointer, in every direction, and keeps its proportions.
                let edge = try XCTUnwrap(drawn.outline.lines.first { $0.handle == .edge }).points[9], further = (edge - center) * 0.5
                dragged.drag(.edge, from: edge, by: [Point(2, 9), further])
                XCTAssertLessThan(Self.distance(edge + further, dragged.outline, .edge), 3, "\(name), the edge")
                let resized = radial(dragged.shape, [\.center, \.rotation, \.feather], from: turned, name)
                XCTAssertEqual(resized.radius.x / resized.radius.y, turned.radius.x / turned.radius.y, accuracy: 1e-3, name)
                drawn = dragged
                // The ring.
                let ring = try XCTUnwrap(drawn.knob(.feather)), inward = (center - ring) * 0.3
                dragged.drag(.feather, from: ring, by: [Point(3, 3), inward])
                Self.assertNear(dragged.knob(.feather), ring + inward, within: 3, "\(name), the ring")
                let softer = radial(dragged.shape, [\.center, \.rotation, \.radius], from: resized, name)
                XCTAssertGreaterThan(softer.feather, resized.feather, name)
                drawn = dragged
                // All of it, by its middle.
                dragged.drag(.center, from: center + Point(4, -3), by: [Point(80, 9), Point(-31, 44)])
                Self.assertNear(dragged.knob(.center), center + Point(-31, 44), within: 0.5, "\(name), the middle")
                _ = radial(dragged.shape, [\.radius, \.rotation, \.feather], from: softer, name)
            }
        }
    }

    /// Scrolling or pinching in the middle of a drag: the handle is under the pointer still.
    func testZoomingDuringADrag() throws {
        let map = PointMap(TestGraphs.graph([GradientMaskTests.turn, GradientMaskTests.crop]), width: 2400, height: 1600, context: RenderContext())
        let before = PhotoOnScreen(map, Viewport(), in: Self.view), after = PhotoOnScreen(map, Viewport(zoom: 3, pan: Point(120, -40)), in: Self.view)
        var random = SeededRandom(2)
        let drawn = try Self.drawn(.linearGradient, on: before, &random), end = try XCTUnwrap(drawn.knob(.end))
        var drag = MaskDrag(.end, of: "mask", shape: drawn.shape, at: end, on: before)
        XCTAssertNotNil(drag.shape(at: end + Point(20, 20), on: before))
        let shape = try XCTUnwrap(drag.shape(at: Point(333, 222), on: after))
        Self.assertNear(Dragged(shape: shape, photo: after).knob(.end), Point(333, 222), "the end")
    }

    /// Dragged as far as they go, a mask can still be taken hold of and brought back.
    func testNothingIsLost() throws {
        for (name, photo) in Self.photos where name.hasSuffix(" 1.0x") {
            for (handle, away) in [(.edge, 0), (.side(0), 0), (.side(3), -1), (.feather, 0), (.feather, 3)] as [(MaskHandle, Double)] {
                var random = SeededRandom(7), mask = try Self.drawn(.radialGradient, on: photo, &random)
                let center = try XCTUnwrap(mask.knob(.center))
                func place(_ handle: MaskHandle) throws -> Point {
                    try XCTUnwrap(mask.knob(handle) ?? mask.outline.lines.first { $0.handle == handle }?.points[4], name)
                }
                let from = try place(handle)
                mask.drag(handle, from: from, by: [(center - from) * (1 - away)])
                guard case .radial(let radial) = mask.shape else { return XCTFail() }
                XCTAssertTrue(radial.radius.x >= MaskShape.smallest && radial.radius.y >= MaskShape.smallest && (0...1).contains(radial.feather), "\(name), \(handle)")
                XCTAssertEqual(mask.outline.handle(at: center), .center, "\(name), \(handle)")
                // The ring is between the two, and apart from both.
                if handle == .feather {
                    XCTAssertEqual(radial.feather, away == 0 ? 1 : 0, accuracy: 1e-5)
                    let ring = try place(.feather)
                    XCTAssertEqual(mask.outline.handle(at: ring), .feather, name)
                    XCTAssertGreaterThan(length(ring - center), 10, name)
                    XCTAssertGreaterThan(Self.distance(ring, mask.outline, .edge), 6, name)
                }
                let back = try place(handle)
                mask.drag(handle, from: back, by: [Point(3, 0), (back == center ? Point(0, 90) : (back - center) / length(back - center) * (away == 3 ? -30 : 90))])
                XCTAssertNotEqual(mask.shape, .radial(radial), "\(name), \(handle)")
            }
        }
    }

    /// The numbers a stored edit can hold, whatever they are.
    func testAnyNumbers() {
        let numbers: [Float] = [0, 0.5, 1, -3, 1e-30, 1e20, -1e38, .greatestFiniteMagnitude, .infinity, .nan]
        var random = SeededRandom(160)
        func number() -> Float { numbers.randomElement(using: &random)! }
        for i in 0..<400 {
            var linear = LinearGradientModule(), radial = RadialGradientModule()
            (linear.start, linear.end) = (SIMD2(number(), number()), SIMD2(number(), number()))
            (radial.center, radial.radius, radial.rotation, radial.feather) = (SIMD2(number(), number()), SIMD2(number(), number()), number(), number())
            for shape in [MaskShape.linear(linear), .radial(radial)] {
                let outline = MaskOutline(shape, on: Self.photos[i % Self.photos.count].photo)
                XCTAssertTrue(outline.knobs.allSatisfy { $0.point.x.isFinite && $0.point.y.isFinite }, "\(shape)")
                XCTAssertTrue(outline.lines.allSatisfy { $0.points.allSatisfy { $0.x.isFinite && $0.y.isFinite } }, "\(shape)")
                _ = outline.handle(at: Point(450, 300))
            }
        }
    }

    /// The view shows the same part of the photo as the preview is drawn with.
    func testPointsFollowTheView() {
        let map = PointMap(EditGraph(), width: 2400, height: 1600, context: RenderContext())
        for viewport in [Viewport(zoom: 3, pan: Point(120, -40), margin: 26), Viewport(zoom: 8, pan: Point(900, -1300))] {
            let photo = PhotoOnScreen(map, viewport, in: Self.view), region = viewport.visibleRegion(image: Point(2400, 1600), view: Self.view)
            Self.assertNear(photo.onPhoto(.zero) / photo.proportions, Point(region.x, region.y), within: 1e-9, "top left")
            Self.assertNear(photo.onPhoto(Self.view) / photo.proportions, Point(region.x + region.width, region.y + region.height), within: 1e-9, "bottom right")
        }
    }

    // MARK: Taking hold

    func testWhatAPressTakes() throws {
        let photo = Self.photos[0].photo
        var linear = LinearGradientModule()
        (linear.start, linear.end) = (SIMD2(0.3, 0.3), SIMD2(0.7, 0.6))
        let line = Dragged(shape: .linear(linear), photo: photo), start = try XCTUnwrap(line.knob(.start)), end = try XCTUnwrap(line.knob(.end))
        XCTAssertEqual(line.outline.handle(at: start + Point(5, 5)), .start)
        XCTAssertEqual(line.outline.handle(at: end + Point(0, -9)), .end)
        XCTAssertEqual(line.outline.handle(at: start + (end - start) * 0.2), .line, "anywhere along it")
        XCTAssertNil(line.outline.handle(at: start + Point(60, -60)), "the photo, to pan it or to see it before")
        // The lines that show how far it goes aren't handles, or they'd be in the way.
        let across = try XCTUnwrap(line.outline.lines.first { $0.handle == nil }?.points)
        XCTAssertNil(line.outline.handle(at: across[4]))

        var radial = RadialGradientModule()
        (radial.center, radial.radius, radial.rotation) = (SIMD2(0.5, 0.5), SIMD2(0.3, 0.15), 20)
        let ellipse = Dragged(shape: .radial(radial), photo: photo)
        for handle in [.center, .side(0), .side(1), .side(2), .side(3), .rotation, .feather] as [MaskHandle] {
            let at = try XCTUnwrap(ellipse.knob(handle), "\(handle)")
            for near in [Point(0, 0), Point(6, 0), Point(-4, 4)] { XCTAssertEqual(ellipse.outline.handle(at: at + near), handle) }
        }
        for (handle, i) in [(.edge, 9), (.edge, 30), (.feather, 20)] as [(MaskHandle, Int)] {
            XCTAssertEqual(ellipse.outline.handle(at: try XCTUnwrap(ellipse.outline.lines.first { $0.handle == handle }).points[i]), handle)
        }
        XCTAssertNil(ellipse.outline.handle(at: try XCTUnwrap(ellipse.knob(.center)) + Point(20, 0)), "nor all of its inside")

        // Close together, the nearest one.
        let between = Dragged(shape: .linear({ var m = linear; m.end = m.start + SIMD2(0.012, 0); return m }()), photo: photo)
        let a = try XCTUnwrap(between.knob(.start)), b = try XCTUnwrap(between.knob(.end))
        XCTAssertLessThan(length(b - a), 11)
        XCTAssertEqual(between.outline.handle(at: a - Point(2, 0)), .start)
        XCTAssertEqual(between.outline.handle(at: b + Point(2, 0)), .end)
    }

    // MARK: Fingers

    /// A handle takes 44 points, and the nearest one is taken. One finger inside a radial mask moves it.
    func testWhatAFingerTakes() throws {
        func taken(_ shape: MaskShape, _ photo: PhotoOnScreen, _ fingers: Point...) -> MaskHandle? { MaskDrag(fingers, of: "mask", shape: shape, on: photo, for: .finger)?.handle }
        for (name, photo) in Self.photos where name.hasSuffix(" 1.0x") {
            for shape in [MaskShape(placing: .linearGradient, on: photo), MaskShape(placing: .radialGradient, on: photo)] {
                let outline = MaskOutline(shape, on: photo, for: .finger), knobs = outline.knobs
                for knob in knobs {
                    for i in 0..<8 {
                        let angle = Double(i) * .pi / 4, beside = Point(cos(angle), sin(angle)) * 21.9
                        let finger = knob.point + beside
                        let nearest = knobs.min { length($0.point - finger) < length($1.point - finger) }!
                        XCTAssertEqual(taken(shape, photo, finger), nearest.handle, "\(name), beside \(knob.handle)")
                    }
                    XCTAssertTrue(knob.point.x > 0 && knob.point.y > 0 && knob.point.x < Self.view.x && knob.point.y < Self.view.y, "\(name), \(knob.handle) is on screen")
                }
            }
            // Where it's placed.
            let linear = Dragged(shape: MaskShape(placing: .linearGradient, on: photo), photo: photo), radial = Dragged(shape: MaskShape(placing: .radialGradient, on: photo), photo: photo)
            Self.assertNear(radial.knob(.center), Self.view / 2, "\(name), the middle")
            let start = try XCTUnwrap(linear.knob(.start)), end = try XCTUnwrap(linear.knob(.end))
            Self.assertNear((start + end) / 2, Self.view / 2, "\(name), the middle")
            XCTAssertTrue(start.y < end.y && abs(start.x - end.x) < 0.01, "\(name), strongest at the top")

            let side = try XCTUnwrap(radial.knob(.side(1))), out = side - Self.view / 2
            let inside = Point(out.y, -out.x) * 0.5 + out * 0.2, outside = out * 1.6 + Point(60, 0)
            XCTAssertEqual(taken(radial.shape, photo, Self.view / 2 + inside), .center, "\(name), its inside")
            for shape in [linear.shape, radial.shape] { XCTAssertNil(taken(shape, photo, Self.view / 2 + outside), "\(name), the photo") }
        }
    }

    /// Two fingers on a radial mask, or around it, take it with them. Off it, or on a linear one,
    /// they're for the photo.
    func testTwoFingers() throws {
        var random = SeededRandom(159)
        for (name, photo) in Self.photos {
            // Not all of it's straight lines on screen through a lens, or a perspective.
            let within: Double = name.contains("all") || name.contains("straightened") ? 15 : 1
            for _ in 0..<6 {
                var mask = try Self.drawn(.radialGradient, on: photo, &random)
                guard case .radial(let before) = mask.shape else { return XCTFail() }
                if mask.shape.fills(photo) { continue }
                let center = try XCTUnwrap(mask.knob(.center)), side = try XCTUnwrap(mask.knob(.side(0)))
                for spread in [0.5, 1.4] {
                    let apart = Point(side.y - center.y, center.x - side.x) * spread, middle = center + Point(8, 5)
                    let fingers = [middle + apart, middle - apart]
                    var drag = try XCTUnwrap(MaskDrag(fingers, of: "mask", shape: mask.shape, on: photo, for: .finger), name)
                    XCTAssertNil(drag.handle)
                    XCTAssertNil(drag.shape(at: fingers, on: photo))
                    XCTAssertNotNil(drag.shape(at: [fingers[0] + Point(5, 0), fingers[1]], on: photo))
                    // Half as large, a sixth of a turn, and moved.
                    func moved(_ p: Point) -> Point {
                        let d = (p - center) * 0.5, c = 0.5, s = 3.0.squareRoot() / 2
                        let x = d.x * c - d.y * s, y = d.x * s + d.y * c
                        return Point(center.x + 30 + x, center.y - 20 + y)
                    }
                    mask.shape = try XCTUnwrap(drag.shape(at: fingers.map(moved), on: photo))
                    Self.assertNear(mask.knob(.center), moved(center), within: within, "\(name), the middle")
                    Self.assertNear(mask.knob(.side(0)), moved(side), within: within, "\(name), a side")
                    guard case .radial(let after) = mask.shape else { return XCTFail() }
                    XCTAssertEqual(after.feather, before.feather)
                    mask.shape = .radial(before)
                }
                let out = side - center, aside = center + Point(30, 0), off = [aside + out * 1.8, aside + out * 2.4]
                XCTAssertNil(MaskDrag(off, of: "mask", shape: mask.shape, on: photo, for: .finger), name)
                let line = try Self.drawn(.linearGradient, on: photo, &random), start = try XCTUnwrap(line.knob(.start))
                XCTAssertNil(MaskDrag([start - Point(40, 0), start + Point(40, 0)], of: "mask", shape: line.shape, on: photo, for: .finger), name)
            }
        }
        // Down to nothing, there's something left to take hold of.
        let photo = Self.photos[0].photo, shape = MaskShape(placing: .radialGradient, on: photo), middle = Self.view / 2
        var drag = try XCTUnwrap(MaskDrag([middle - Point(50, 0), middle + Point(50, 0)], of: "mask", shape: shape, on: photo, for: .finger))
        guard case .radial(let small) = drag.shape(at: [middle, middle], on: photo) else { return XCTFail() }
        XCTAssertGreaterThanOrEqual(small.radius.min(), MaskShape.smallest)
    }

    /// Zoomed in until there's only its inside to see, fingers move and zoom the photo.
    func testInsideOfALargeMaskTheFingersAreForThePhoto() throws {
        let map = PointMap(EditGraph(), width: 2400, height: 1600, context: RenderContext()), middle = Self.view / 2
        let shape = MaskShape(placing: .radialGradient, on: PhotoOnScreen(map, Viewport(), in: Self.view))
        for (zoom, isMask) in [(1.0, true), (2.5, true), (8.0, false)] {
            let photo = PhotoOnScreen(map, Viewport(zoom: zoom), in: Self.view)
            XCTAssertEqual(MaskDrag([middle + Point(-60, 40)], of: "mask", shape: shape, on: photo, for: .finger)?.handle, isMask ? .center : nil, "\(zoom)x")
            XCTAssertEqual(MaskDrag([middle - Point(50, 0), middle + Point(50, 0)], of: "mask", shape: shape, on: photo, for: .finger) != nil, isMask, "\(zoom)x")
            XCTAssertEqual(MaskDrag([middle], of: "mask", shape: shape, on: photo, for: .finger)?.handle, .center, "its middle can be seen")
        }
    }

    /// The outline is where the mask itself is: 1 at its start, 0 at its end, and as far as the
    /// ring and the edge say.
    func testTheOutlineIsWhereTheMaskIs() throws {
        var linear = LinearGradientModule(), radial = RadialGradientModule()
        (linear.start, linear.end) = (SIMD2(0.35, 0.3), SIMD2(0.6, 0.75))
        (radial.center, radial.radius, radial.rotation, radial.feather) = (SIMD2(0.45, 0.5), SIMD2(0.22, 0.13), 35, 0.4)
        let view = Point(840, 640)
        for (tools, isCropFirst) in [([], false), ([GradientMaskTests.crop], false), ([GradientMaskTests.turn, FlipModule(orientation: 6)], false),
                                     ([GradientMaskTests.turn, FlipModule(orientation: 6), GradientMaskTests.crop], true)] as [([any Tool], Bool)] {
            /// Some of darktable's edits crop before they straighten.
            func framed(_ tools: [any Tool]) -> EditGraph {
                var graph = TestGraphs.graph(tools)
                if isCropFirst { graph.rewire(["crop"] + graph.path().filter { $0 != "crop" }) }
                return graph
            }
            let graph = framed(tools), size = RegionRender.outputSize(sourceWidth: 480, sourceHeight: 320, graph: graph, context: RenderContext())
            let viewport = Viewport(), shown = viewport.displayedSize(Point(Double(size.width), Double(size.height)), in: view)
            let photo = PhotoOnScreen(PointMap(graph, width: 480, height: 320, context: RenderContext()), viewport, in: view)
            func check(_ mask: any GradientMask, _ shape: MaskShape, _ expected: [(handle: MaskHandle?, Int, Float)]) throws {
                let picture = try XCTUnwrap(Pipeline.mask(of: "mask", photo: GraphRenderTests.smooth(width: 480, height: 320), graph: GradientMaskTests.masking("exposure", mask, in: framed(tools + [TestGraphs.bright]))))
                let outline = MaskOutline(shape, on: photo)
                for (handle, index, value) in expected {
                    let line = outline.lines.filter { $0.handle == handle }[index].points
                    for point in line.dropFirst(line.count / 3).prefix(line.count / 3) {
                        let at = (point - (view - shown) / 2) / shown * Point(Double(picture.width), Double(picture.height))
                        let (x, y) = (Int(at.x), Int(at.y))
                        guard (0..<picture.width).contains(x), (0..<picture.height).contains(y) else { continue }
                        XCTAssertEqual(picture.rgb(x, y).x, value, accuracy: 0.03, "\(tools.count) tools, \(isCropFirst), \(String(describing: handle)), at \(x), \(y)")
                    }
                }
            }
            try check(linear, .linear(linear), [(nil, 0, 1), (nil, 1, 0)])
            try check(radial, .radial(radial), [(.edge, 0, 0), (.feather, 0, 1)])
        }
    }
}
