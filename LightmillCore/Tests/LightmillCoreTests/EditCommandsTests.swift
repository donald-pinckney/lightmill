import XCTest
@testable import LightmillCore

/// The control catalog and the command palette.
final class EditCommandsTests: XCTestCase {
    let start = EditHistory.sceneReferredDefaults()
    let actions = [
        CommandAction(id: "crop.4:5", title: "Crop 4:5", aliases: ["aspect 4:5"]),
        CommandAction(id: "rate.3", title: "Rate 3 Stars", aliases: ["3 stars"]),
        CommandAction(id: "next", title: "Next Photo", aliases: ["next"]),
        CommandAction(id: "export", title: "Export JPEG…", aliases: ["export"]),
        CommandAction(id: "resetAll", title: "Reset All Edits", aliases: ["revert"]),
    ]
    var palette: CommandPalette { CommandPalette(actions: actions) }

    func best(_ text: String, _ history: EditHistory? = nil) -> CommandSuggestion? {
        palette.suggestions(for: text, history: history ?? start).first
    }

    func testControlIDsAreUnique() {
        let ids = EditControls.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(EditControls.exposure.value(in: start), 0.7, accuracy: 1e-6)
    }

    func testShownUnits() throws {
        var h = start
        let sat = try XCTUnwrap(EditControls.control("colorbalancergb.saturation"))
        sat.set(-0.2, in: &h)
        XCTAssertEqual(sat.format(sat.value(in: h)), "−20%")
        let blue = try XCTUnwrap(EditControls.control("colorequal.saturation5"))
        XCTAssertEqual(blue.format(1.2), "+20%", "the mixer's 1 is no change")
        XCTAssertEqual(blue.display.stored(20), 1.2, accuracy: 1e-6)
        EditControls.temperature.set(3400, in: &h)
        let cal = try XCTUnwrap(h.settings(ColorCalibrationModule.self))
        XCTAssertEqual(cal.illuminant, ColorCalibrationModule.Illuminant.blackBody.rawValue, "warm light follows the black body")
        EditControls.exposure.set(99, in: &h)
        XCTAssertEqual(EditControls.exposure.value(in: h), 4, accuracy: 1e-6, "held to the range")
    }

    func testNamesMatchFuzzily() {
        XCTAssertEqual(best("exp")?.title, "Exposure", "Exposure before Mask exposure and Export")
        XCTAssertEqual(best("exp")?.value, "+0.70 EV")
        XCTAssertEqual(best("wb")?.title, "Light temperature")
        XCTAssertEqual(best("bsat")?.title, "Blue saturation")
        XCTAssertEqual(best("blue sat")?.title, "Blue saturation")
        XCTAssertEqual(best("vib")?.title, "Vibrance")
        XCTAssertEqual(best("contrast")?.command, .focus(control: "sigmoid.contrast"))
        XCTAssertEqual(CommandPalette.score("xyz", ["Exposure"]), 0)
    }

    func testModulesAndActions() throws {
        let rows = palette.suggestions(for: "grade", history: start).map(\.title)
        XCTAssertTrue(rows.contains("Reset Color Grading"), "\(rows)")
        XCTAssertFalse(rows.contains("Turn Color Grading On"), "it's on in a new raw edit (the highlights saturation lift)")
        XCTAssertTrue(palette.suggestions(for: "denoise", history: start).map(\.title).contains("Turn Denoise Off"))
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
        EditControls.exposure.set(2, in: &h)
        let vib = try XCTUnwrap(EditControls.control("colorbalancergb.vibrance"))
        vib.set(0.3, in: &h)
        XCTAssertEqual(Set(h.changedControls(from: start).map(\.title)), ["Exposure", "Vibrance"])

        h.apply([.reset(control: EditControls.exposure.id)], start: start)
        XCTAssertEqual(EditControls.exposure.value(in: h), 0.7, accuracy: 1e-6, "back to the photo's start, not 0")
        h.apply([.resetModule(operation: ColorBalanceRGBModule.operation)], start: start)
        XCTAssertEqual(h.changedControls(from: start).count, 0)

        let denoise = ModuleInstanceID(operation: DenoiseModule.operation, multiPriority: 0)
        h.apply([.switchModule(operation: DenoiseModule.operation, on: false)], start: start)
        XCTAssertFalse(h.isEnabled(denoise))
        h.apply([.switchModule(operation: DenoiseModule.operation, on: nil)], start: start)
        XCTAssertTrue(h.isEnabled(denoise))
        // A module the edit doesn't have yet is added when switched on.
        h.apply([.switchModule(operation: LocalContrastModule.operation, on: true)], start: start)
        XCTAssertTrue(h.isEnabled(ModuleInstanceID(operation: LocalContrastModule.operation, multiPriority: 0)))
    }

    func testSteps() {
        XCTAssertEqual(EditControls.exposure.step, 0.1, accuracy: 1e-6)
        XCTAssertEqual(EditControls.temperature.step, 200, accuracy: 1e-6)
        XCTAssertEqual(EditControls.control("colorbalancergb.saturation")!.step, 0.05, accuracy: 1e-6, "5 % of saturation")
    }
}

final class PasteEditTests: XCTestCase {
    /// Pasting takes the look, not the framing: exposure and grading come over, the crop
    /// and orientation stay the photo's own.
    func testPastingAnEdit() throws {
        let start = EditHistory.sceneReferredDefaults()
        var source = start
        EditControls.exposure.set(1.5, in: &source)
        var grade = ColorBalanceRGBModule(); grade.vibrance = 0.3
        source.update(grade)
        var crop = CropModule(); crop.left = 0.1
        source.update(crop)

        var target = start
        var ownCrop = CropModule(); ownCrop.top = 0.2
        target.update(ownCrop)
        var local = LocalContrastModule(); local.detail = 0.8
        target.update(local)

        let pasted = target.pasting(source)
        XCTAssertEqual(EditControls.exposure.value(in: pasted), 1.5, accuracy: 1e-6)
        XCTAssertEqual(pasted.settings(ColorBalanceRGBModule.self)?.vibrance ?? 0, 0.3, accuracy: 1e-6)
        XCTAssertEqual(pasted.settings(CropModule.self)?.top ?? 0, 0.2, accuracy: 1e-6, "its own crop")
        XCTAssertEqual(pasted.settings(CropModule.self)?.left ?? 1, 0, accuracy: 1e-6)
        XCTAssertEqual(pasted.settings(LocalContrastModule.self)?.detail ?? 0, 0.8, accuracy: 1e-6, "modules only it has stay")
        // Undo-able, step by step, back to where it was.
        var undone = pasted
        undone.end = target.end
        XCTAssertEqual(undone.resolved, target.resolved)
        // Pasting the same again changes nothing.
        XCTAssertEqual(pasted.pasting(source).items.count, pasted.items.count)
    }
}
