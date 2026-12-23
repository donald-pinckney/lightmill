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
        pages.tools.show(.toneEqualizer)
        return pages.controls(changed: []).map(\.id)
    }

    /// Whatever page is open, choosing a control in the search goes to where it can be
    /// seen: every zone and wheel, a closed Mask group's, and each color's in the mixer.
    func testEveryControlCanBeReached() {
        for page in InspectorPages.Page.all {
            for control in all {
                var pages = InspectorPages(page: page)
                pages.tools.show(control.tool)
                pages.reveal(control, changed: [])
                XCTAssertTrue(pages.controls(changed: []).contains { $0.id == control.id }, control.id)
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

    // MARK: The Tone Equalizer, there on request

    /// Develop shows it for an edit that uses it, on or off, and not for another. Highlights,
    /// Shadows, Whites and Blacks are always there.
    func testTheToneEqualizerIsForEditsThatUseIt() {
        let photo = RenderContext(), start = EditGraph.defaults(isRaw: true)
        func shows(_ edit: EditGraph) -> Bool {
            let tools = UsableTools(edit, photo: photo)
            XCTAssertEqual(ToolGroup.allCases.filter(tools.shows), ToolGroup.allCases)
            XCTAssertTrue(EditControls.controls(of: .highlightsShadows).allSatisfy(tools.shows))
            let controls = EditControls.controls(of: .toneEqualizer).filter(tools.shows).count
            XCTAssertEqual(controls, tools.shows(.toneEqualizer) ? 13 : 0)
            // The search has it either way.
            XCTAssertTrue(EditControls.controls(of: .toneEqualizer).allSatisfy(tools.finds))
            return tools.shows(.toneEqualizer)
        }
        var zones = ToneEqualizerModule()
        zones.gains[3] = 0.5
        XCTAssertFalse(shows(start))
        var edit = start
        edit.setEnabled(true, "tone_equalizer")
        XCTAssertTrue(shows(edit), "on, with nothing set")
        edit.setEnabled(false, "tone_equalizer")
        XCTAssertFalse(shows(edit), "off, with nothing set")
        edit.update(zones)
        XCTAssertTrue(shows(edit))
        edit.setEnabled(false, "tone_equalizer")
        XCTAssertTrue(shows(edit), "off, with settings of its own")
        var pasted = start
        pasted.paste(edit)
        XCTAssertTrue(shows(pasted))
        edit.reset("tone_equalizer", to: start)
        XCTAssertFalse(shows(edit))
        XCTAssertTrue(shows(EditGraph(darktable: EditHistory(items: [zones.historyItem()]), isRaw: true)))
        XCTAssertTrue(shows(EditGraph(darktable: EditHistory(items: [zones.historyItem(enabled: false)]), isRaw: true)))
    }

    /// Reset, switched off, undone or pasted over, it stays on its page until the photo is
    /// opened again.
    func testTheToneEqualizerStaysWhileThePhotoIsOpen() {
        let photo = RenderContext(), start = EditGraph.defaults(isRaw: true), zone = EditControls.zones[3]
        var edit = start
        zone.set(0.5, in: &edit, context: photo)
        var tools = UsableTools(edit, photo: photo, before: UsableTools(start, photo: photo))
        edit.reset("tone_equalizer", to: start)
        tools = UsableTools(edit, photo: photo, before: tools)
        XCTAssertTrue(tools.shows(zone))
        XCTAssertTrue(tools.canAdjust(zone))
        tools = UsableTools(start, photo: photo, before: tools)
        XCTAssertTrue(tools.shows(zone))
        XCTAssertFalse(UsableTools(edit, photo: photo).shows(zone))
        XCTAssertFalse(UsableTools(edit, photo: photo).canAdjust(zone), "a fader that was active in the photo before")
    }

    /// Chosen in the search, it's on its page before anything is changed.
    func testTheSearchShowsTheToneEqualizer() {
        let photo = RenderContext(), start = EditGraph.defaults(isRaw: true)
        var tools = UsableTools(start, photo: photo), pages = InspectorPages(page: .group(.light))
        let palette = CommandPalette(controls: EditControls.all.filter(tools.finds))
        guard case .focus(let id)? = palette.suggestions(for: "zone", edit: (start, photo)).first?.command,
              let zone = EditControls.control(id) else { return XCTFail("no zone found") }
        XCTAssertEqual(zone.tool, .toneEqualizer)
        tools.show(zone.tool)
        pages.tools = tools
        pages.reveal(zone, changed: [])
        XCTAssertEqual(pages.page, .group(.tone))
        XCTAssertTrue(pages.controls(changed: []).contains { $0.id == id })
        XCTAssertTrue(UsableTools(start, photo: photo, before: tools).shows(zone))
        XCTAssertEqual(palette.suggestions(for: "tone equalizer", edit: (start, photo)).first?.command, .switchModule(tool: .toneEqualizer, on: true))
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

    // MARK: A mask's pages

    static let sky = MaskAdjustmentTests.sky, face = MaskAdjustmentTests.face

    /// Pages turned to a mask of a photo.
    func masked(_ page: InspectorPages.Page = .group(.light), gray: Bool = false) -> InspectorPages {
        var pages = InspectorPages(page: page)
        pages.tools = UsableTools(MaskAdjustmentTests.masked().graph, photo: RenderContext().with { ($0.sceneReferred, $0.isGray) = (true, gray) })
        pages.choose(Self.sky)
        return pages
    }

    /// The same pages, with the mask's sliders and without the tools it can't have.
    func testAMasksPages() {
        let controls: [(InspectorPages.Page, [String])] = [
            (.edited, []), (.masks, []), (.geometry, []),
            (.group(.light), ["exposure.exposure", "exposure.black_level", "highlights_shadows.highlights", "highlights_shadows.shadows", "highlights_shadows.whites", "highlights_shadows.blacks"]),
            (.group(.tone), ["local_contrast.detail"]),
            (.group(.color), ["color_calibration.temperature", "color_calibration.tint", "color_mixer.red.hue", "color_mixer.red.saturation", "color_mixer.red.brightness"]),
            (.group(.grade), EditControls.controls(in: .grade).map(\.id)),
            (.group(.detail), ["sharpening.amount", "sharpening.radius", "sharpening.threshold"]),
        ]
        XCTAssertEqual(Set(controls.map(\.0)), Set(InspectorPages.Page.all))
        for (page, ids) in controls {
            var pages = masked()
            pages.show(page)
            XCTAssertEqual(pages.page, page)
            let showing = pages.controls(changed: [])
            XCTAssertEqual(showing.map(\.id), ids, "\(page)")
            for control in showing {
                XCTAssertEqual(control.node, NodeID(control.tool, in: Self.sky))
                XCTAssertEqual(pages.control(control.id)?.node, control.node)
                XCTAssertEqual(pages.node(control.tool), control.node)
            }
        }
        for tool in Set(EditControls.all.map(\.tool)) { XCTAssertEqual(masked().shows(tool), EditControls.maskTools.contains(tool), "\(tool)") }
        XCTAssertNil(masked().control("tone_mapping.contrast"))
        // A gray photo has no color to change in a mask either, but Color Grading can tint it.
        let gray = masked(gray: true)
        XCTAssertFalse(gray.has(.group(.color)))
        XCTAssertFalse(gray.shows(.colorMixer))
        XCTAssertTrue(gray.has(.group(.grade)))
    }

    /// Cropping is of the whole photo, and the mask is back after it.
    func testCroppingWithAMask() {
        var pages = masked(.group(.tone))
        pages.toggleOverlay()
        pages.toggleCropping()
        XCTAssertNil(pages.mask)
        XCTAssertEqual(pages.node(.exposure), "exposure")
        XCTAssertEqual(pages.control("exposure.exposure")?.node, "exposure")
        XCTAssertNil(pages.escape(isDragging: false, hasActiveControl: false), "Escape has nothing to do with a mask that isn't showing")
        pages.toggleOverlay()
        pages.toggleCropping()
        XCTAssertEqual(pages.mask, Self.sky)
        XCTAssertEqual(pages.page, .group(.tone))
        // Choosing one in the search goes to it.
        pages.show(.geometry)
        pages.choose(Self.face)
        XCTAssertEqual(pages.mask, Self.face)
        XCTAssertEqual(pages.page, .masks)
    }

    func testDrawing() {
        var pages = masked(.geometry)
        pages.choose(nil)
        pages.draw(.linearGradient)
        XCTAssertEqual(pages.page, .masks)
        XCTAssertEqual(pages.drawing, .linearGradient)
        pages.draw(.radialGradient)
        XCTAssertEqual(pages.drawing, .radialGradient)
        pages.draw(.radialGradient)
        XCTAssertNil(pages.drawing, "a second click puts it down")
        // So does going to another page.
        pages.draw(.radialGradient)
        pages.show(.group(.color))
        XCTAssertNil(pages.drawing)
        pages.draw(.radialGradient)
        pages.drew(Self.face)
        XCTAssertEqual(pages.mask, Self.face)
        XCTAssertNil(pages.drawing)
        XCTAssertEqual(pages.page, .group(.light))
    }

    /// Its drawing undone, or deleted here or on another device.
    func testTheChosenMaskIsGone() {
        var document = MaskAdjustmentTests.masked(), pages = masked()
        pages.use(document.graph.masks)
        XCTAssertEqual(pages.mask, Self.sky)
        XCTAssertEqual(pages.page, .group(.light))
        document.undo()
        pages.use(document.graph.masks)
        XCTAssertNil(pages.mask)
        XCTAssertEqual(pages.page, .masks, "not the whole photo's sliders in place of the mask's")
        // While cropping, it's where C goes back to.
        pages = masked()
        pages.toggleCropping()
        pages.use(document.graph.masks)
        XCTAssertTrue(pages.isCropping)
        pages.toggleCropping()
        XCTAssertNil(pages.mask)
        XCTAssertEqual(pages.page, .masks)
        // Without one chosen, nothing moves.
        pages = InspectorPages(page: .group(.tone))
        pages.use([])
        XCTAssertEqual(pages.page, .group(.tone))
    }

    /// One thing at a time, from the innermost: what's left is still there.
    func testEscape() {
        var pages = masked(.masks)
        pages.toggleOverlay()
        pages.draw(.radialGradient)
        var isDragging = true, isActive = true, released: [InspectorPages.Release] = []
        while let release = pages.escape(isDragging: isDragging, hasActiveControl: isActive) {
            released.append(release)
            if release == .drag { isDragging = false }
            if release == .control { isActive = false }
            XCTAssertEqual(pages.drawing == nil, released.contains(.drawing))
            XCTAssertEqual(pages.keepsOverlay, !released.contains(.overlay))
            XCTAssertEqual(pages.mask == nil, released.contains(.mask))
        }
        XCTAssertEqual(released, [.drag, .drawing, .overlay, .control, .mask])
        XCTAssertEqual(released, InspectorPages.Release.allCases)
        XCTAssertEqual(pages.page, .masks)
        // The overlay is a mask's: without one O does nothing, and the next mask starts without.
        pages.toggleOverlay()
        XCTAssertFalse(pages.keepsOverlay)
        // Without a mask it's what it was before there were any.
        XCTAssertEqual(pages.escape(isDragging: false, hasActiveControl: true), .control)
        XCTAssertNil(pages.escape(isDragging: false, hasActiveControl: false))
    }
}
