import LightmillTestSupport
import XCTest
import LightmillCore

/// Which renders the editor may show: a zoomed-in piece that finishes late never lands on a
/// photo it wasn't made for (#114).
final class PreviewSlotsTests: XCTestCase {
    typealias Slots = PreviewSlots<String>

    func subject(_ photo: String = "a", _ change: (inout EditGraph) -> Void = { _ in }) -> Slots.Subject {
        var h = EditGraph.defaults(isRaw: true)
        change(&h)
        return Slots.Subject(photo: photo, shape: RegionRender.shape(h, context: RenderContext()))
    }

    func piece(_ subject: Slots.Subject, x: Double = 0.25) -> Slots.Piece {
        Slots.Piece(subject: subject, region: NormalizedRect(x: x, y: 0.25, width: 0.5, height: 0.5), photoWidthOnScreen: 6000)
    }

    func crop(_ h: inout EditGraph) {
        var c = CropModule(); c.left = 0.2; c.bottom = 0.8
        h.update(c)
    }

    /// The same tools in another order put things in other places.
    func testTheShapeFollowsTheOrder() {
        let turned = subject { $0 = TestGraphs.graph([TestGraphs.turned, TestGraphs.cropped]) }
        XCTAssertEqual(turned, subject { $0 = TestGraphs.graph([TestGraphs.turned, FlipModule(orientation: 0), TestGraphs.cropped]) })
        XCTAssertNotEqual(turned, subject {
            $0 = TestGraphs.graph([TestGraphs.turned, TestGraphs.cropped])
            $0.rewire(["crop", "rotate_perspective"])
        })
    }

    func testAPieceThatFinishesAfterTheViewZoomedOutIsNotShown() {
        var slots = Slots()
        _ = slots.show("photo", in: .edited, of: subject())
        XCTAssertNil(slots.want(piece(subject())))
        // Geometry opens (no piece wanted) while the piece is still being rendered.
        XCTAssertNil(slots.want(nil))
        let late = slots.finish("piece", for: piece(subject()))
        XCTAssertFalse(late.shown)
        XCTAssertEqual(late.free, "piece")
        XCTAssertNil(slots[.detail])
        XCTAssertEqual(slots[.edited], "photo")
    }

    /// The bug as found: a cropped photo, zoomed in; Geometry shows it uncropped.
    func testAPieceOfTheCroppedPhotoIsNotShownOverTheWholeOne() {
        var slots = Slots()
        let cropped = subject("a", crop)
        _ = slots.show("cropped", in: .edited, of: cropped)
        _ = slots.want(piece(cropped))
        XCTAssertTrue(slots.finish("piece", for: piece(cropped)).shown)
        XCTAssertEqual(slots[.detail], "piece")
        // Even if nobody takes the piece away, it isn't drawn over another shape.
        _ = slots.show("whole", in: .edited, of: subject())
        XCTAssertNil(slots[.detail])
        // Asking for a piece of what's shown now takes the old one away.
        XCTAssertEqual(slots.want(piece(subject())), "piece")
    }

    /// Whichever finishes first, the photo or its piece, they're never shown mismatched.
    func testAPieceWaitsForItsPhoto() {
        var slots = Slots()
        _ = slots.show("before the turn", in: .edited, of: subject())
        let turned = subject { $0.update(FlipModule(orientation: 6)) }
        _ = slots.want(piece(turned))
        XCTAssertTrue(slots.finish("piece", for: piece(turned)).shown)
        XCTAssertNil(slots[.detail])
        _ = slots.show("after the turn", in: .edited, of: turned)
        XCTAssertEqual(slots[.detail], "piece")
    }

    func testAnotherPhotoRegionOrGeometryMakesAPieceUnwanted() {
        let started = piece(subject())
        let straightened = subject {
            var m = RotatePerspectiveModule(); m.rotation = 1
            $0.update(m.autoCropped(width: 600, height: 400))
        }
        for now in [piece(subject("b")), piece(subject(), x: 0.3), piece(straightened), piece(subject("a", crop))] {
            var slots = Slots()
            _ = slots.want(started)
            _ = slots.want(now)
            XCTAssertFalse(slots.finish("late", for: started).shown)
            XCTAssertTrue(slots.finish("now", for: now).shown)
        }
    }

    /// While a slider moves, pieces a step behind are shown, or the picture would freeze.
    func testLightAndColorDontMakeAPieceUnwanted() {
        let brighter = subject {
            var e = ExposureModule(); e.exposure = 2
            $0.update(e)
        }
        XCTAssertEqual(subject(), brighter)
        var slots = Slots()
        _ = slots.show("photo", in: .edited, of: subject())
        _ = slots.want(piece(subject()))
        XCTAssertTrue(slots.finish("step 1", for: piece(subject())).shown)
        // The next step keeps showing the last one until it's done, then gives it back.
        XCTAssertNil(slots.want(piece(brighter)))
        XCTAssertEqual(slots[.detail], "step 1")
        XCTAssertEqual(slots.finish("step 2", for: piece(brighter)).free, "step 1")
        XCTAssertEqual(slots[.detail], "step 2")
    }

    /// A crop of the whole photo, or one that's switched off, is no crop.
    func testShapeIsWhatTheEditDoes() {
        XCTAssertEqual(subject { $0.update(CropModule()) }, subject())
        XCTAssertEqual(subject {
            self.crop(&$0)
            $0.setEnabled(false, NodeID(.crop))
        }, subject())
        XCTAssertNotEqual(subject("a", crop), subject())
    }

    /// The red overlay of a mask waits for its photo too, and can be put away.
    func testAnOverlayIsOnlyOverItsPhoto() {
        var slots = Slots()
        _ = slots.show("cropped", in: .edited, of: subject("a", crop))
        _ = slots.show("red", in: .overlay, of: subject())
        XCTAssertNil(slots[.overlay])
        _ = slots.show("whole", in: .edited, of: subject())
        XCTAssertEqual(slots[.overlay], "red")
        XCTAssertEqual(slots.hide(.overlay), "red")
        XCTAssertNil(slots[.overlay])
        XCTAssertNil(slots.hide(.overlay))
    }
}
