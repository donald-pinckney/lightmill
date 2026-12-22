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

/// The margin around the fitted photo.
extension ViewportTests {
    /// Where the photo is in the view, in points from its top left corner.
    private func edges(_ v: Viewport, _ image: SIMD2<Double>, _ view: SIMD2<Double>,
                       _ region: NormalizedRect = .full) -> (left: Double, top: Double, right: Double, bottom: Double) {
        let q = v.quad(image: image, view: view, region: region)
        let x = SIMD2(Double(q.z - q.x), Double(q.z + q.x)), y = SIMD2(Double(q.w + q.y), Double(q.w - q.y))
        return ((x.x + 1) / 2 * view.x, (1 - y.x) / 2 * view.y, (x.y + 1) / 2 * view.x, (1 - y.y) / 2 * view.y)
    }

    /// At fit, the photo keeps its margin on the sides it would otherwise touch, and at
    /// least as much on the others, whatever its shape and the view's.
    func testFitKeepsTheMargin() {
        for image in [SIMD2<Double>(3000, 2000), SIMD2(2000, 3000), SIMD2(2000, 2000), SIMD2(6000, 1000)] {
            for view in [SIMD2<Double>(900, 700), SIMD2(400, 700)] {
                let e = edges(Viewport(margin: 24), image, view)
                XCTAssertEqual(min(e.left, e.top), 24, accuracy: 1e-3)
                XCTAssertEqual(e.left, view.x - e.right, accuracy: 1e-3)
                XCTAssertEqual(e.top, view.y - e.bottom, accuracy: 1e-3)
                XCTAssertEqual((e.right - e.left) / (e.bottom - e.top), image.x / image.y, accuracy: 1e-3)
            }
        }
    }

    /// The crop and level overlays fit the photo to the view inset by the margin; the photo
    /// itself must be exactly there.
    func testFitMatchesAViewInsetByTheMargin() {
        let view = SIMD2<Double>(831, 647), margin = 24.0
        let inset = Viewport.fitted(image, in: view - 2 * margin)
        let e = edges(Viewport(margin: margin), image, view)
        XCTAssertEqual(e.left, margin + (view.x - 2 * margin - inset.x) / 2, accuracy: 1e-3)
        XCTAssertEqual(e.top, margin + (view.y - 2 * margin - inset.y) / 2, accuracy: 1e-3)
        XCTAssertEqual(e.right - e.left, inset.x, accuracy: 1e-3)
        XCTAssertEqual(e.bottom - e.top, inset.y, accuracy: 1e-3)
    }

    /// Zoomed in, the photo reaches every edge of the view, and panned as far as it goes its
    /// own edge is at the view's: no margin is left inside.
    func testZoomedPhotoFillsTheView() {
        let view = SIMD2<Double>(900, 700)
        var v = Viewport(margin: 24)
        v.zoom(by: 3, about: SIMD2(-200, 100), image: image, view: view, maxZoom: 8)
        XCTAssertEqual(v.margin, 24)
        for push in [SIMD2<Double>(10_000, 10_000), SIMD2(-10_000, -10_000)] {
            v.pan(by: push, image: image, view: view)
            let e = edges(v, image, view)
            XCTAssertLessThanOrEqual(e.left, 1e-3)
            XCTAssertLessThanOrEqual(e.top, 1e-3)
            XCTAssertGreaterThanOrEqual(e.right, view.x - 1e-3)
            XCTAssertGreaterThanOrEqual(e.bottom, view.y - 1e-3)
            XCTAssertEqual(push.x > 0 ? e.left : e.right - view.x, 0, accuracy: 1e-3)
            XCTAssertEqual(push.y > 0 ? e.top : e.bottom - view.y, 0, accuracy: 1e-3)
        }
    }

    /// Zooming grows the photo smoothly out of the margin: a small step changes its size by
    /// that step, with no jump where the photo outgrows the view.
    func testZoomingOverTheMarginIsSmooth() {
        let view = SIMD2<Double>(900, 700)
        var v = Viewport(margin: 24)
        var last = v.displayedSize(image, in: view)
        for _ in 0..<40 {
            v.zoom(by: 1.01, about: .zero, image: image, view: view, maxZoom: 8)
            let size = v.displayedSize(image, in: view)
            XCTAssertEqual(size.x / last.x, 1.01, accuracy: 1e-9)
            XCTAssertEqual(v.pan, .zero)
            last = size
        }
    }

    /// A double-click zooms in on what's under the pointer, margin or not.
    func testZoomKeepsTheAnchorStillWithAMargin() {
        let view = SIMD2<Double>(900, 700), anchor = SIMD2<Double>(210, -130)
        var v = Viewport(margin: 24)
        func photoPoint(_ v: Viewport) -> SIMD2<Double> { (anchor - v.pan) / v.displayedSize(image, in: view) }
        let before = photoPoint(v)
        v.zoom(by: 3, about: anchor, image: image, view: view, maxZoom: 8)
        XCTAssertEqual(photoPoint(v).x, before.x, accuracy: 1e-9)
        XCTAssertEqual(photoPoint(v).y, before.y, accuracy: 1e-9)
    }

    /// The full-resolution detail covers the visible part of the photo: drawn over the
    /// preview, it fills the view exactly.
    func testVisibleRegionIsDrawnWhereItIsWithAMargin() {
        let view = SIMD2<Double>(900, 700)
        var v = Viewport(margin: 24)
        XCTAssertEqual(v.visibleRegion(image: image, view: view), .full)
        v.zoom(by: 4, about: SIMD2(120, 60), image: image, view: view, maxZoom: 8)
        let e = edges(v, image, view, v.visibleRegion(image: image, view: view))
        XCTAssertEqual(e.left, 0, accuracy: 1e-2)
        XCTAssertEqual(e.top, 0, accuracy: 1e-2)
        XCTAssertEqual(e.right, view.x, accuracy: 1e-2)
        XCTAssertEqual(e.bottom, view.y, accuracy: 1e-2)
    }

    /// Back to fit keeps the margin; a view too small for it doesn't turn the photo inside out.
    func testFitAgainAndTinyViews() {
        var v = Viewport(zoom: 3, pan: SIMD2(40, 10), margin: 24)
        v.fit()
        XCTAssertEqual(v, Viewport(margin: 24))
        XCTAssertEqual(v.displayedSize(image, in: SIMD2(30, 30)), .zero)
        XCTAssertEqual(v.visibleRegion(image: image, view: SIMD2(30, 30)).width, 0)
    }
}
