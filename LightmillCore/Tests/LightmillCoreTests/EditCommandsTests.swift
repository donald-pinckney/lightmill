import XCTest
@testable import LightmillCore

/// The control catalog and the command palette.
final class EditCommandsTests: XCTestCase {
    let start = EditGraph.defaults(isRaw: true)
    let context = RenderContext(asShotIlluminant: Chromaticity.daylight(kelvin: 5500))
    let actions = [
        CommandAction(id: "crop.4:5", title: "Crop 4:5", aliases: ["aspect 4:5"]),
        CommandAction(id: "rate.3", title: "Rate 3 Stars", aliases: ["3 stars"]),
        CommandAction(id: "next", title: "Next Photo", aliases: ["next"]),
        CommandAction(id: "export", title: "Export JPEG…", aliases: ["export"]),
        CommandAction(id: "resetAll", title: "Reset All Edits", aliases: ["revert"]),
    ]
    var palette: CommandPalette { CommandPalette(actions: actions) }

    func best(_ text: String, _ edit: EditGraph? = nil) -> CommandSuggestion? {
        palette.suggestions(for: text, edit: (edit ?? start, context)).first
    }

    func testControlIDsAreUnique() {
        let ids = EditControls.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(EditControls.exposure.value(in: start, context: context), 0.7, accuracy: 1e-6)
    }

    /// Found in the search by its name, set through its id, and put back: by each control's
    /// id, and by the ones they had before #139.
    func testEveryControlReachesItsSetting() throws {
        for control in EditControls.all {
            let old = EditControls.renamed.filter { $0.value == control.id }.map(\.key)
            XCTAssertTrue(!old.isEmpty || control.id == "exposure.exposure" || control.tool == .highlightsShadows, control.id)
            for id in old + [control.id] { XCTAssertEqual(EditControls.control(id)?.id, control.id, id) }
            XCTAssertTrue(palette.suggestions(for: control.title, edit: (start, context), limit: 40).contains { $0.command == .focus(control: control.id) }, control.id)
            var graph = start
            let value = control.value(in: start, context: context), other = control.differs(value, control.range.upperBound) ? control.range.upperBound : control.range.lowerBound
            control.set(other, in: &graph, context: context)
            XCTAssertFalse(control.differs(control.value(in: graph, context: context), other), control.id)
            XCTAssertEqual(graph.nodes.filter { start.nodes[$0.key] != $0.value }.map(\.key), [NodeID(control.tool)], control.id)
            XCTAssertTrue(graph.changedControls(from: start, context: context).contains { $0.id == control.id }, control.id)
            graph.apply(.reset(control: control.id), start: start, context: context)
            XCTAssertEqual(graph.changedControls(from: start, context: context).map(\.id), [], control.id)
        }
    }

    func testShownUnits() throws {
        var h = start
        let sat = try XCTUnwrap(EditControls.control("color_grading.saturation"))
        sat.set(-0.2, in: &h, context: context)
        XCTAssertEqual(sat.format(sat.value(in: h, context: context)), "−20%")
        let blue = try XCTUnwrap(EditControls.control("color_mixer.blue.saturation"))
        XCTAssertEqual(blue.format(1.2), "+20%", "the mixer's 1 is no change")
        XCTAssertEqual(blue.display.stored(20), 1.2, accuracy: 1e-6)
        EditControls.exposure.set(99, in: &h, context: context)
        XCTAssertEqual(EditControls.exposure.value(in: h, context: context), 4, accuracy: 1e-6, "held to the range")
    }

