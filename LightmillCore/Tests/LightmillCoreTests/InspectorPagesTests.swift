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

    // MARK: The controls showing

    let all = EditControls.all

    func showing(_ pages: InspectorPages, sceneReferred: Bool = true) -> [String] {
        pages.controls(changed: [], sceneReferred: sceneReferred).map(\.id)
    }

    /// Whatever page is open, choosing a control in the search goes to where it can be
    /// seen: every zone and wheel, a closed Mask group's, and each color's in the mixer.
    func testEveryControlCanBeReached() {
        for page in InspectorPages.Page.all {
            for control in all {
                var pages = InspectorPages(page: page)
                pages.reveal(control, changed: [], sceneReferred: true)
                XCTAssertEqual(pages.page, .group(control.group), control.id)
                XCTAssertTrue(showing(pages).contains(control.id), "\(control.id) from \(page)")
            }
        }
    }

    func testStaysOnEditedForAControlThatIsThere() {
        var pages = InspectorPages(page: .edited)
        pages.reveal(EditControls.zones[2], changed: [EditControls.exposure, EditControls.zones[2]], sceneReferred: true)
        XCTAssertEqual(pages.page, .edited)
        pages.reveal(EditControls.zones[3], changed: [EditControls.exposure, EditControls.zones[2]], sceneReferred: true)
        XCTAssertEqual(pages.page, .group(.tone))
    }

    /// ↓ on Tone goes through the faders, left to right, then what's under them; the Mask
    /// group's sliders only while it's open.
    func testToneReadsFadersFirst() {
        var pages = InspectorPages(page: .group(.tone))
        let zones = (0..<9).map { "toneequal.zone\($0)" }
        XCTAssertEqual(showing(pages), zones + ["bilat.detail"])
        pages.maskOpen = true
        XCTAssertEqual(showing(pages), zones + ["toneequal.blending", "toneequal.feathering", "toneequal.exposureBoost",
                                                "toneequal.contrastBoost", "bilat.detail"])
    }

    /// On Grade: each wheel's hue and strength, left to right, then the sliders.
    func testGradeReadsWheelsFirst() {
        let ids = showing(InspectorPages(page: .group(.grade)))
        XCTAssertEqual(Array(ids.prefix(7)), ["shadowsHue", "shadowsChroma", "midtonesHue", "midtonesChroma", "highlightsHue",
                                              "highlightsChroma", "vibrance"].map { "colorbalancergb." + $0 })
        XCTAssertEqual(ids.count, EditControls.controls(in: .grade).count)
    }

    func testColorShowsOneMixerColor() {
        var pages = InspectorPages(page: .group(.color))
        pages.mixerColor = 5
        XCTAssertEqual(showing(pages), [EditControls.temperature.id, EditControls.tint.id,
                                        "colorequal.hue5", "colorequal.saturation5", "colorequal.brightness5"])
    }

    func testDenoiseIsOnlyForRaws() {
        let pages = InspectorPages(page: .group(.detail))
        XCTAssertTrue(showing(pages).contains("denoiseprofile.luminance") || showing(pages).contains { $0.hasSuffix(".luminance") })
        XCTAssertFalse(showing(pages, sceneReferred: false).contains { $0.hasSuffix(".luminance") })
        XCTAssertEqual(showing(InspectorPages(page: .geometry)), [])
    }
}
