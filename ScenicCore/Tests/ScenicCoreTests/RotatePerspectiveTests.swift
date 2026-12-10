import XCTest
@testable import ScenicCore

final class RotatePerspectiveTests: XCTestCase {
    /// darktable 5.6's renders of a 3000×2000 dot grid ("generic" model, no crop): each
    /// case's canvas, and where dots went (source x, y → output x, y; pixel centres at
    /// whole numbers). Measured with darktable-cli; see DECISIONS.md.
    struct Reference { var rot = 0.0, lv = 0.0, lh = 0.0, shear = 0.0; var canvas: (Int, Int); var pairs: [[Double]]; var tolerance: Double }
    let references: [Reference] = [
        .init(rot: 5, canvas: (3162, 2253), pairs: [[100, 100, 108.34, 352.28], [2900, 100, 2897.68, 108.24], [100, 1900, 265.22, 2145.44], [2900, 1900, 3054.56, 1901.4]], tolerance: 0.6),
        .init(shear: 0.1, canvas: (3199, 2299), pairs: [[100, 100, 110, 110], [2900, 100, 2910, 390], [100, 1900, 290, 1910], [2900, 1900, 3090, 2190]], tolerance: 0.6),
        .init(lv: 0.1, canvas: (3149, 2000), pairs: [[100, 100, 112.68, 109.93], [2900, 100, 3037.2, 109.94], [100, 1100, 185.37, 1149.21], [2900, 1900, 2911.35, 1909.08]], tolerance: 0.6),
        .init(lh: 0.1, canvas: (3000, 2099), pairs: [[100, 100, 110.11, 108.29], [2900, 100, 2909.23, 192.2], [100, 1900, 110.12, 1991.63], [2900, 1900, 2909.23, 1907.71]], tolerance: 0.6),
        .init(rot: -3, lv: 0.05, lh: 0.03, canvas: (3098, 2155), pairs: [[100, 100, 134.56, 113.27], [2900, 100, 2990.36, 291.98], [100, 1900, 102.34, 1942.36], [2900, 1900, 2838.08, 2057.8]], tolerance: 1.0),
    ]

    func testGeometryMatchesDarktable() {
        for r in references {
            var m = RotatePerspectiveModule()
            m.rotation = Float(r.rot); m.lensShiftV = Float(r.lv); m.lensShiftH = Float(r.lh); m.shear = Float(r.shear)
            m.cropMode = 0
            let size = m.outputSize(inputWidth: 3000, inputHeight: 2000)
            XCTAssertEqual(size.width, r.canvas.0, accuracy: 1, "\(r)")
            XCTAssertEqual(size.height, r.canvas.1, accuracy: 1, "\(r)")
            for p in r.pairs {
                let src = m.inputPoint(x: p[2], y: p[3], inputWidth: 3000, inputHeight: 2000)
                XCTAssertEqual(src.x, p[0], accuracy: r.tolerance, "\(r) \(p)")
                XCTAssertEqual(src.y, p[1], accuracy: r.tolerance, "\(r) \(p)")
            }
        }
    }

    func testRoundTripsDarktableParams() throws {
        var m = RotatePerspectiveModule()
        m.rotation = 0.56; m.lensShiftV = 0.054; m.cropLeft = 0.006; m.cropRight = 0.994; m.cropMode = 1
        var guides = m.guides; guides[0] = 7; m.guides = guides
        let blob = m.darktableBlob()
        XCTAssertEqual(blob.count, 892)
        let back = try RotatePerspectiveModule(darktable: blob, version: 5)
        XCTAssertEqual(back, m)
        XCTAssertThrowsError(try RotatePerspectiveModule(darktable: blob, version: 4))
    }

    func testStraighteningRotatesAndCropsToPhoto() {
        // A horizontal edge tilted by 2°: rotating by -2° levels it.
        let w = 400, h = 300
        var px = [Float](repeating: 0, count: w * h * 4)
        let slope = tan(2 * Float.pi / 180)
        for y in 0..<h { for x in 0..<w {
            let edge = Float(h) / 2 - (Float(x) - Float(w) / 2) * slope   // rises to the right (y down)
            let v: Float = Float(y) > edge ? 1 : 0.2
            for c in 0..<3 { px[4 * (y * w + x) + c] = v }; px[4 * (y * w + x) + 3] = 1
        } }
        var image = ImageBuffer(width: w, height: h, pixels: px)
        var m = RotatePerspectiveModule()
        m.rotation = -2
        m = m.autoCropped(width: w, height: h)
        let size = m.outputSize(inputWidth: w, inputHeight: h)
        m.process(&image, context: RenderContext())
        XCTAssertEqual(image.width, size.width)
        // Same proportions as the photo, a little smaller, and no empty (black) corners.
        XCTAssertEqual(Double(image.width) / Double(image.height), 4.0 / 3, accuracy: 0.02)
        XCTAssertLessThan(image.width, w)
        XCTAssertGreaterThan(image.width, w * 9 / 10)
        for (x, y) in [(0, 0), (image.width - 1, 0), (0, image.height - 1), (image.width - 1, image.height - 1)] {
            XCTAssertGreaterThan(image.pixels[4 * (y * image.width + x)], 0.15, "corner \(x),\(y)")
        }
        // The edge is level: the row where it crosses is the same at the left and right.
        func edgeRow(_ x: Int) -> Int { (0..<image.height).first { image.pixels[4 * ($0 * image.width + x)] > 0.6 } ?? -1 }
        XCTAssertEqual(edgeRow(10), edgeRow(image.width - 10), accuracy: 1)
    }

