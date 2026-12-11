@testable import LightmillCore
import XCTest

/// Names that are stored in libraries, sidecars and synced rows, from before the app was
/// renamed Lightmill. Changing them would orphan existing data, so they're pinned here.
final class StoredNamesTests: XCTestCase {
    func testTheWarpChainOperationKeepsItsName() {
        XCTAssertEqual(WarpChain.operation, "scenic.warps")
    }

    func testCloudOriginalsKeepTheirKindAndID() {
        let location = OriginalLocation.lightmillCloud(storageKey: "k")
        XCTAssertEqual(location.kind, "scenic")
        XCTAssertEqual(location.locationID, "scenic:k")
    }
}
