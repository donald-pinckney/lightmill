import XCTest

final class CompareScratchTests: XCTestCase {
    func shot(_ name: String) { let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a) }

    func testCompare() throws {
        let folder = ProcessInfo.processInfo.environment["LIGHTMILL_UITEST_PHOTOS"] ?? ""
        let app = XCUIApplication()
        app.launchArguments = ["-LightmillUITest", "-LightmillUITestPhotos", folder]
        app.launch()
        let cells = app.collectionViews.firstMatch.cells
        XCTAssertTrue(cells.element(boundBy: 5).waitForExistence(timeout: 60))
        sleep(25)
        app.buttons["Select"].tap()
        for i in [0, 1, 2] { cells.element(boundBy: i).tap() }
        app.buttons["Compare"].tap()
        sleep(6)
        shot("three")
        let panes = app.otherElements.matching(NSPredicate(format: "label ENDSWITH '.CR3'"))
        print("COMPARE panes", panes.count)
        panes.element(boundBy: 0).doubleTap()
        sleep(2)
        shot("zoomed")
        app.buttons["Reject"].firstMatch.tap()
        sleep(2)
        print("COMPARE panes after reject", app.otherElements.matching(NSPredicate(format: "label ENDSWITH '.CR3'")).count)
        shot("two")
    }
}
