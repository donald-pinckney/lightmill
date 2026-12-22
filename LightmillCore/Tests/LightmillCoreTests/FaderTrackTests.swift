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
}
