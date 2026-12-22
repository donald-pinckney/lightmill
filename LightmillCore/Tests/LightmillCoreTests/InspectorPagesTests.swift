import XCTest
@testable import LightmillCore

/// Which inspector page means cropping, and where the Crop key goes.
final class InspectorPagesTests: XCTestCase {
    func testOnlyGeometryCrops() {
        for page in InspectorPages.Page.all {
            var pages = InspectorPages(page: .group(.tone))
            pages.show(page)
            XCTAssertEqual(pages.isCropping, page == .group(.geometry), "\(page)")
        }
    }

    func testCropKeyGoesToGeometryAndBack() {
        for page in InspectorPages.Page.all where page != .geometry {
            var pages = InspectorPages(page: page)
            pages.toggleCropping()
            XCTAssertEqual(pages.page, .geometry)
            XCTAssertTrue(pages.isCropping)
            pages.toggleCropping()
            XCTAssertEqual(pages.page, page)
            XCTAssertFalse(pages.isCropping)
        }
    }

    func testGoesBackToTheLastPageHoweverGeometryWasOpened() {
        var pages = InspectorPages(page: .group(.light))
        pages.show(.group(.color))
        pages.show(.geometry)
        pages.show(.geometry)
        pages.toggleCropping()
        XCTAssertEqual(pages.page, .group(.color))
    }

    /// The page is remembered between launches, the one before it isn't.
    func testOpenedOnGeometry() {
        var pages = InspectorPages(page: .geometry)
        XCTAssertTrue(pages.isCropping)
        pages.toggleCropping()
        XCTAssertEqual(pages.page, .group(.light))
    }

    /// Find's results take the page's place, so the frame goes while they show.
    func testFindStopsCropping() {
        var pages = InspectorPages(page: .group(.detail))
        pages.show(.geometry)
        pages.find = "expo"
        XCTAssertFalse(pages.isCropping)
        pages.find = ""
        XCTAssertTrue(pages.isCropping)

        // From the results, the Crop key shows Geometry rather than leaving it.
        pages.find = "expo"
        pages.toggleCropping()
        XCTAssertTrue(pages.isCropping)
        XCTAssertEqual(pages.find, "")
        pages.toggleCropping()
        XCTAssertEqual(pages.page, .group(.detail))
    }
}