    func testIdentityLeavesThePhotoAlone() {
        let image = ImageBuffer(width: 8, height: 6, pixels: (0..<(8 * 6 * 4)).map { Float($0) })
        var out = image
        RotatePerspectiveModule().process(&out, context: RenderContext())
        XCTAssertEqual(out, image)
        XCTAssertEqual(RotatePerspectiveModule().autoCropped(width: 8, height: 6).cropRight, 1)
    }

    /// The on-screen controls mean what they say whatever the orientation: rendering with
    /// Orientation after it, "vertical" widens the top of the photo as shown and the angle
    /// turns it counter-clockwise as shown.
    func testControlsFollowOrientation() {
        let w = 60, h = 40
        // A bright dot near the top-left of the photo as shown, for each orientation.
        for o: Int32 in [0, 1, 2, 3, 4, 5, 6, 7] {
            let flip = FlipModule(orientation: o)
            var m = RotatePerspectiveModule()
            m.setDisplayed(rotation: 0, vertical: 0.3, horizontal: 0, orientation: o)
            XCTAssertEqual(m.displayed(orientation: o).vertical, 0.3, accuracy: 1e-6)
            // Probe: where do the shown photo's top corners go? With the top widened,
            // they move apart more than the bottom ones.
            func shownWidths(_ m: RotatePerspectiveModule) -> (top: Double, bottom: Double) {
                var img = ImageBuffer(width: w, height: h)
                for y in 0..<h { for x in 0..<w { img.setRGB(x, y, SIMD3(Float(x), Float(y), 1)) } }
                var flipped = img
                flip.process(&flipped, context: RenderContext())   // shown, before warping
                // Mark the shown corners in the source, warp, then show.
                var warped = img
                m.process(&warped, context: RenderContext())
                flip.process(&warped, context: RenderContext())
                // The shown image's rows near top and bottom: how much of the source's
                // extent they cover (more coverage = narrower; less = widened).
                func span(_ row: Int) -> Double {
                    var xs: [Float] = []
                    for x in 0..<warped.width {
                        let p = warped.rgb(x, row)
                        if p.z > 0.5 { xs.append(warped.width > warped.height ? p.x : p.y) }
                    }
                    _ = flipped
                    return Double(xs.count)
                }
                return (span(1), span(warped.height - 2))
            }
            let r = shownWidths(m)
            XCTAssertGreaterThan(r.top, r.bottom + 2, "orientation \(o)")
            // Rotation: a positive angle on screen turns the shown photo counter-clockwise:
            // its top-right corner moves up (is cut off before the top-left one is).
            var rot = RotatePerspectiveModule()
            rot.setDisplayed(rotation: 10, vertical: 0, horizontal: 0, orientation: o)
            rot.cropMode = 0
            XCTAssertEqual(rot.displayed(orientation: o).rotation, 10, accuracy: 1e-6)
            var img = ImageBuffer(width: w, height: h)
            for y in 0..<h { for x in 0..<w { img.setRGB(x, y, SIMD3(1, 1, 1)) } }
            rot.process(&img, context: RenderContext())
            flip.process(&img, context: RenderContext())
            // In the shown result, the top edge's photo starts lower at the left than at
            // the right when turned counter-clockwise.
            func firstLit(_ x: Int) -> Int { (0..<img.height).first { img.rgb(x, $0).x > 0.5 } ?? img.height }
            XCTAssertGreaterThan(firstLit(img.width / 4), firstLit(3 * img.width / 4), "orientation \(o)")
        }
    }

    func testHomographyInverse() {
        let h = Homography([1.1, 0.2, 3, -0.1, 0.9, 5, 1e-4, 2e-4, 1])
        let p = h.apply(10, 20), back = h.inverse.apply(p.x, p.y)
        XCTAssertEqual(back.x, 10, accuracy: 1e-9); XCTAssertEqual(back.y, 20, accuracy: 1e-9)
    }

    /// Drawing along a tilted horizon or a leaning wall gives the turn that levels it.
    func testLevellingALine() {
        // Rising to the right by 3° (y is down): turn clockwise 3°.
        let rise = Double(tanf(3 * .pi / 180))
        XCTAssertEqual(RotatePerspectiveModule.levelling(dx: 100, dy: -100 * rise), -3, accuracy: 1e-4)
        // Drawn right to left, the same.
        XCTAssertEqual(RotatePerspectiveModule.levelling(dx: -100, dy: 100 * rise), -3, accuracy: 1e-4)
        // Falling to the right: counter-clockwise.
        XCTAssertEqual(RotatePerspectiveModule.levelling(dx: 100, dy: 5), Float(atan2(5.0, 100) * 180 / .pi), accuracy: 1e-4)
        // Nearly upright (top leaning right by 4°): made upright, not level.
        let lean = Double(tanf(4 * .pi / 180))
        XCTAssertEqual(RotatePerspectiveModule.levelling(dx: 100 * lean, dy: -100), 4, accuracy: 1e-4)
        XCTAssertEqual(RotatePerspectiveModule.levelling(dx: 0, dy: 0), 0)

        // And the turn does level it: rotating the line's direction by the displayed
        // rotation (counter-clockwise on screen) makes it horizontal.
        let delta = Double(RotatePerspectiveModule.levelling(dx: 100, dy: -100 * rise)) * .pi / 180
        let (x, y) = (100.0, -100 * rise)
        let yAfter = -x * sin(delta) + y * cos(delta)   // CCW on screen with y down
        XCTAssertEqual(yAfter, 0, accuracy: 1e-6)
    }
}
