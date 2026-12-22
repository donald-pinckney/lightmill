import XCTest
@testable import LightmillCore

/// The Tone Equalizer's faders, at the heights the Mac and the iPhone give them.
final class FaderTrackTests: XCTestCase {
    let tracks = [148.0, 198.0].map { FaderTrack(height: $0, thumb: 22, range: -2...2) }

    /// The whole thumb is inside the track at both ends, so it covers nothing around it.
    func testTheThumbStaysInsideTheTrack() {
        for track in tracks {
            for value in [Float(-3), -2, 0, 2, 3] {
                let y = track.position(of: value)
                XCTAssertGreaterThanOrEqual(y - track.thumb / 2, 0, "\(value) EV")
                XCTAssertLessThanOrEqual(y + track.thumb / 2, track.height, "\(value) EV")
            }
            XCTAssertEqual(track.position(of: 2), 11, accuracy: 1e-6)
            XCTAssertEqual(track.position(of: 0), track.height / 2, accuracy: 1e-6)
        }
    }

    /// The thumb goes where it's dragged, and past the ends it stops there.
    func testTheThumbFollowsThePointer() {
        for track in tracks {
            for y in stride(from: 11.0, through: track.height - 11, by: 7) {
                XCTAssertEqual(track.position(of: track.value(at: y)), y, accuracy: 1e-3)
            }
            XCTAssertEqual(track.value(at: -40), 2)
            XCTAssertEqual(track.value(at: track.height + 40), -2)
        }
    }

    // MARK: Dragging with the mouse

    /// Wherever on the track it's pressed, a fader keeps its value, also when the hand
    /// shakes a little.
    func testAPressMovesNothing() {
        for track in tracks {
            var drag = FaderDrag(track: track, start: 0.63)
            for distance in [0.0, 1, -2, 2.9, 0] { XCTAssertNil(drag.value(draggedBy: distance)) }
        }
    }

    /// The thumb moves as far as the pointer, from where the thumb was.
    func testADragIsRelative() throws {
        for track in tracks {
            var drag = FaderDrag(track: track, start: 0.5)
            let up = try XCTUnwrap(drag.value(draggedBy: -20))
            XCTAssertEqual(track.position(of: up), track.position(of: 0.5) - 20, accuracy: 1)
            let down = try XCTUnwrap(drag.value(draggedBy: 20))
            XCTAssertEqual(track.position(of: down), track.position(of: 0.5) + 20, accuracy: 1)
            XCTAssertEqual(drag.value(draggedBy: 1000), -2)
            XCTAssertEqual(drag.value(draggedBy: -1000), 2)
            // Once it's a drag it stays one, so the fader can be put back.
            XCTAssertEqual(try XCTUnwrap(drag.value(draggedBy: 0)), 0.5, accuracy: 1e-6)
        }
    }

    func testFineAndCoarseDrags() throws {
        let track = FaderTrack(height: 122, thumb: 22, range: -2...2)   // 100 points for 4 EV
        var drag = FaderDrag(track: track, start: 0)
        XCTAssertEqual(try XCTUnwrap(drag.value(draggedBy: -10)), 0.4, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(drag.value(draggedBy: -10, gain: 0.1)), 0.04, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(drag.value(draggedBy: -10, gain: 4)), 1.6, accuracy: 1e-6)
    }
}
