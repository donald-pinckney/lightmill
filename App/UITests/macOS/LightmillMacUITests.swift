import XCTest

/// Drives the Mac app through its main flows with the keyboard and menus, as a Mac user
/// would, with screenshots attached at each step.
///
/// Run these from Xcode (⌘U on the LightmillMac scheme) while logged in: they need the GUI
/// session (started from a background shell the app gets no window and the runner can't
/// send keys) and they take over the mouse and keyboard while they run. The app runs with `-LightmillUITest` (its
/// own empty library, no sync; see LocalData) and generates its own test photos, since a
/// sandboxed build can't read a folder it wasn't given.
final class LightmillMacUITests: XCTestCase {
    var app: XCUIApplication!
    let photoCount = 6

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        // Saved window state from an earlier run can restore "no windows".
        app.launchArguments = ["-LightmillUITest", "-LightmillUITestPhotos", "generate", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        app.activate()
    }

    override func tearDown() {
        app.terminate()
    }

    func shot(_ name: String) {
        let a = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    var cells: XCUIElementQuery { app.descendants(matching: .any).matching(identifier: "photoCell") }

    func cell(named filename: String) -> XCUIElement {
        cells.matching(NSPredicate(format: "label BEGINSWITH %@", filename)).firstMatch
    }

    func waitForLibrary() {
        let all = expectation(for: NSPredicate(format: "count == %d", photoCount), evaluatedWith: cells)
        wait(for: [all], timeout: 60)
        sleep(5)   // thumbnails
    }

    func testLibraryShowsImportedPhotos() {
        waitForLibrary()
        shot("01 Mac library")
    }

    func testCullingWithTheKeyboard() {
        waitForLibrary()
        app.typeKey("c", modifierFlags: [.command, .shift])
        let status = app.staticTexts["cullStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        XCTAssertTrue(waitForText(status, "1 of \(photoCount) · 0 kept · 0 rejected"), text(status))
        sleep(2)
        shot("02 Mac cull")
        let filename = app.staticTexts["cullFilename"]
        let first = text(filename)
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitForText(status, "2 of \(photoCount) · 1 kept · 0 rejected"), text(status))
        let second = text(filename)
        app.typeKey(.leftArrow, modifierFlags: [])
        XCTAssertTrue(waitForText(status, "3 of \(photoCount) · 1 kept · 1 rejected"), text(status))
        // Undo is the Edit menu's, as in any Mac app.
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(waitForText(status, "2 of \(photoCount) · 1 kept · 0 rejected"), text(status))
        app.typeKey("3", modifierFlags: [])
        XCTAssertTrue(waitForText(status, "3 of \(photoCount) · 2 kept · 0 rejected"), text(status))
        shot("03 Mac cull after decisions")
        app.buttons["Done Culling"].firstMatch.click()
        XCTAssertTrue(cell(named: first).waitForExistence(timeout: 10))
        XCTAssertTrue(waitForLabel(cell(named: first), containing: "1 star"), cell(named: first).label)
        XCTAssertTrue(waitForLabel(cell(named: second), containing: "3 stars"), cell(named: second).label)
        shot("04 Mac library after culling")
    }

    /// One click selects at once (no waiting to see if it's a double click); a double
    /// click opens Develop with that photo selected; back in the library the arrow keys
    /// still move the selection; ⌘A selects every photo and ⌥⌘A none.
    func testSelectingWithMouseAndKeyboard() {
        waitForLibrary()
        let a = cells.element(boundBy: 0), b = cells.element(boundBy: 1)
        b.click()
        XCTAssertTrue(waitForSelected(b, timeout: 0.4), "selected within 0.4 s")
        a.doubleClick()
        let exposure = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Exposure'")).firstMatch
        XCTAssertTrue(exposure.waitForExistence(timeout: 20))
        app.typeKey("g", modifierFlags: [])
        XCTAssertTrue(waitForSelected(a), "the photo developed is selected")
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(waitForSelected(b), "arrows work after Develop")
        app.typeKey("a", modifierFlags: .command)
        XCTAssertTrue(waitForSelected(cells.element(boundBy: photoCount - 1)), "⌘A")
        app.typeKey("a", modifierFlags: [.command, .option])
        XCTAssertTrue(waitForSelected(b, false), "⌥⌘A")
    }

    func testDevelopOpensAndEdits() {
        waitForLibrary()
        cells.element(boundBy: 0).doubleClick()
        let exposure = slider("Exposure")
        XCTAssertTrue(exposure.waitForExistence(timeout: 20), "the develop view's Exposure slider")
        sleep(3)
        shot("05 Mac develop")
        let before = exposure.value as? String
        // A vertical scroll scrolls the inspector and leaves sliders alone (they took it
        // before, which made the column hard to scroll); a sideways one adjusts.
        exposure.scroll(byDeltaX: 0, deltaY: 30)
        XCTAssertEqual(before, exposure.value as? String, "vertical scroll doesn't adjust")
        exposure.scroll(byDeltaX: -30, deltaY: 0)
        XCTAssertNotEqual(before, exposure.value as? String, "sideways scroll adjusts")
        sleep(2)
        shot("06 Mac develop, exposure raised")
    }

    /// The palette and the active control, without the mouse.
    func testDevelopFromTheKeyboard() {
        waitForLibrary()
        cells.element(boundBy: 0).doubleClick()
        let exposure = slider("Exposure")
        XCTAssertTrue(exposure.waitForExistence(timeout: 20))
        let start = exposure.value as? String
        app.typeKey("k", modifierFlags: .command)
        let palette = app.textFields.matching(NSPredicate(format: "placeholderValue == 'Find a tool'")).firstMatch
        XCTAssertTrue(palette.waitForExistence(timeout: 5), "⌘K opens the search in the panel")
        palette.typeText("exp")
        sleep(1)
        shot("07 Mac palette")
        // Return goes to Exposure: it becomes the active control, and → nudges it.
        palette.typeText("\r")
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertNotEqual(exposure.value as? String, start, "→ nudged it")
        shot("08 Mac active control")
        app.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(waitForValue(exposure, start ?? ""), "⌫ resets it to the photo's start")
        app.typeKey(.escape, modifierFlags: [])

        // Edited lists what changed; ⌘3 shows the Color tools.
        app.typeKey("0", modifierFlags: .command)
        sleep(1)
        shot("09 Mac edited view")
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(slider("Light temperature").waitForExistence(timeout: 5))
        shot("10 Mac color tools")

        // / opens the same search, and its results are the tools' own sliders.
        app.typeKey("/", modifierFlags: [])
        XCTAssertTrue(palette.waitForExistence(timeout: 5), "/ opens the search")
        palette.typeText("vib")
        let vibrance = slider("Vibrance")
        XCTAssertTrue(vibrance.waitForExistence(timeout: 5))
        let unchanged = vibrance.value as? String
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertNotEqual(vibrance.value as? String, unchanged, "→ adjusts the chosen result")
        shot("11 Mac find")
    }

    /// ⌘K in the library finds actions and places: rate the selection, then go to a view.
    func testLibraryPalette() {
        waitForLibrary()
        let first = cells.element(boundBy: 0)
        first.click()
        app.typeKey("k", modifierFlags: .command)
        let palette = app.textFields.matching(NSPredicate(format: "placeholderValue == 'Find an action, album, shoot or keyword'")).firstMatch
        XCTAssertTrue(palette.waitForExistence(timeout: 5), "⌘K opens the library's palette")
        palette.typeText("3 stars")
        sleep(1)
        shot("12 Mac library palette")
        palette.typeText("\r")
        XCTAssertTrue(waitForLabel(first, containing: "3 stars"), first.label)
        app.typeKey("k", modifierFlags: .command)
        palette.typeText("to cull\r")
        XCTAssertFalse(first.waitForExistence(timeout: 3) && first.label.contains("3 stars"), "To Cull leaves out the rated photo")
    }

    func slider(_ title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
    }

    func waitForValue(_ e: XCUIElement, _ v: String, timeout: TimeInterval = 5) -> Bool {
        XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "value == %@", v), evaluatedWith: e)], timeout: timeout) == .completed
    }

    func text(_ e: XCUIElement) -> String { (e.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? e.label }

    func waitForText(_ e: XCUIElement, _ s: String, timeout: TimeInterval = 10) -> Bool {
        let p = NSPredicate(format: "value == %@ OR label == %@", s, s)
        return XCTWaiter().wait(for: [expectation(for: p, evaluatedWith: e)], timeout: timeout) == .completed
    }

    func waitForSelected(_ e: XCUIElement, _ selected: Bool = true, timeout: TimeInterval = 10) -> Bool {
        XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "selected == %@", NSNumber(value: selected)), evaluatedWith: e)],
                         timeout: timeout) == .completed
    }

    func waitForLabel(_ e: XCUIElement, containing s: String, timeout: TimeInterval = 10) -> Bool {
        XCTWaiter().wait(for: [expectation(for: NSPredicate(format: "label CONTAINS %@", s), evaluatedWith: e)],
                         timeout: timeout) == .completed
    }
}
