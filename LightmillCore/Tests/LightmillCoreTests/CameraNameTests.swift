import XCTest
@testable import LightmillCore

final class CameraNameTests: XCTestCase {
    func testTheMakeIsShownOnce() {
        XCTAssertEqual(PhotoInfo.camera(maker: "Canon", model: "Canon EOS R100"), "Canon EOS R100")
        XCTAssertEqual(PhotoInfo.camera(maker: "NIKON CORPORATION", model: "NIKON Z fc"), "NIKON Z fc")
        XCTAssertEqual(PhotoInfo.camera(maker: "OM Digital Solutions", model: "OM-1"), "OM-1")
        XCTAssertEqual(PhotoInfo.camera(maker: "Fujifilm", model: "X-T5"), "Fujifilm X-T5")
        XCTAssertEqual(PhotoInfo.camera(maker: "SONY", model: "ILCE-7M3"), "SONY ILCE-7M3")
    }

    func testMissingParts() {
        XCTAssertEqual(PhotoInfo.camera(maker: "Canon", model: nil), "Canon")
        XCTAssertEqual(PhotoInfo.camera(maker: nil, model: "X100VI"), "X100VI")
        XCTAssertEqual(PhotoInfo.camera(maker: " ", model: ""), nil)
        XCTAssertNil(PhotoInfo.camera(maker: nil, model: nil))
    }

    func testThePhotosOwnFields() {
        let info = PhotoInfo(key: PhotoKey(contentHash: "0000000000000001"), filename: "IMG_1.CR3",
                             maker: "Canon", model: "Canon EOS R100")
        XCTAssertEqual(info.camera, "Canon EOS R100")
    }
}
