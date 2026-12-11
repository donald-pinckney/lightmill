import XCTest
@testable import LightmillCore

/// The editor preview's fit, zoom and pan.
final class ViewportTests: XCTestCase {
    let image = SIMD2<Double>(3000, 2000)   // landscape photo
    let view = SIMD2<Double>(400, 800)      // portrait phone canvas

    func testFitsTheWholePhoto() {
        XCTAssertEqual(Viewport.fitted(image, in: view), SIMD2(400, 400.0 * 2 / 3))
        let q = Viewport().quad(image: image, view: view)
        XCTAssertEqual(q.x, 1, accuracy: 1e-6)
        XCTAssertEqual(q.y, Float((400.0 * 2 / 3) / 800), accuracy: 1e-6)
        XCTAssertEqual(q.z, 0)
        XCTAssertEqual(q.w, 0)
    }

    /// The point under the fingers stays under them while zooming.
    func testZoomKeepsTheAnchorStill() {
        var v = Viewport()
        let view = SIMD2<Double>(400, 400)    // room to pan both ways at 3×
        let anchor = SIMD2<Double>(100, 50)   // right of and below the centre
        // The photo point under the anchor, in zoom-1 coordinates from the photo's centre.
        let before = (anchor - v.pan) / v.zoom
        v.zoom(by: 3, about: anchor, image: image, view: view, maxZoom: 8)
        XCTAssertEqual(v.zoom, 3)
        let after = (anchor - v.pan) / v.zoom
        XCTAssertEqual(after.x, before.x, accuracy: 1e-9)
        XCTAssertEqual(after.y, before.y, accuracy: 1e-9)
    }

    func testZoomStaysWithinLimits() {
        var v = Viewport()
        v.zoom(by: 0.5, about: .zero, image: image, view: view, maxZoom: 8)
        XCTAssertEqual(v.zoom, 1)
        v.zoom(by: 100, about: .zero, image: image, view: view, maxZoom: 8)
        XCTAssertEqual(v.zoom, 8)
    }

    /// Panning can't pull the photo's edge inside the view, and a dimension that's smaller
    /// than the view stays centred.
    func testPanIsClamped() {
        var v = Viewport(zoom: 2)
        v.pan(by: SIMD2(10_000, 10_000), image: image, view: view)
        // 800 × 533 on screen in an 400 × 800 view: 200 spare each side horizontally, none vertically.
        XCTAssertEqual(v.pan.x, 200, accuracy: 1e-9)
        XCTAssertEqual(v.pan.y, 0, accuracy: 1e-9)
        v.pan(by: SIMD2(-10_000, 0), image: image, view: view)
        XCTAssertEqual(v.pan.x, -200, accuracy: 1e-9)

        // Back to fit: everything recentres.
        v.zoom(by: 0.1, about: .zero, image: image, view: view, maxZoom: 8)
        XCTAssertEqual(v.pan, .zero)
    }

    func testQuadOffsetIsInDeviceCoordinates() {
        var v = Viewport(zoom: 4)
        v.pan(by: SIMD2(100, 40), image: image, view: view)
        let q = v.quad(image: image, view: view)
        XCTAssertEqual(q.z, Float(2 * 100.0 / 400), accuracy: 1e-6)
        XCTAssertEqual(q.w, Float(-2 * 40.0 / 800), accuracy: 1e-6, "down on screen is negative y")
    }
}

extension ViewportTests {
    func testVisibleRegion() {
        // Fitted: all of it.
        XCTAssertEqual(Viewport().visibleRegion(image: image, view: view), .full)
        // 2× in a square view, panned right by a quarter of the view: the left half's
        // middle part. Displayed 800 × 533 in 400 × 400.
        let square = SIMD2<Double>(400, 400)
        var v = Viewport(zoom: 2)
        v.pan(by: SIMD2(100, 0), image: image, view: square)
        let r = v.visibleRegion(image: image, view: square)
        XCTAssertEqual(r.x, 0.125, accuracy: 1e-9)
        XCTAssertEqual(r.width, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.y, (533.333 - 400) / 2 / 533.333, accuracy: 1e-4)
        XCTAssertEqual(r.height, 400 / 533.333, accuracy: 1e-4)
    }

    /// A region's quad lands exactly where that part of the whole photo's quad is.
    func testRegionQuadSitsOnTheWholeQuad() {
        var v = Viewport(zoom: 3)
        v.pan(by: SIMD2(-60, 25), image: image, view: view)
        let whole = v.quad(image: image, view: view)
        let region = NormalizedRect(x: 0.2, y: 0.6, width: 0.3, height: 0.25)
        let part = v.quad(image: image, view: view, region: region)
        // Left edge of the region: whole left edge + x · whole width (in NDC).
        let wholeLeft = whole.z - whole.x, partLeft = part.z - part.x
        XCTAssertEqual(partLeft, wholeLeft + Float(region.x) * 2 * whole.x, accuracy: 1e-5)
        // Top edge (NDC y up): whole top − y · whole height.
        let wholeTop = whole.w + whole.y, partTop = part.w + part.y
        XCTAssertEqual(partTop, wholeTop - Float(region.y) * 2 * whole.y, accuracy: 1e-5)
        XCTAssertEqual(part.x, whole.x * Float(region.width), accuracy: 1e-6)
    }
}
