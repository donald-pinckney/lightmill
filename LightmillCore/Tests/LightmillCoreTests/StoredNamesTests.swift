@testable import LightmillCore
import XCTest

/// Names that are stored in libraries, sidecars and synced rows. Changing one orphans
/// existing data, so they're pinned here. They're deliberately not branded.
final class StoredNamesTests: XCTestCase {
    func testTheWarpChainOperationKeepsItsName() {
        XCTAssertEqual(WarpChain.operation, "warps")
    }

    func testCloudOriginalsKeepTheirKindAndID() {
        let location = OriginalLocation.cloud(storageKey: "k")
        XCTAssertEqual(location.kind, "cloud")
        XCTAssertEqual(location.locationID, "cloud:k")
    }
}
