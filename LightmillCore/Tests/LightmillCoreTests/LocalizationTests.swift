import XCTest
@testable import LightmillCore

/// The engine's text comes from its string catalog (Resources/Localizable.xcstrings), with
/// English plurals. On Linux, which has only the command-line tool, it's the source text.
final class LocalizationTests: XCTestCase {
    func store() throws -> LightmillStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-l10n-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return try LightmillStore(path: dir.appendingPathComponent("lightmill.db").path, device: "test")
    }

    func testNamesReadAsTheyShould() {
        XCTAssertEqual(ExposureModule.displayName, "Exposure")
        XCTAssertEqual(ColorEqualizerModule.displayName, "Color Mixer")
        XCTAssertEqual(ToolGroup.geometry.title, "Geometry")
        XCTAssertEqual(EditControls.exposure.title, "Exposure")
    }

    /// The catalog is bundled and its plural forms are used: "1 day", not "1 days".
    func testPluralsComeFromTheCatalog() throws {
        try requireCompiledCatalog()
        let s = try store()
        XCTAssertEqual(s.describe(.capturedInLast(days: 1)).title, "Taken in the last 1 day")
        XCTAssertEqual(s.describe(.capturedInLast(days: 7)).title, "Taken in the last 7 days")
    }

    /// Numbers read in the person's format, and a value that rounds to zero reads ±0.
    func testValuesFollowTheLocale() {
        XCTAssertEqual(ValueDisplay.ev.format(0.5), "+0.50 EV")
        XCTAssertEqual(ValueDisplay.ev.format(-0.001), "±0.00 EV")
        XCTAssertEqual(ValueDisplay.percent.format(-0.25), "−25%")
    }
}

/// Skips a test of plural forms where the string catalog isn't compiled: on Linux, which has
/// only the source text, and where SwiftPM's command line doesn't compile catalogs (the
/// Swift 6.1 of CI's Mac; Xcode, which builds the apps, does).
func requireCompiledCatalog() throws {
    #if canImport(Darwin)
    if localized("Taken in the last \(1) days") != "Taken in the last 1 days" { return }
    throw XCTSkip("this toolchain's SwiftPM doesn't compile string catalogs")
    #else
    throw XCTSkip("no string catalogs on Linux")
    #endif
}
