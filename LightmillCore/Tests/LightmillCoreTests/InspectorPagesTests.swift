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
        var pages = pages
        pages.tools = UsableTools(EditGraph(), photo: RenderContext().with { $0.sceneReferred = sceneReferred })
        return pages.controls(changed: []).map(\.id)
    }

    /// Whatever page is open, choosing a control in the search goes to where it can be
    /// seen: every zone and wheel, a closed Mask group's, and each color's in the mixer.
    func testEveryControlCanBeReached() {
        for page in InspectorPages.Page.all {
            for control in all {
                var pages = InspectorPages(page: page)
                pages.reveal(control, changed: [])
                XCTAssertEqual(pages.page, .group(control.group), control.id)
                XCTAssertTrue(showing(pages).contains(control.id), "\(control.id) from \(page)")
            }
        }
    }

    /// The Mac's pages draw each tool's sliders, and these in their own way. Together that's
    /// every control, or the search would go to one that isn't there (#145).
    func testEveryControlIsDrawn() {
        let mixer = (0..<8).map(EditControls.mixer(color:))
        for (color, controls) in mixer.enumerated() {
            let name = ColorEqualizerModule.nodeKeys[color]
            XCTAssertEqual(controls.map(\.id), ["hue", "saturation", "brightness"].map { "color_mixer.\(name).\($0)" })
            var pages = InspectorPages(page: .group(.color))
            pages.mixerColor = color
            XCTAssertEqual(showing(pages), ["color_calibration.temperature", "color_calibration.tint"] + controls.map(\.id))
        }
        func of(_ tool: ToolID) -> [String] { EditControls.controls(of: tool).map(\.id).sorted() }
        XCTAssertEqual(of(.colorMixer), mixer.joined().map(\.id).sorted())
        XCTAssertEqual(of(.toneEqualizer), (EditControls.zones + EditControls.mask).map(\.id).sorted())
        let wheels = [EditControls.shadowsWheel, EditControls.midtonesWheel, EditControls.highlightsWheel].flatMap { [$0.hue, $0.strength] }
        XCTAssertEqual(of(.colorGrading), (EditControls.gradeSliders + wheels).map(\.id).sorted())
        // The other tools' are drawn by tool, on the page of their group.
        let pages: [ToolGroup: Set<ToolID>] = [.light: [.exposure, .highlightsShadows, .toneMapping], .tone: [.toneEqualizer, .localContrast], .color: [.colorCalibration, .colorMixer],
                                               .grade: [.colorGrading], .detail: [.denoise, .sharpening], .geometry: []]
        for group in ToolGroup.allCases { XCTAssertEqual(Set(EditControls.controls(in: group).map(\.tool)), pages[group], "\(group)") }
    }

    func testStaysOnEditedForAControlThatIsThere() {
        var pages = InspectorPages(page: .edited)
        pages.reveal(EditControls.zones[2], changed: [EditControls.exposure, EditControls.zones[2]])
        XCTAssertEqual(pages.page, .edited)
        pages.reveal(EditControls.zones[3], changed: [EditControls.exposure, EditControls.zones[2]])
        XCTAssertEqual(pages.page, .group(.tone))
    }

    /// ↓ on Tone goes through the faders, left to right, then what's under them; the Mask
    /// group's sliders only while it's open.
    func testToneReadsFadersFirst() {
        var pages = InspectorPages(page: .group(.tone))
        let zones = (0..<9).map { "tone_equalizer.zones.\($0 - 8)" }
        XCTAssertEqual(showing(pages), zones + ["local_contrast.detail"])
        pages.maskOpen = true
        XCTAssertEqual(showing(pages), zones + ["tone_equalizer.mask_smoothing", "tone_equalizer.edge_detection", "tone_equalizer.mask_exposure",
                                                "tone_equalizer.mask_contrast", "local_contrast.detail"])
    }

    /// On Light: Highlights, Shadows, Whites and Blacks come between Exposure and Tone Mapping.
    func testLightReadsInOrder() {
        XCTAssertEqual(showing(InspectorPages(page: .group(.light))), [
            "exposure.exposure", "exposure.black_level", "highlights_shadows.highlights", "highlights_shadows.shadows", "highlights_shadows.whites",
            "highlights_shadows.blacks", "tone_mapping.contrast", "tone_mapping.skew", "tone_mapping.hue_preservation",
        ])
    }

    /// On Grade: each wheel's hue and strength, left to right, then the sliders.
    func testGradeReadsWheelsFirst() {
        let ids = showing(InspectorPages(page: .group(.grade)))
        XCTAssertEqual(Array(ids.prefix(7)), ["shadows.hue", "shadows.strength", "midtones.hue", "midtones.strength", "highlights.hue",
                                              "highlights.strength", "vibrance"].map { "color_grading." + $0 })
        XCTAssertEqual(ids.count, EditControls.controls(in: .grade).count)
    }

    func testColorShowsOneMixerColor() {
        var pages = InspectorPages(page: .group(.color))
        pages.mixerColor = 5
        XCTAssertEqual(showing(pages), [EditControls.temperature.id, EditControls.tint.id,
                                        "color_mixer.blue.hue", "color_mixer.blue.saturation", "color_mixer.blue.brightness"])
    }

    func testDenoiseIsOnlyForRaws() {
        let pages = InspectorPages(page: .group(.detail))
        XCTAssertTrue(showing(pages).contains("denoise.luminance"))
        XCTAssertFalse(showing(pages, sceneReferred: false).contains { $0.hasSuffix(".luminance") })
        XCTAssertEqual(showing(InspectorPages(page: .geometry)), [])
    }
}
