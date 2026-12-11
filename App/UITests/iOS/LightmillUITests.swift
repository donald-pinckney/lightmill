import XCTest

/// Drives the iPhone/iPad app through its main flows, in the simulator, with screenshots
/// attached at each step (kept in the test results for a person to look through).
///
/// The app runs with `-LightmillUITest`: its own empty library, no sync, nothing of the
/// user's touched (see LocalData). Photos come from the folder in LIGHTMILL_UITEST_PHOTOS
/// (pass it to xcodebuild as TEST_RUNNER_LIGHTMILL_UITEST_PHOTOS=…), or else from a few
/// photos the test makes.
final class LightmillUITests: XCTestCase {
    var app: XCUIApplication!
    var photoCount = 0

    override func setUpWithError() throws {
        continueAfterFailure = false
        let folder = try Self.photosFolder()
        photoCount = try FileManager.default.contentsOfDirectory(atPath: folder).filter { !$0.hasPrefix(".") }.count
        app = XCUIApplication()
        app.launchArguments = ["-LightmillUITest", "-LightmillUITestPhotos", folder]
        app.launch()
    }

    static func photosFolder() throws -> String {
        if let folder = ProcessInfo.processInfo.environment["LIGHTMILL_UITEST_PHOTOS"], !folder.isEmpty { return folder }
        return try TestPhotos.makeFolder()
    }

    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Waits for the grid to show photos (only those on screen have cells), then a little
    /// for thumbnails, whose proxies render in the background.
    func waitForLibrary(thumbnailSeconds: TimeInterval = 20) {
        let cells = grid.cells
        let some = expectation(for: NSPredicate(format: "count >= %d", min(photoCount, 3)), evaluatedWith: cells)
        wait(for: [some], timeout: 60)
        sleep(UInt32(thumbnailSeconds))
    }

    /// Every photo's name in the grid, scrolling through it.
    func allPhotoNames() -> Set<String> {
        var names = Set<String>()
        for _ in 0..<20 {
            let before = names.count
            for cell in grid.cells.allElementsBoundByIndex where cell.exists {
                if let name = cell.label.split(separator: ",").first { names.insert(String(name)) }
            }
            if names.count == before && before > 0 { break }
            grid.swipeUp()
        }
        return names
    }

    /// The photo grid (on iPad the sidebar is a collection view too).
    var grid: XCUIElement { app.collectionViews["photoGrid"] }

    func cell(named filename: String) -> XCUIElement {
        grid.cells.matching(NSPredicate(format: "label BEGINSWITH %@", filename)).firstMatch
    }

    func testLibraryShowsImportedPhotos() {
        waitForLibrary()
        shot("01 library")
        XCTAssertEqual(allPhotoNames().count, photoCount, "every imported photo is in the grid")
    }

    func testCullingKeepsRejectsAndUndoes() {
        waitForLibrary(thumbnailSeconds: 15)
        app.buttons["More"].tap()
        let cull = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Cull'")).firstMatch
        XCTAssertTrue(cull.waitForExistence(timeout: 5))
        cull.tap()

        let status = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' left · '")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertEqual(status.label, "\(photoCount) left · 0 kept · 0 rejected")
        sleep(3)
        shot("02 cull: first card")

        let card = app.otherElements["cullCard"]
        XCTAssertTrue(card.exists)
        let first = card.label
        card.swipeRight()
        XCTAssertTrue(waitFor(status, label: "\(photoCount - 1) left · 1 kept · 0 rejected"), status.label)
        sleep(2)
        shot("03 cull: after keeping one")

        let second = card.label
        card.swipeLeft()
        XCTAssertTrue(waitFor(status, label: "\(photoCount - 2) left · 1 kept · 1 rejected"), status.label)

        app.buttons["Undo"].tap()
        XCTAssertTrue(waitFor(status, label: "\(photoCount - 1) left · 1 kept · 0 rejected"), status.label)
        XCTAssertEqual(card.label, second, "undo brings the rejected photo back")

        app.buttons["Keep with 3 stars"].tap()
        XCTAssertTrue(waitFor(status, label: "\(photoCount - 2) left · 2 kept · 0 rejected"), status.label)
        shot("04 cull: after 3 stars")

        app.buttons["Done"].firstMatch.tap()
        // The marks are in the library: one star (keeping a photo with none) and three.
        XCTAssertTrue(cell(named: first).waitForExistence(timeout: 10))
        XCTAssertTrue(waitFor(cell(named: first), label: "\(first), 1 stars"), "kept: \(cell(named: first).label)")
        XCTAssertTrue(waitFor(cell(named: second), label: "\(second), 3 stars"), "3 stars: \(cell(named: second).label)")
        shot("05 library after culling")
    }

    func testEditorOpensEveryToolAndEdits() {
        waitForLibrary(thumbnailSeconds: 10)
        grid.cells.element(boundBy: 0).tap()
        let tools = app.segmentedControls.firstMatch
        XCTAssertTrue(tools.waitForExistence(timeout: 20))
        sleep(4)
        shot("06 editor")
        for tool in ["Light", "Tone", "Color", "Grade", "Crop"] {
            let button = tools.buttons[tool]
            guard button.exists else { XCTFail("no \(tool) tab"); continue }
            button.tap()
            sleep(1)
            shot("07 editor: \(tool)")
        }
        tools.buttons["Light"].tap()
        let exposure = app.otherElements["Exposure"].exists ? app.otherElements["Exposure"] : app.otherElements.matching(NSPredicate(format: "label == 'Exposure'")).firstMatch
        XCTAssertTrue(exposure.waitForExistence(timeout: 5), "an Exposure slider on the Light tab")
        let before = exposure.value as? String
        // Sliders move relative to where the finger lands: press in the middle, drag right.
        let start = exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.2, thenDragTo: exposure.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        let after = exposure.value as? String
        XCTAssertNotEqual(before, after, "the slider moved")
        sleep(2)
        shot("08 editor: exposure raised (\(after ?? "?"))")
    }
}

/// Photos for the tests when no folder is given: flat colour fields at different
/// brightnesses, written as JPEG.
enum TestPhotos {
    static func makeFolder() throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightmillUITestPhotos", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let colours: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.3, 0.2), (0.2, 0.6, 0.3), (0.2, 0.3, 0.8), (0.7, 0.7, 0.65), (0.9, 0.8, 0.2), (0.4, 0.2, 0.5)]
        for (i, c) in colours.enumerated() {
            let size = CGSize(width: 600, height: 400)
            let renderer = UIGraphicsImageRenderer(size: size)
            let data = renderer.jpegData(withCompressionQuality: 0.9) { ctx in
                UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                UIColor.white.setFill()
                ctx.fill(CGRect(x: 40 + i * 60, y: 150, width: 100, height: 100))
            }
            try data.write(to: folder.appendingPathComponent(String(format: "TEST_%02d.jpg", i)))
        }
        return folder.path
    }
}

extension XCTestCase {
    /// Waits until `element`'s label equals `label`.
    func waitFor(_ element: XCUIElement, label: String, timeout: TimeInterval = 10) -> Bool {
        let e = expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        return XCTWaiter().wait(for: [e], timeout: timeout) == .completed
    }
}