    func testNamesMatchFuzzily() {
        XCTAssertEqual(best("exp")?.title, "Exposure", "Exposure before Mask exposure and Export")
        XCTAssertEqual(best("exp")?.value, "+0.70 EV")
        XCTAssertEqual(best("wb")?.title, "Light temperature")
        XCTAssertEqual(best("wb")?.value, EditControls.temperature.format(5502), "the light the camera recorded")
        XCTAssertEqual(best("tint")?.title, "Tint", "before the color wheels' tints")
        for cast in ["green", "magenta"] {
            XCTAssertTrue(palette.suggestions(for: cast, edit: (start, context)).contains { $0.title == "Tint" }, cast)
        }
        XCTAssertEqual(best("bsat")?.title, "Blue saturation")
        XCTAssertEqual(best("blue sat")?.title, "Blue saturation")
        XCTAssertEqual(best("vib")?.title, "Vibrance")
        XCTAssertEqual(best("contrast")?.command, .focus(control: "tone_mapping.contrast"))
        XCTAssertEqual(CommandPalette.score("xyz", ["Exposure"]), 0)
    }

    /// Before the Tone Equalizer's zones, Color Grading's sliders and Black level.
    func testHighlightsShadowsWhitesAndBlacksAreFound() throws {
        for name in ["highlights", "shadows", "whites", "blacks"] {
            for typed in [name, String(name.dropLast()), String(name.prefix(4))] {
                XCTAssertEqual(best(typed)?.command, .focus(control: "highlights_shadows." + name), typed)
            }
            // The only thing with just that name.
            XCTAssertEqual(EditControls.all.filter { $0.searchNames.contains { $0.lowercased() == name } }.map(\.id), ["highlights_shadows." + name])
        }
        let highlights = try XCTUnwrap(EditControls.control("highlights_shadows.highlights"))
        XCTAssertEqual([-1, -0.35, 0, 1].map(highlights.format), ["−100", "−35", "±0", "+100"])
        XCTAssertEqual(highlights.display.parse("-35"), -0.35)
    }

    /// Every fader and wheel the panel draws is in the search, with its value.
    func testZonesAndWheelsAreFound() {
        let wheels = [EditControls.shadowsWheel, EditControls.midtonesWheel, EditControls.highlightsWheel]
        XCTAssertEqual(EditControls.zones.count, 9)
        for c in EditControls.zones + wheels.flatMap({ [$0.hue, $0.strength] }) {
            XCTAssertEqual(best(c.title)?.command, .focus(control: c.id), c.title)
            XCTAssertEqual(best(c.title)?.value, c.format(c.value(in: start, context: context)), c.title)
        }
    }

    /// "sat" is every saturation and nothing else: "Reset All Edits" and "Sharpen threshold"
    /// have its letters too, in order.
    func testScatteredLettersOnlyWhenNoWordMatches() {
        let titles = palette.suggestions(for: "sat", edit: (start, context), limit: 20).map(\.title)
        XCTAssertEqual(titles.first, "Saturation")
        XCTAssertEqual(titles.count, 11, "the grade's three and the mixer's eight")
        XCTAssertTrue(titles.allSatisfy { $0.localizedCaseInsensitiveContains("saturation") }, "\(titles)")
        XCTAssertEqual(best("bsat")?.title, "Blue saturation", "no word starts so")
    }

    /// The best match is beside the field wherever the field is, and the arrow keys move
    /// the way they point.
    func testResultsReadAwayFromTheField() {
        let ranked = palette.suggestions(for: "sat", edit: (start, context), limit: 3)
        let panel = CommandResults(ranked, field: .below), library = CommandResults(ranked, field: .above)
        XCTAssertEqual(ranked.first?.title, "Saturation")
        XCTAssertEqual(panel.rows.map(\.rank), [2, 1, 0])
        XCTAssertEqual(panel.rows.last?.suggestion, ranked[0])
        XCTAssertEqual(library.rows.map(\.rank), [0, 1, 2])
        XCTAssertEqual(panel.rank(from: 0, moving: .up), 1)
        XCTAssertEqual(panel.rank(from: 0, moving: .down), 0, "the field is below")
        XCTAssertEqual(panel.rank(from: 2, moving: .up), 2)
        XCTAssertEqual(library.rank(from: 0, moving: .down), 1)
        XCTAssertEqual(library.rank(from: 0, moving: .up), 0)
        XCTAssertEqual(CommandResults([], field: .below).rank(from: 0, moving: .up), 0)
    }

