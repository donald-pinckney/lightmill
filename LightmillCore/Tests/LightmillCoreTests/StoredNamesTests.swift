@testable import LightmillCore
import XCTest

/// Names that are stored in libraries, sidecars and synced rows. Changing one orphans
/// existing data, so they're pinned here. They're deliberately not branded.
final class StoredNamesTests: XCTestCase {
    func testTheWarpChainOperationKeepsItsName() {
        XCTAssertEqual(WarpChain.operation, "warps")
    }

    func testToolsKeepTheirNames() {
        XCTAssertEqual(ModuleRegistry.tools.map { $0.tool.rawValue }.sorted(), [
            "color_calibration", "color_grading", "color_mixer", "crop", "denoise", "exposure", "highlights_shadows", "lens_correction",
            "linear_gradient", "local_contrast", "mix", "orientation", "radial_gradient", "rotate_perspective", "sharpening", "tone_equalizer", "tone_mapping",
        ])
    }

    func testCloudOriginalsKeepTheirKindAndID() {
        let location = OriginalLocation.cloud(storageKey: "k")
        XCTAssertEqual(location.kind, "cloud")
        XCTAssertEqual(location.locationID, "cloud:k")
    }
}