    func testModulesAndActions() throws {
        let rows = palette.suggestions(for: "grade", edit: (start, context)).map(\.title)
        XCTAssertTrue(rows.contains("Reset Color Grading"), "\(rows)")
        XCTAssertTrue(rows.contains("Turn Color Grading On"), "it isn't in a new edit")
        XCTAssertTrue(palette.suggestions(for: "denoise", edit: (start, context)).map(\.title).contains("Turn Denoise Off"))
        XCTAssertEqual(best("crop 4")?.command, .action(id: "crop.4:5"))
        XCTAssertEqual(best("3 st")?.command, .action(id: "rate.3"))
        XCTAssertEqual(best("next")?.command, .action(id: "next"))
        XCTAssertEqual(best("export")?.command, .action(id: "export"))
        // With no edit (the library), only actions.
        let library = palette.suggestions(for: "exp")
        XCTAssertEqual(library.first?.command, .action(id: "export"))
        XCTAssertTrue(library.allSatisfy { if case .action = $0.command { return true }; return false })
    }

    func testResetsAndSwitches() throws {
        var h = start
        EditControls.exposure.set(2, in: &h, context: context)
        let vib = try XCTUnwrap(EditControls.control("color_grading.vibrance"))
        vib.set(0.3, in: &h, context: context)
        XCTAssertEqual(Set(h.changedControls(from: start, context: context).map(\.title)), ["Exposure", "Vibrance"])

        h.apply(.reset(control: EditControls.exposure.id), start: start, context: context)
        XCTAssertEqual(EditControls.exposure.value(in: h, context: context), 0.7, accuracy: 1e-6, "back to the photo's start, not 0")
        h.apply(.resetModule(tool: .colorGrading), start: start, context: context)
        XCTAssertEqual(h.changedControls(from: start, context: context).count, 0)

        let denoise = NodeID(.denoise)
        h.apply(.switchModule(tool: DenoiseModule.tool, on: false), start: start, context: context)
        XCTAssertFalse(h.isEnabled(denoise))
        h.apply(.switchModule(tool: DenoiseModule.tool, on: nil), start: start, context: context)
        XCTAssertTrue(h.isEnabled(denoise))
        // A module the edit doesn't have yet is added when switched on.
        h.apply(.switchModule(tool: LocalContrastModule.tool, on: true), start: start, context: context)
        XCTAssertTrue(h.isEnabled(NodeID(.localContrast)))
    }

    /// A wheel's hue goes round; everything else stops at its ends.
    func testStepping() {
        let hue = EditControls.midtonesWheel.hue
        XCTAssertEqual(hue.stepped(358, by: 5), 3, accuracy: 1e-3)
        XCTAssertEqual(hue.stepped(2, by: -5), 357, accuracy: 1e-3)
        XCTAssertEqual(hue.stepped(100, by: 5), 105, accuracy: 1e-3)
        XCTAssertEqual(EditControls.exposure.stepped(3.95, by: 0.1), 4)
        XCTAssertEqual(EditControls.midtonesWheel.strength.stepped(0, by: -0.1), 0)
    }

    func testSteps() {
        XCTAssertEqual(EditControls.exposure.step, 0.1, accuracy: 1e-6)
        XCTAssertEqual(EditControls.temperature.step, 200, accuracy: 1e-6)
        XCTAssertEqual(EditControls.control("color_grading.saturation")!.step, 0.05, accuracy: 1e-6, "5 % of saturation")
    }

    // MARK: In a mask

    /// Every slider a mask has is found by its name, and does what it does to the mask only. The
    /// tools it can't have aren't found.
    func testInAMask() throws {
        let mask = MaskAdjustmentTests.sky, graph = MaskAdjustmentTests.masked().graph
        let palette = CommandPalette(controls: EditControls.controls(ofMask: mask), actions: actions)
        func found(_ text: String, in graph: EditGraph) -> [EditCommand] { palette.suggestions(for: text, edit: (graph, context), limit: 40).map(\.command) }
        for control in EditControls.all {
            let its = EditControls.control(control.id, ofMask: mask)
            XCTAssertEqual(its != nil, EditControls.maskTools.contains(control.tool), control.id)
            XCTAssertEqual(found((its ?? control).title, in: graph).contains(.focus(control: control.id)), its != nil, control.id)
            guard let its else { continue }
            let node = NodeID(control.tool, in: mask)
            XCTAssertEqual(its.node, node)
            // Its tools are only offered to switch off once they do something.
            XCTAssertFalse(found(control.moduleName, in: graph).contains { $0.node(in: mask) == node && $0 != .focus(control: control.id) }, control.id)
            var changed = graph
            its.set(its.defaultValue == its.range.upperBound ? its.range.lowerBound : its.range.upperBound, in: &changed, context: context)
            XCTAssertEqual(changed.nodes.filter { graph.nodes[$0.key] != $0.value }.map(\.key), [node], control.id)
            let changedControls = changed.changedControls(from: start, context: context, controls: EditControls.controls(ofMask: mask))
            XCTAssertTrue(changedControls.contains { $0.id == control.id }, control.id)
            XCTAssertEqual(changed.changedControls(from: start, context: context).map(\.id), [], "not a change to the whole photo")
            let off = EditCommand.switchModule(tool: control.tool, on: false), reset = EditCommand.resetModule(tool: control.tool)
            for command in [off, reset] { XCTAssertTrue(found(control.moduleName, in: changed).contains(command), "\(command)") }
            for command in [off, reset, .reset(control: control.id)] {
                XCTAssertEqual(command.node(in: mask), node)
                var undone = changed
                undone.apply(command, in: mask, start: start, context: context)
                XCTAssertNotEqual(undone.nodes[node], changed.nodes[node], "\(command)")
                XCTAssertEqual(undone.changedControls(from: start, context: context, controls: EditControls.controls(ofMask: mask)).map(\.id).filter { $0 == control.id }, [], "\(command)")
                XCTAssertEqual(undone.nodes.filter { $0.key != node }, graph.nodes)
                // A slider that was put back leaves White Balance's light a rounding away.
                if command != .reset(control: control.id) { XCTAssertEqual(undone.hasSwitch(node), command == off, "one that was put back is as good as new") }
            }
        }
        XCTAssertEqual(found("next", in: graph), [.action(id: "next")])
    }
}

final class PasteEditTests: XCTestCase {
    /// Pasting takes the look, not the framing: exposure and grading come over, the crop
    /// and orientation stay the photo's own.
    func testPastingAnEdit() throws {
        let start = EditGraph.defaults(isRaw: true)
        var source = start
        EditControls.exposure.set(1.5, in: &source, context: RenderContext())
        var grade = ColorBalanceRGBModule(); grade.vibrance = 0.3
        source.update(grade)
        var crop = CropModule(); crop.left = 0.1
        source.update(crop)

        var target = start
        var ownCrop = CropModule(); ownCrop.top = 0.2
        target.update(ownCrop)
        var local = LocalContrastModule(); local.detail = 0.8
        target.update(local)

        var document = EditDocument(target, isRaw: true)
        document.paste(source)
        let pasted = document.graph
        XCTAssertEqual(EditControls.exposure.value(in: pasted, context: RenderContext()), 1.5, accuracy: 1e-6)
        XCTAssertEqual(pasted.settings(ColorBalanceRGBModule.self).vibrance, 0.3, accuracy: 1e-6)
        XCTAssertEqual(pasted.settings(CropModule.self).top, 0.2, accuracy: 1e-6, "its own crop")
        XCTAssertEqual(pasted.settings(CropModule.self).left, 0, accuracy: 1e-6)
        XCTAssertEqual(pasted.settings(LocalContrastModule.self).detail, 0.8, accuracy: 1e-6, "modules only it has stay")
        // Pasting the same again changes nothing, and isn't a step.
        document.paste(source)
        XCTAssertEqual(document.graph, pasted)
        // Undone in one step, back to where it was.
        document.undo()
        XCTAssertEqual(document.graph, target)
        XCTAssertFalse(document.canUndo)
    }
}
