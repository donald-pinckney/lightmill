@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// The edit the apps hold, and its undo.
final class EditDocumentTests: XCTestCase {
    let context = ToolFormatTests.context
    /// Every tool, set to something else than a new photo has.
    static let tools: [any Tool] = {
        var sharpen = SharpenModule()
        sharpen.amount = 1.2
        return Dictionary((ToolFormatTests.edited as [any Tool]).map { (type(of: $0).tool, $0) } + [(.orientation, FlipModule(orientation: 6)), (.sharpening, sharpen)]) { $1 }
            .sorted { $0.key < $1.key }.map(\.value)
    }()

    func id(_ tool: any Tool) -> NodeID { NodeID(type(of: tool).tool) }

    /// One of everything the apps do, each a change on its own from the defaults of a raw.
    static let changes: [(name: String, change: (inout EditDocument) -> Void)] = {
        let source: EditGraph = {
            var graph = EditGraph.defaults(isRaw: true)
            for tool in tools { graph.update(tool) }
            return graph
        }()
        return tools.map { tool in ("\(type(of: tool).tool)", { $0.change(NodeID(type(of: tool).tool)) { $0.update(tool) } }) } + [
            ("off", { $0.change("sharpening") { $0.setEnabled(false, "sharpening") } }),
            ("on", { $0.change("local_contrast") { $0.setEnabled(true, "local_contrast") } }),
            ("reset", { $0.change("exposure") { $0.update(TestGraphs.bright) }; $0.change("crop") { $0.update(TestGraphs.cropped) }; $0.reset(["exposure"]) }),
            ("reset the crop", { $0.change { $0.update(TestGraphs.turned); $0.update(TestGraphs.cropped) }; $0.reset(["crop", "rotate_perspective"]) }),
            ("paste", { $0.paste(source) }),
            ("reset all", { $0.paste(source); $0.resetAll() }),
        ]
    }()

    // MARK: Tools

    /// Color Mixer and then Color Grading is the same edit as the other way round, and so is
    /// any order of all of them.
    func testTheOrderToolsAreTurnedOnInDoesNotMatter() {
        var random = SeededRandom(132)
        let source = sampleImage(width: 40, height: 28)
        for isRaw in [true, false] {
            func edited(_ tools: [any Tool]) -> EditGraph {
                var document = EditDocument(isRaw: isRaw)
                for tool in tools { document.change(id(tool)) { $0.update(tool) } }
                return document.graph
            }
            var mixer = ColorEqualizerModule(), grade = ColorBalanceRGBModule()
            mixer.saturation[2] = 1.5; grade.vibrance = 0.4
            XCTAssertEqual(edited([mixer, grade]), edited([grade, mixer]))
            let graph = edited(Self.tools), context = context.with { $0.sceneReferred = isRaw }
            let picture = Pipeline.render(source, graph: graph, context: context).image
            XCTAssertEqual(graph.path(), Base.standard(1).nodes)
            for _ in 0..<10 {
                let other = edited(Self.tools.shuffled(using: &random))
                XCTAssertEqual(other, graph)
                XCTAssertEqual(Pipeline.render(source, graph: other, context: context).image.pixels, picture.pixels)
            }
        }
    }

    /// A panel is for its tool's standard node: others an import has are left alone, and a
    /// tool that only has one of those is off until it's turned on, in its own place.
    func testAPanelIsForItsStandardNode() throws {
        let primaries = DarktableGraphTests.primaries(), mapping = DarktableGraphTests.colorin(blueMapping: true)
        let imported = EditGraph(darktable: EditHistory(items: [mapping, primaries, DarktableGraphTests.toneItem]), isRaw: true)
        XCTAssertTrue(imported.isEnabled("color_calibration#primaries") && imported.isEnabled(.blueMapping))
        XCTAssertFalse(imported.isEnabled("color_calibration"))
        XCTAssertEqual(imported.settings(ColorCalibrationModule.self), ColorCalibrationModule())
        var document = EditDocument(imported, isRaw: true)
        document.change(EditControls.tint.node) { EditControls.tint.set(20, in: &$0, context: context) }
        XCTAssertTrue(document.graph.isEnabled("color_calibration"))
        for other in ["color_calibration#primaries", .blueMapping] as [NodeID] { XCTAssertEqual(document.graph.nodes[other], imported.nodes[other]) }
        XCTAssertEqual(document.graph.path(), imported.path())
        // Of two Exposures, the panel's is the first of darktable's.
        let two = EditHistory(items: [DarktableGraphTests.with(TestGraphs.bright.historyItem()) { $0.multiPriority = 1 }, DarktableGraphTests.toneItem])
        var second = EditDocument(EditGraph(darktable: two, isRaw: true), isRaw: true)
        XCTAssertFalse(second.graph.isEnabled("exposure"))
        second.change { $0.setEnabled(true, "exposure") }
        XCTAssertEqual(second.graph.nodes["exposure#1"]?.settings, TestGraphs.bright.settings)
        XCTAssertEqual(second.graph.path().filter { second.graph.nodes[$0]?.tool == .exposure }.count, 2)
    }

    /// A tool that isn't on the way to the photo shows as off, and goes back in its place.
    func testAToolThatIsntOnThePathIsOff() {
        var graph = EditGraph.defaults(isRaw: true)
        graph.connect("orientation", "highlights_shadows")
        XCTAssertFalse(graph.path().contains("exposure"))
        XCTAssertFalse(graph.isEnabled("exposure"))
        let settings = graph.nodes["exposure"]!.settings
        graph.setEnabled(true, "exposure")
        XCTAssertTrue(graph.isEnabled("exposure"))
        XCTAssertEqual(graph.nodes["exposure"]!.settings, settings)
        XCTAssertEqual(graph.path(), Base.standard(1).nodes)
    }

    /// A control can be for another node than its tool's standard one.
    func testAControlForANamedNode() {
        var graph = EditGraph.defaults(isRaw: true), second = EditControls.exposure
        second.node = "exposure#sky"
        XCTAssertEqual(second.value(in: graph, context: context), 0)
        second.set(1.5, in: &graph, context: context)
        XCTAssertEqual(second.value(in: graph, context: context), 1.5)
        XCTAssertEqual(EditControls.exposure.value(in: graph, context: context), 0.7)
        XCTAssertEqual(graph.path().filter { graph.nodes[$0]?.tool == .exposure }, ["exposure", "exposure#sky"])
        second.reset(in: &graph, to: .defaults(isRaw: true), context: context)
        XCTAssertEqual(second.value(in: graph, context: context), 0)
    }

    func testResetKeepsDarktablesBlendingAndName() throws {
        let blended = DarktableGraphTests.with(TestGraphs.bright.historyItem()) {
            $0.blendVersion = 14; $0.blendParams = DarktableGraphTests.blend(mode: 1, opacity: 30)
            $0.multiName = "Sky"; $0.multiNameHandEdited = true
        }
        for isRaw in [true, false] {
            var document = EditDocument(EditGraph(darktable: EditHistory(items: [blended]), isRaw: isRaw), isRaw: isRaw)
            document.reset(["exposure"])
            let item = try XCTUnwrap(EditHistory(document.graph).current(ModuleInstanceID(operation: "exposure")))
            XCTAssertEqual([item.blendParams, item.params], [blended.blendParams, EditHistory.defaults(isRaw: true).current(item.instance)?.params].map { $0 ?? Data() }.enumerated().map {
                $0.offset == 1 && !isRaw ? ExposureModule().historyItem().params : $0.element })
            XCTAssertEqual(item.multiName, "Sky")
            XCTAssertEqual(item.enabled, isRaw)
        }
    }

    /// The before view is always turned as the photo is, however it came to be turned, and
    /// has nothing else of the edit.
    func testTheBeforeViewTurnsWithThePhoto() {
        let source = sampleImage(width: 40, height: 28), context = context.with { $0.fileOrientation = 0 }
        for isRaw in [true, false] {
            var document = EditDocument(isRaw: isRaw)
            func check(isUpright: Bool, _ step: String, line: UInt = #line) {
                let before = Pipeline.render(source, graph: document.before, context: context).image
                XCTAssertEqual(before.height > before.width, isUpright, step, line: line)
                var turnedOnly = document.start
                turnedOnly.nodes["orientation"] = document.graph.nodes["orientation"]
                XCTAssertEqual(before.pixels, Pipeline.render(source, graph: turnedOnly, context: context).image.pixels, step, line: line)
            }
            check(isUpright: false, "untouched")
            document.change("exposure") { $0.update(TestGraphs.bright) }
            document.change("crop") { $0.update(TestGraphs.cropped) }
            XCTAssertEqual(document.before, document.start, "only turning the photo changes it")
            document.change("orientation") { $0.update(FlipModule().rotatedCounterClockwise(fileOrientation: 0)) }
            check(isUpright: true, "rotated left")
            document.undo(); check(isUpright: false, "undone")
            document.redo(); check(isUpright: true, "redone")
            document.change("orientation") { $0.setEnabled(false, "orientation") }
            check(isUpright: false, "Orientation off, as darktable can have it")
            document.change("orientation") { $0.setEnabled(true, "orientation") }
            document.resetAll(); check(isUpright: false, "reset")
        }
    }

    // MARK: Undo

    /// Every kind of change goes back to the start, and forward to the same edit.
    func testUndoAndRedoOfEveryChange() {
        for (name, change) in Self.changes {
            var document = EditDocument(isRaw: true)
            var seen = [document.graph]
            change(&document)
            XCTAssertNotEqual(document.steps, [], name)
            let end = document.graph
            while document.canUndo { document.undo(); seen.append(document.graph) }
            XCTAssertEqual(document.graph, seen[0], name)
            document.undo()
            XCTAssertEqual(document.graph, seen[0], "nothing further back: \(name)")
            while document.canRedo { document.redo() }
            XCTAssertEqual(document.graph, end, name)
        }
        // All of them, one after another.
        var document = EditDocument(isRaw: true), states: [EditGraph] = [document.graph]
        for (_, change) in Self.changes {
            change(&document)
            if document.graph != states.last { states.append(document.graph) }
        }
        XCTAssertGreaterThan(states.count, Self.changes.count - 2)
        var back = document
        while back.canUndo { back.undo() }
        XCTAssertEqual(back.graph, states[0])
        while back.canRedo { back.redo() }
        XCTAssertEqual(back.graph, document.graph)
    }

    func testPasteIsOneStep() {
        var source = EditGraph.defaults(isRaw: true)
        for tool in Self.tools { source.update(tool) }
        var document = EditDocument(isRaw: true)
        document.change("exposure") { $0.update(TestGraphs.bright) }
        let before = document.graph
        document.paste(source)
        XCTAssertGreaterThan(document.steps.last!.nodes.count, 5)
        document.undo()
        XCTAssertEqual(document.graph, before)
        document.undo()
        XCTAssertEqual(document.graph, document.start)
        XCTAssertFalse(document.canUndo)
    }

    /// A tool that works through a mask isn't pasted: without it, it would change the whole photo.
    func testPasteLeavesOutWhatIsMasked() {
        var source = EditGraph.defaults(isRaw: true), document = EditDocument(isRaw: true)
        source.insert(TestGraphs.node(TestGraphs.bright), as: "exposure-2")
        source = TestGraphs.masking("exposure-2", from: .photo, in: source)
        document.paste(source)
        XCTAssertEqual(document.graph, document.start)
    }

    /// An edit with what this version doesn't know: a tool that takes a second picture, from a
    /// branch, and one with a mask.
    static let newer: EditGraph = {
        var graph = EditGraph.defaults(isRaw: true)
        graph.insert(Node(tool: ToolID(rawValue: "newer"), priority: 30, settings: ToolSettings(version: 1, values: [:])), as: "newer")
        graph.nodes["branched"] = TestGraphs.node(TestGraphs.bright)
        graph.connect(.photo, "branched")
        graph.connect("branched", "newer", "from a newer version")
        graph.insert(TestGraphs.node(TestGraphs.bright), as: "exposure-2")
        return TestGraphs.masking("exposure-2", from: .photo, in: graph)
    }()

    /// A tool that takes more than the picture isn't pasted: without its mask, it would change
    /// the whole photo.
    func testPasteLeavesOutWhatTakesMoreThanThePicture() {
        var source = Self.newer, document = EditDocument(isRaw: true)
        document.paste(source)
        XCTAssertEqual(document.graph, document.start)
        source.update(TestGraphs.bright)
        document.paste(source)
        var want = document.start
        want.update(TestGraphs.bright)
        XCTAssertEqual(document.graph, want)
    }

    /// Undoing Reset All brings all of it back. If another device has changed the links since,
    /// tools that need theirs don't come back over the whole photo.
    func testUndoingResetAllOfANewerEdit() {
        for changed in [false, true] {
            var document = EditDocument(Self.newer, isRaw: true)
            document.change("crop") { $0.update(TestGraphs.cropped) }
            let before = document.graph
            document.resetAll()
            if changed {
                var library = document.graph
                library.insert(TestGraphs.node(ColorBalanceRGBModule()), as: "grade-2")
                document.saved = document.graph
                document.merge(library, GraphClocks())
            }
            document.undo()
            if changed {
                XCTAssertTrue(document.graph.isEnabled("crop"))
                XCTAssertTrue(document.graph.path().contains("grade-2"))
                XCTAssertEqual(document.graph.path().filter { ["newer", "branched", "exposure-2", "mask"].contains($0) }, [])
            } else {
                XCTAssertEqual(document.graph, before)
            }
        }
    }

    /// A mask and its adjustments come back whatever another device did to the links.
    func testUndoingResetAllBringsMasksBack() {
        var document = EditDocument(isRaw: true)
        let mask = NodeID.random(.linearGradient), exposure = NodeID(.exposure, in: mask)
        document.change(mask) { $0.update(LinearGradientModule(), of: mask) }
        document.change(exposure) { $0.update(TestGraphs.bright, of: exposure) }
        document.resetAll()
        XCTAssertEqual(document.graph.masks, [])
        var library = document.graph
        library.insert(TestGraphs.node(ColorBalanceRGBModule()), as: "grade-2")
        document.saved = document.graph
        document.merge(library, GraphClocks())
        document.undo()
        XCTAssertEqual(document.graph.masks.map(\.id), [mask])
        XCTAssertTrue(document.graph.isEnabled(exposure))
        XCTAssertTrue(document.graph.links.contains(Link(from: mask, to: exposure, input: Link.mask)))
        XCTAssertTrue(document.graph.path().contains("grade-2"))
    }

    func testResetAllCanBeUndone() {
        var document = EditDocument(isRaw: true)
        document.change("exposure") { $0.update(TestGraphs.bright) }
        document.change("crop") { $0.update(TestGraphs.cropped) }
        let before = document.graph
        document.resetAll()
        XCTAssertEqual(document.graph, .defaults(isRaw: true))
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.graph, before)
        document.redo()
        XCTAssertEqual(document.graph, .defaults(isRaw: true))
        // With nothing to reset, there's nothing to undo.
        var untouched = EditDocument(isRaw: true)
        untouched.resetAll()
        XCTAssertFalse(untouched.canUndo)
    }

    /// Each drag is one step, also of the same slider twice.
    func testEachDragIsAStep() {
        let exposure = EditControls.exposure
        var document = EditDocument(isRaw: true), values = [exposure.value(in: document.graph, context: context)]
        for drag in [[1, 1.5, 2], [1.8, 1], [3]] as [[Float]] {
            document.endStep()
            for value in drag { document.change(exposure.node) { exposure.set(value, in: &$0, context: context) } }
            document.endStep()
            values.append(drag.last!)
        }
        // One that moved nothing, or went back to where it was, is none.
        document.endStep()
        document.endStep()
        for value in [2, 3] as [Float] { document.change(exposure.node) { exposure.set(value, in: &$0, context: context) } }
        document.endStep()
        XCTAssertEqual(document.steps.count, 3)
        for value in values.dropLast().reversed() {
            document.undo()
            XCTAssertEqual(exposure.value(in: document.graph, context: context), value)
        }
        XCTAssertFalse(document.canUndo)
        for value in values.dropFirst() {
            // Nothing is lost by a click on a slider after Undo.
            document.endStep()
            document.redo()
            XCTAssertEqual(exposure.value(in: document.graph, context: context), value)
        }
    }

    /// Escape in the middle of a drag: as if it hadn't begun, and there's nothing of it to redo.
    func testADragCanBeCancelled() {
        let mask = NodeID.random(.linearGradient)
        var document = EditDocument(isRaw: true)
        document.change("exposure") { $0.update(TestGraphs.bright) }
        let before = document.graph
        for changesAnything in [true, false] {
            document.endStep()
            if changesAnything {
                for x in [0.2, 0.4] as [Float] { document.change(mask) { $0.update(GradientMaskTests.linear(SIMD2(0, 0), SIMD2(x, 1)), of: mask) } }
                XCTAssertEqual(document.graph.masks.count, 1)
            }
            document.cancelStep()
            XCTAssertEqual(document.graph, before)
            XCTAssertEqual(document.steps.count, 1)
            XCTAssertFalse(document.canRedo)
        }
        document.undo()
        XCTAssertFalse(document.canUndo)
        document.cancelStep()
        XCTAssertTrue(document.canRedo)
    }

    /// Escape in the middle of drawing or moving a mask, after another device's change arrived.
    func testADragCancelledAfterAnotherDevicesChange() async throws {
        let mask = NodeID.random(.linearGradient), other = NodeID.random(.radialGradient), exposure = NodeID(.exposure, in: other)
        func end(_ x: Float) -> LinearGradientModule { GradientMaskTests.linear(SIMD2(0, 0), SIMD2(x, 1)) }
        func refresh() async throws {
            try devices[1].store.save(merging: &devices[1].document, for: Self.photo.id)
            try await sync()
            try devices[0].store.refresh(&devices[0].document, for: Self.photo.id)
        }
        func save() async throws {
            try devices[0].store.save(merging: &devices[0].document, for: Self.photo.id)
            try await sync()
            try devices[1].store.refresh(&devices[1].document, for: Self.photo.id)
            XCTAssertEqual(devices[0].document.graph, devices[1].document.graph)
        }
        var (devices, sync) = try await devices("a", "b")
        // The other draws one of its own while this one is drawn, saved or not.
        for isSaved in [false, true] {
            devices[0].document.endStep()
            devices[0].document.change(mask) { $0.update(end(0.2), of: mask) }
            if isSaved { try await save() }
            devices[1].document.change(other) { $0.update(RadialGradientModule(), of: other) }
            devices[1].document.change(exposure) { $0.update(TestGraphs.bright, of: exposure) }
            try await refresh()
            devices[0].document.change(mask) { $0.update(end(0.4), of: mask) }
            devices[0].document.cancelStep()
            try await save()
            XCTAssertEqual(devices[0].document.graph.masks.map(\.id), [other])
            XCTAssertTrue(devices[0].document.graph.isEnabled(exposure))
            XCTAssertTrue(devices[0].document.graph.links.contains(Link(from: other, to: exposure, input: Link.mask)))
            XCTAssertEqual(devices[0].document.steps, [])
            devices[1].document.undo(); devices[1].document.undo()
            try await refresh()
            XCTAssertEqual(devices[0].document.graph.masks, [])
        }
        // The other moves the same one. What's dragged here after that goes back to the other's.
        devices[0].document.change(mask) { $0.update(end(0.2), of: mask) }
        try await save()
        devices[0].document.endStep()
        devices[0].document.change(mask) { $0.update(end(0.4), of: mask) }
        try await save()
        devices[1].document.change(mask) { $0.update(end(0.9), of: mask) }
        try await refresh()
        for goesOn in [false, true] {
            if goesOn { devices[0].document.change(mask) { $0.update(end(0.5), of: mask) } }
            devices[0].document.cancelStep()
            XCTAssertEqual(devices[0].document.graph.settings(LinearGradientModule.self, of: mask), end(0.9), "\(goesOn)")
        }
    }

    /// Dragging a slider is one step, until another tool, or Undo, comes in between.
    func testConsecutiveChangesToOneToolAreOneStep() {
        var document = EditDocument(isRaw: true)
        func set(_ control: EditControl, _ value: Float) { document.change(control.node) { control.set(value, in: &$0, context: context) } }
        for i in 0..<50 { set(EditControls.exposure, Float(i) / 25) }
        XCTAssertEqual(document.steps.count, 1)
        set(EditControls.temperature, 7000); set(EditControls.tint, 10)
        set(EditControls.exposure, 1)
        XCTAssertEqual(document.steps.count, 3)
        document.undo()
        set(EditControls.tint, 20)
        XCTAssertEqual(document.steps.count, 3, "not joined with the step before, which was made earlier")
        XCTAssertFalse(document.canRedo)
        document.undo()
        let before = document.graph
        for value: Float in [21, 22] { set(EditControls.tint, value) }
        document.undo()
        XCTAssertEqual(document.graph, before, "nor with the one that was undone")
        // Dragged back to where it was, there's nothing to undo.
        var back = EditDocument(isRaw: true)
        for ev: Float in [0.8, 1, 0.7] { back.change("exposure") { EditControls.exposure.set(ev, in: &$0, context: context) } }
        XCTAssertFalse(back.canUndo)
        // Setting what's there already isn't a change, and leaves redo.
        back.change("exposure") { $0.update(TestGraphs.bright) }
        back.undo()
        back.change("exposure") { EditControls.exposure.set(0.7, in: &$0, context: context) }
        XCTAssertTrue(back.canRedo)
    }

    // MARK: darktable's edits

    /// An edit with past steps in darktable can be undone through them, down to where a
    /// photo's develop starts, or to nothing if it started elsewhere.
    func testUndoingAnImportedEdit() throws {
        let store = try LightmillStore(path: try temporaryDirectory(self).appendingPathComponent("a.db").path, device: "a")
        let photo = PhotoInfo(key: PhotoKey(contentHash: "00000000000000c1"), filename: "A.RAF")
        try store.addPhoto(photo)
        var history = EditHistory(items: [TestGraphs.bright.historyItem(), DarktableGraphTests.toneItem])
        history.update(CropModule())
        history.update(ToneEqualizerModule())
        history.end -= 1
        try store.save(EditDocument(darktable: history, isRaw: true), for: photo.id)
        var document = try store.document(for: photo.id)
        XCTAssertEqual(document.graph, EditGraph(darktable: history, isRaw: true))
        XCTAssertTrue(document.canRedo)
        document.redo()
        XCTAssertTrue(document.graph.isEnabled("tone_equalizer"))
        for end in (0..<4).reversed() {
            history.end = end
            // Tone Mapping being written or added is the same edit, and so not a step.
            if EditGraph(darktable: history, isRaw: true) == document.graph { continue }
            document.undo()
            XCTAssertEqual(document.graph.nodes.mapValues(\.settings), EditGraph(darktable: history, isRaw: true).nodes.mapValues(\.settings), "\(end)")
        }
        XCTAssertFalse(document.canUndo)
        // An edit from an earlier Lightmill starts with the defaults, which stay.
        var edit = EditHistory.defaults(isRaw: true)
        edit.update(TestGraphs.bright)
        try store.save(EditDocument(darktable: edit, isRaw: true), for: photo.id)
        document = try store.document(for: photo.id)
        document.undo()
        XCTAssertEqual(document.graph, .defaults(isRaw: true))
        XCTAssertFalse(document.canUndo)
    }

    /// Every kind of darktable edit is, from the library, the graph its history is; and it's
    /// saved again with nothing lost, its past steps too.
    func testEveryKindOfEditOpensAndSaves() throws {
        let store = try LightmillStore(path: try temporaryDirectory(self).appendingPathComponent("a.db").path, device: "a")
        for (n, (name, history)) in DarktableGraphTests.histories.enumerated() {
            let photo = PhotoInfo(key: PhotoKey(contentHash: String(format: "%016x", n)), filename: n % 2 == 0 ? "\(n).RAF" : "\(n).JPG")
            try store.addPhoto(photo)
            let graph = EditGraph(darktable: history, isRaw: photo.isRaw), document = EditDocument(darktable: history, isRaw: photo.isRaw)
            XCTAssertEqual(document.graph, graph, name)
            try store.save(document, for: photo.id)
            XCTAssertEqual(try store.graph(for: photo.id), graph, name)
            let opened = try store.document(for: photo.id), kept = EditHistory(opened.graph)
            XCTAssertEqual(opened.graph, graph, name)
            XCTAssertEqual(opened.steps, document.steps, name)
            XCTAssertEqual(kept.byInstance, history.byInstance, name)
            XCTAssertEqual(kept.order, history.order, name)
        }
    }

    /// Moving one of Tone Mapping's sliders changes that setting of what the photo is shown
    /// with, and nothing else: in an edit without a tone mapping Lightmill has or can read,
    /// that's the one it added.
    func testToneMappingStartsFromWhatIsShown() throws {
        let contrast = EditControls.control("tone_mapping.contrast")!, exact = context.with { $0.camera = nil }
        for (name, history) in DarktableGraphTests.histories {
            var document = EditDocument(EditGraph(darktable: history, isRaw: true), isRaw: true)
            func shown(_ plan: PipelinePlan) -> [ToolSettings] { plan.steps.filter { $0.node == "tone_mapping" }.compactMap { ($0.module as? SigmoidModule)?.settings } }
            let before = shown(Pipeline.plan(document.graph, for: exact))
            guard var expected = before.first else { continue }
            XCTAssertEqual(expected.values["contrast"]?.float, contrast.value(in: document.graph, context: context), name)
            document.change(contrast.node) { contrast.set(2.2, in: &$0, context: context) }
            expected.values["contrast"] = .number(2.2)
            let plan = Pipeline.plan(document.graph, for: exact)
            XCTAssertEqual(shown(plan), [expected], name)
            XCTAssertFalse(plan.notes.contains { $0.instance == ModuleInstanceID(operation: "sigmoid") }, name)
        }
    }

    /// AgX shows as Tone Mapping. It can be changed and undone, and goes back as AgX.
    func testAgXCanBeChangedAndUndone() throws {
        let store = try LightmillStore(path: try temporaryDirectory(self).appendingPathComponent("a.db").path, device: "a")
        let photo = PhotoInfo(key: PhotoKey(contentHash: "00000000000000c2"), filename: "A.RAF")
        try store.addPhoto(photo)
        let agx = ToneMappingConversionTests.agx(contrast: 3.5), id = agx.instance
        try store.save(EditDocument(darktable: EditHistory(items: [agx]), isRaw: true), for: photo.id)
        var document = try store.document(for: photo.id)
        XCTAssertTrue(document.graph.isEnabled("tone_mapping"))
        let contrast = EditControls.control("tone_mapping.contrast")!
        XCTAssertEqual(contrast.value(in: document.graph, context: context), 1.68, accuracy: 1e-4)
        document.change(contrast.node) { contrast.set(2.5, in: &$0, context: context) }
        try store.save(document, for: photo.id)
        XCTAssertEqual(EditHistory(try store.graph(for: photo.id)).forDarktableRelease().current(id)?.enabled, false)
        document = try store.document(for: photo.id)
        XCTAssertEqual(contrast.value(in: document.graph, context: context), 2.5)
        document.undo()
        try store.save(document, for: photo.id)
        XCTAssertEqual(EditHistory(document.graph).items, [agx])
        XCTAssertEqual(EditHistory(try store.graph(for: photo.id)).forDarktableRelease().resolved, [agx])
        // Pasted over, darktable doesn't tone map twice.
        document.paste(.defaults(isRaw: true))
        XCTAssertEqual(EditHistory(document.graph).current(id)?.enabled, false)
        XCTAssertEqual(contrast.value(in: document.graph, context: context), contrast.value(in: document.start, context: context))
        // And pasting it takes AgX along.
        var other = EditDocument(isRaw: true)
        other.paste(EditGraph(darktable: EditHistory(items: [agx]), isRaw: true))
        XCTAssertEqual(contrast.value(in: other.graph, context: context), 1.68, accuracy: 1e-4)
        XCTAssertEqual(EditHistory(other.graph).current(id)?.enabled, true)
        XCTAssertNil(EditHistory(other.graph).current(ModuleInstanceID(operation: "sigmoid")))
    }

    /// All of them, and a few often enough to come up twice in a row, or after an undo.
    static let controls = EditControls.all + Array(repeating: [EditControls.exposure, EditControls.temperature, EditControls.tint], count: 20).flatMap { $0 }

    /// A turn or a flip of a cropped photo shows the same part of it, turned, and is one step
    /// for Undo and for Redo, also right after another.
    func testTurningACroppedPhotoIsOneStep() {
        let source = sampleImage(width: 40, height: 32)
        let turns: [(turn: Turn, shown: FlipModule)] = [
            (.left, FlipModule(orientation: 0).rotatedCounterClockwise(fileOrientation: 0)),
            (.right, FlipModule(orientation: 0).rotatedClockwise(fileOrientation: 0)), (.flip, FlipModule(orientation: FlipModule.flipX)),
        ]
        for fileOrientation in 0..<8 as Range<Int32> {
            let context = context.with { $0.fileOrientation = fileOrientation }
            func picture(_ graph: EditGraph) -> ImageBuffer { Pipeline.render(source, graph: graph, context: context).image }
            for (turn, shown) in turns {
                var document = EditDocument(isRaw: false)
                document.change("crop") {
                    var crop = CropModule()
                    (crop.left, crop.top, crop.right, crop.bottom) = (0.125, 0.25, 0.5, 0.75)
                    (crop.ratioNumerator, crop.ratioDenominator) = (3, 2)
                    $0.update(crop)
                }
                let before = document
                document.change { $0.turn(turn, fileOrientation: fileOrientation) }
                var expected = picture(before.graph)
                shown.process(&expected, context: context)
                XCTAssertEqual(picture(document.graph), expected, "\(turn), \(fileOrientation)")
                let crop = document.graph.settings(CropModule.self)
                XCTAssertEqual([crop.ratioNumerator, crop.ratioDenominator], turn == .flip ? [3, 2] : [2, 3])
                let once = document.graph
                document.change { $0.turn(turn, fileOrientation: fileOrientation) }
                document.undo()
                XCTAssertEqual(document.graph, once)
                document.undo()
                XCTAssertEqual(document.graph, before.graph)
                document.redo()
                XCTAssertEqual(document.graph, once)
            }
        }
        // Without a crop, it gets none.
        var document = EditDocument(isRaw: true)
        document.change { $0.turn(.left, fileOrientation: 0) }
        XCTAssertNil(document.graph.nodes["crop"])
    }

    // MARK: The store, and other devices

    /// Every tool, saved and opened again: the same settings, links and undo steps.
    func testSavedAndOpened() throws {
        let store = try LightmillStore(path: try temporaryDirectory(self).appendingPathComponent("a.db").path, device: "a")
        for (n, isRaw) in [true, false].enumerated() {
            let photo = PhotoInfo(key: PhotoKey(contentHash: "00000000000000d\(n)"), filename: isRaw ? "A.RAF" : "A.JPG")
            try store.addPhoto(photo)
            XCTAssertFalse(try store.hasEdit(photo.id))
            var document = EditDocument(isRaw: isRaw)
            try store.save(document, for: photo.id)
            XCTAssertTrue(try store.hasEdit(photo.id))
            XCTAssertNil(try store.editTime(for: photo.id), "saving the start isn't an edit")
            for (name, change) in Self.changes {
                change(&document)
                try store.save(document, for: photo.id)
                let opened = try store.document(for: photo.id)
                XCTAssertEqual(opened.graph, document.graph, name)
                XCTAssertEqual(opened.steps, document.steps, name)
                XCTAssertEqual(opened.done, document.done, name)
                XCTAssertEqual(try store.graph(for: photo.id), document.graph, name)
            }
            document.undo(); document.undo()
            try store.save(document, for: photo.id)
            XCTAssertNotNil(try store.editTime(for: photo.id))
            var opened = try store.document(for: photo.id)
            XCTAssertEqual(opened.graph, document.graph)
            while opened.canRedo { opened.redo(); document.redo() }
            XCTAssertEqual(opened.graph, document.graph)
            document.resetAll()
            try store.save(document, for: photo.id)
            XCTAssertNil(try store.editTime(for: photo.id))
        }
    }

    /// A device, and the photo's edit open on it.
    struct Device {
        var store: LightmillStore
        var document: EditDocument
    }

    static let photo = PhotoInfo(key: PhotoKey(contentHash: "00000000000000e1"), filename: "A.RAF")

    /// Undoing a paste after another device changed one of its tools takes back the rest, and
    /// leaves that one as the other device has it.
    func testUndoLeavesWhatAnotherDeviceChangedSince() async throws {
        var (devices, sync) = try await devices("a", "b")
        var source = EditGraph.defaults(isRaw: true)
        for tool in Self.tools { source.update(tool) }
        devices[0].document.paste(source)
        try devices[0].store.save(devices[0].document, for: Self.photo.id)
        try await sync()
        var other = try devices[1].store.document(for: Self.photo.id)
        XCTAssertEqual(other.graph, devices[0].document.graph)
        XCTAssertFalse(other.canUndo, "another device's steps aren't this one's")
        other.change("exposure") { EditControls.exposure.set(-1, in: &$0, context: context) }
        try devices[1].store.save(other, for: Self.photo.id)
        try await sync()
        var document = try devices[0].store.document(for: Self.photo.id)
        XCTAssertEqual(document.graph, other.graph)
        document.undo()
        var expected = EditGraph.defaults(isRaw: true)
        expected.nodes["exposure"] = other.graph.nodes["exposure"]
        XCTAssertEqual(document.graph, expected)
        XCTAssertEqual(document.graph.settings(ExposureModule.self).exposure, -1)
        XCTAssertFalse(document.canUndo)
        // A step that's been overtaken entirely is passed over, and one before it undone.
        document.change("sharpening") { $0.setEnabled(false, "sharpening") }
        document.change("exposure") { $0.update(TestGraphs.bright) }
        try devices[0].store.save(document, for: Self.photo.id)
        try await sync()
        other = try devices[1].store.document(for: Self.photo.id)
        other.change("exposure") { EditControls.exposure.set(3, in: &$0, context: context) }
        try devices[1].store.save(other, for: Self.photo.id)
        try await sync()
        document = try devices[0].store.document(for: Self.photo.id)
        document.undo()
        XCTAssertEqual(document.graph.settings(ExposureModule.self).exposure, 3)
        XCTAssertTrue(document.graph.isEnabled("sharpening"))
        // What this device changes after that goes back to the other's value, reopened or not.
        document.change("exposure") { $0.update(TestGraphs.bright) }
        try devices[0].store.save(document, for: Self.photo.id)
        for var document in [document, try devices[0].store.document(for: Self.photo.id)] {
            document.undo()
            XCTAssertEqual(document.graph.settings(ExposureModule.self).exposure, 3)
        }
    }

    /// Another device's change arrives while a slider is dragged here, before anything of the
    /// drag is saved. Both stay, whether the open edit takes it in first or, with the photo
    /// closed at that moment, only saving does.
    func testAChangeArrivingDuringADrag() async throws {
        let saturation = try XCTUnwrap(EditControls.control("color_grading.saturation"))
        for isTakenIn in [true, false] {
            var (devices, sync) = try await devices("a", "b")
            func drag(_ ev: Float) { devices[0].document.change("exposure") { EditControls.exposure.set(ev, in: &$0, context: context) } }
            drag(1); drag(1.2)
            devices[1].document.change("color_grading") { saturation.set(0.4, in: &$0, context: context) }
            try devices[1].store.save(merging: &devices[1].document, for: Self.photo.id)
            try await sync()
            if isTakenIn {
                try devices[0].store.refresh(&devices[0].document, for: Self.photo.id)
                XCTAssertEqual(saturation.value(in: devices[0].document.graph, context: context), 0.4)
                XCTAssertEqual(devices[0].document.graph.settings(ExposureModule.self).exposure, 1.2)
                drag(1.5)
            }
            try devices[0].store.save(merging: &devices[0].document, for: Self.photo.id)
            try await sync()
            var expected = EditGraph.defaults(isRaw: true)
            EditControls.exposure.set(isTakenIn ? 1.5 : 1.2, in: &expected, context: context)
            saturation.set(0.4, in: &expected, context: context)
            for device in devices { XCTAssertEqual(try device.store.graph(for: Self.photo.id), expected) }
            XCTAssertEqual(devices[0].document.graph, expected)
            // The drag is one step, and only this device's.
            for var document in [devices[0].document, try devices[0].store.document(for: Self.photo.id)] {
                document.undo()
                XCTAssertEqual(document.graph.settings(ExposureModule.self).exposure, 0.7)
                XCTAssertEqual(document.graph.nodes["color_grading"], expected.nodes["color_grading"])
                XCTAssertFalse(document.canUndo)
                document.redo()
                XCTAssertEqual(document.graph, expected)
            }
            // Undone, saved and synced, the other's is still there.
            devices[0].document.undo()
            try devices[0].store.save(merging: &devices[0].document, for: Self.photo.id)
            try await sync()
            expected.nodes["exposure"] = EditGraph.defaults(isRaw: true).nodes["exposure"]
            for device in devices { XCTAssertEqual(try device.store.graph(for: Self.photo.id), expected) }
        }
    }

    /// Both devices change the same tool: the change saved last stays, on both, as when
    /// nothing is open.
    func testAChangeArrivingToTheSameTool() async throws {
        var (devices, sync) = try await devices("a", "b")
        func set(_ d: Int, _ ev: Float) { devices[d].document.change("exposure") { EditControls.exposure.set(ev, in: &$0, context: context) } }
        func save(_ d: Int) throws { try devices[d].store.save(merging: &devices[d].document, for: Self.photo.id) }
        func shown() throws -> [Float] {
            for i in devices.indices { try devices[i].store.refresh(&devices[i].document, for: Self.photo.id) }
            return devices.map { $0.document.graph.settings(ExposureModule.self).exposure }
        }
        set(0, 1); set(1, 3)
        try save(1); try await sync()
        XCTAssertEqual(try shown(), [1, 3])
        try save(0); try await sync()
        XCTAssertEqual(try shown(), [1, 1])
        // The slider is still held here when the other's next one arrives. Going on is a new
        // step, back to the other's.
        set(1, -2)
        try save(1); try await sync()
        XCTAssertEqual(try shown(), [-2, -2])
        set(0, 0.5); set(0, 0.4)
        devices[0].document.undo()
        XCTAssertEqual(devices[0].document.graph.settings(ExposureModule.self).exposure, -2)
        // A slider put back to where it was is a change like any other.
        set(0, 2); try save(0); try await sync()
        XCTAssertEqual(try shown(), [2, 2])
        set(0, -2); set(1, 1)
        try save(1); try await sync(); try save(0); try await sync()
        XCTAssertEqual(try shown(), [-2, -2])
        // One undone before it was saved isn't one.
        set(0, 2); devices[0].document.undo(); set(1, 1)
        try save(1); try await sync(); try save(0); try await sync()
        XCTAssertEqual(try shown(), [1, 1])
    }

    /// Both devices add a tool in the same place, and one of them hasn't saved it yet.
    func testALinkArrivingBeforeOneIsSaved() async throws {
        var (devices, sync) = try await devices("a", "b")
        for (d, id) in [(0, "exposure-1"), (1, "exposure-2")] as [(Int, NodeID)] {
            devices[d].document.change { $0.insert(TestGraphs.node(TestGraphs.bright), as: id) }
        }
        try devices[1].store.save(merging: &devices[1].document, for: Self.photo.id)
        try await sync()
        try devices[0].store.refresh(&devices[0].document, for: Self.photo.id)
        let line: [NodeID] = ["exposure", "exposure-1", "exposure-2"]
        XCTAssertEqual(devices[0].document.graph.path().filter { line.contains($0) }, line)
        try devices[0].store.save(merging: &devices[0].document, for: Self.photo.id)
        try await sync()
        for device in devices { XCTAssertEqual(try device.store.graph(for: Self.photo.id), devices[0].document.graph) }
        devices[0].document.undo()
        XCTAssertNil(devices[0].document.graph.nodes["exposure-1"])
        XCTAssertNotNil(devices[0].document.graph.nodes["exposure-2"])
        // What a newer Lightmill saved meanwhile is shown, and not changed.
        devices[0].document.change("exposure") { $0.update(TestGraphs.bright) }
        try devices[0].store.db.execute("UPDATE edits SET graph_version = 2")
        try devices[0].store.refresh(&devices[0].document, for: Self.photo.id)
        XCTAssertEqual(devices[0].document.graph, try devices[0].store.graph(for: Self.photo.id))
        XCTAssertThrowsError(try devices[0].store.save(merging: &devices[0].document, for: Self.photo.id)) { XCTAssert($0 is NewerEditError) }
    }

    /// Whatever two devices change, links too: it's the same whether this one saved just
    /// before the other's changes arrived or just after, on both and for undo.
    func testSavingJustAfterIsSavingJustBefore() async throws {
        for seed in 0..<40 as Range<UInt64> {
            var results: [[EditGraph]] = []
            for isSavedBefore in [true, false] {
                var random = SeededRandom(seed), (devices, sync) = try await devices("a", "b")
                func save(_ d: Int) throws { try devices[d].store.save(merging: &devices[d].document, for: Self.photo.id) }
                func change(_ d: Int) {
                    for n in 0..<Int.random(in: 1...4, using: &random) {
                        switch Int.random(in: 0..<10, using: &random) {
                        case 0..<4:
                            let control = Self.controls.randomElement(using: &random)!, value = Float.random(in: control.range, using: &random)
                            devices[d].document.change(control.node) { control.set(value, in: &$0, context: context) }
                        case 4: devices[d].document.reset([NodeID(Base.standardTools.randomElement(using: &random)!)])
                        case 5: devices[d].document.paste(EditGraph(darktable: DarktableGraphTests.histories.randomElement(using: &random)!.history, isRaw: true))
                        case 6: devices[d].document.resetAll()
                        case 7, 8:
                            let tool = Self.tools.randomElement(using: &random)!
                            devices[d].document.change { $0.insert(TestGraphs.node(tool), as: NodeID("\(type(of: tool).tool)-\(d)\(n)")) }
                        default: devices[d].document.undo()
                        }
                    }
                }
                change(0); try save(0); try await sync()
                try devices[1].store.refresh(&devices[1].document, for: Self.photo.id)
                change(1); try save(1); change(0)
                if isSavedBefore { try save(0) }
                try await sync()
                if seed % 2 == 0 { try devices[0].store.refresh(&devices[0].document, for: Self.photo.id) }
                try save(0); try await sync()
                XCTAssertEqual(try devices[0].store.graph(for: Self.photo.id), devices[0].document.graph, "seed \(seed)")
                XCTAssertEqual(try devices[1].store.graph(for: Self.photo.id), devices[0].document.graph, "seed \(seed)")
                XCTAssertTrue(devices[0].document.graph.resolved().dropped.isEmpty, "seed \(seed)")
                var states = [devices[0].document.graph]
                while devices[0].document.canUndo { devices[0].document.undo(); states.append(devices[0].document.graph) }
                while devices[0].document.canRedo { devices[0].document.redo(); states.append(devices[0].document.graph) }
                results.append(states)
            }
            XCTAssertEqual(results[0], results[1], "seed \(seed)")
        }
    }

    /// What a paste replaces leaves no link behind, the rest stays in order, and darktable gets
    /// each module once (#184).
    func testAPasteTakesWhatItReplacesOffThePath() {
        let edits = DarktableGraphTests.histories.map { ($0.name, EditGraph(darktable: $0.history, isRaw: true)) }, standard = Set(Base.standard(1).nodes)
        var replaced = 0
        for (from, source) in edits {
            for (to, before) in edits {
                var graph = before
                graph.paste(source)
                let what = "\(from) on \(to)", gone = Set(before.nodes.keys).subtracting(graph.nodes.keys)
                if !gone.isSubset(of: standard) { replaced += 1 }
                XCTAssertTrue(graph.links.allSatisfy { link in
                    [link.from, link.to].allSatisfy { $0 == .photo || $0 == .output || graph.nodes[$0] != nil || standard.contains($0) }
                }, what)
                let path = graph.path(), had = before.path().filter { !gone.contains($0) || standard.contains($0) }
                XCTAssertEqual(path.filter(Set(had).contains), had, what)
                let modules = graph.forDarktable().history.items.map(\.instance)
                XCTAssertEqual(modules.count, Set(modules).count, what)
            }
        }
        XCTAssertGreaterThan(replaced, 0)
    }

    /// Random edits, pastes, resets, undo and redo on two devices, saved, synced and opened
    /// again in between, against a plain list of what each step changed. Half of them have masks,
    /// and paste from the other device.
    func testAnySequence() async throws {
        for seed in 0..<150 as Range<UInt64> {
            var random = SeededRandom(seed)
            let hasMasks = seed % 2 == 1
            var (devices, sync) = try await devices("a", "b")
            for step in 0..<40 {
                let at = "seed \(seed), step \(step)"
                let d = Int.random(in: 0..<2, using: &random)
                let before = devices[d].document
                switch Int.random(in: (hasMasks ? -3 : 0)..<14, using: &random) {
                case ..<0:
                    Self.changeMasks(&devices[d].document, &random, context: context)
                case 0..<6:
                    let control = Self.controls.randomElement(using: &random)!, value = Float.random(in: control.range, using: &random)
                    devices[d].document.change(control.node) { control.set(value, in: &$0, context: context) }
                    XCTAssertFalse(devices[d].document.canRedo && devices[d].document.graph != before.graph, at)
                case 6:
                    let tool = Base.standardTools.randomElement(using: &random)!
                    devices[d].document.change(NodeID(tool)) { $0.setEnabled(!$0.isEnabled(NodeID(tool)), NodeID(tool)) }
                case 7:
                    devices[d].document.reset([NodeID(Base.standardTools.randomElement(using: &random)!)])
                case 8:
                    devices[d].document.paste(hasMasks ? devices[1 - d].document.graph
                        : EditGraph(darktable: DarktableGraphTests.histories.randomElement(using: &random)!.history, isRaw: true))
                case 9:
                    devices[d].document.resetAll()
                    XCTAssertEqual(devices[d].document.graph, .defaults(isRaw: true), at)
                case 10, 11:
                    devices[d].document.undo()
                    XCTAssertEqual(devices[d].document.graph != before.graph, before.canUndo, at)
                case 12:
                    devices[d].document.redo()
                    XCTAssertEqual(devices[d].document.graph != before.graph, before.canRedo, at)
                default:
                    try devices[d].store.save(devices[d].document, for: Self.photo.id)
                    try await sync()
                    for i in devices.indices {
                        let had = devices[i].document
                        devices[i].document = try devices[i].store.document(for: Self.photo.id)
                        // What was saved here is as it was, unless the other's reached it.
                        if i == d { XCTAssertEqual(devices[i].document.steps, had.steps, at) }
                    }
                }
                let document = devices[d].document
                // A change is undone to where it was, and redone to where it went.
                if document.steps.count > before.steps.count {
                    var back = document
                    back.undo()
                    XCTAssertEqual(back.graph, before.graph, at)
                    back.redo()
                    XCTAssertEqual(back.graph, document.graph, at)
                }
                XCTAssertTrue(document.graph.resolved().dropped.isEmpty, at)
                for id in document.graph.path() {
                    XCTAssertNotEqual(document.graph.nodes[id]?.isMask, true, at)
                    if let mask = id.mask { XCTAssertTrue(document.graph.links.contains(Link(from: mask, to: id, input: Link.mask)), at) }
                }
                XCTAssertNil(document.graph.path().first { document.graph.nodes[$0] == nil && Base.standard(1).nodes.contains($0) == false }, at)
            }
        }
    }

    /// Adds a mask, or does something to one there is.
    static func changeMasks(_ document: inout EditDocument, _ random: inout SeededRandom, context: RenderContext) {
        guard let mask = document.graph.masks.randomElement(using: &random)?.id, Int.random(in: 0..<4, using: &random) > 0 else {
            let id = NodeID(rawValue: "linear_gradient-\(UInt64.random(in: 0...UInt64.max, using: &random))")
            return document.change { $0.update(LinearGradientModule(), of: id) }
        }
        switch Int.random(in: 0..<8, using: &random) {
        case 0: document.change { $0.delete(mask) }
        case 1: document.change { $0.setEnabled(!$0.isEnabled(mask), mask) }
        case 2:
            let start = SIMD2(Float.random(in: 0...1, using: &random), 0)
            document.change(mask) { $0.update(GradientMaskTests.linear(start, SIMD2(0.5, 1)), of: mask) }
        case 3: document.reset([NodeID(EditControls.maskTools.randomElement(using: &random)!, in: mask)])
        default:
            let control = EditControls.controls(ofMask: mask).randomElement(using: &random)!, value = Float.random(in: control.range, using: &random)
            document.change(control.node) { control.set(value, in: &$0, context: context) }
        }
    }

    /// Edits with masks render, in any order of changes.
    func testAnyMasksRender() {
        let source = sampleImage(width: 24, height: 16)
        for seed in 0..<60 as Range<UInt64> {
            var random = SeededRandom(seed), document = EditDocument(isRaw: seed % 2 == 0)
            for _ in 0..<12 {
                switch Int.random(in: 0..<8, using: &random) {
                case 0: document.undo()
                case 1: document.redo()
                case 2: document.change { Bool.random(using: &random) ? $0.update(TestGraphs.cropped) : $0.update(TestGraphs.turned) }
                default: Self.changeMasks(&document, &random, context: context)
                }
                let result = Pipeline.render(source, graph: document.graph, context: context)
                XCTAssertFalse(result.image.pixels.contains { !$0.isFinite }, "seed \(seed)")
                XCTAssertFalse(result.notes.contains { $0.kind == .moduleMissing }, "seed \(seed)")
            }
        }
    }

    /// Without other devices, undoing everything is the start and redoing it is the end.
    func testAnySequenceGoesAllTheWayBackAndForward() throws {
        for seed in 0..<100 as Range<UInt64> {
            var random = SeededRandom(seed)
            var document = EditDocument(EditGraph(darktable: DarktableGraphTests.histories.randomElement(using: &random)!.history, isRaw: true), isRaw: true)
            let start = document.graph
            var states = [start]
            for _ in 0..<30 {
                let count = document.steps.count
                switch Int.random(in: 0..<8, using: &random) {
                case 0..<5:
                    let control = Self.controls.randomElement(using: &random)!, value = Float.random(in: control.range, using: &random)
                    document.change(control.node) { control.set(value, in: &$0, context: context) }
                case 5: document.reset([NodeID(Base.standardTools.randomElement(using: &random)!)])
                case 6: document.paste(EditGraph(darktable: DarktableGraphTests.histories.randomElement(using: &random)!.history, isRaw: true))
                default: document.resetAll()
                }
                if document.steps.count < count { states.removeLast() } else if document.steps.count == count { states[states.count - 1] = document.graph } else { states.append(document.graph) }
            }
            for state in states.dropLast().reversed() { document.undo(); XCTAssertEqual(document.graph, state, "seed \(seed)") }
            XCTAssertFalse(document.canUndo)
            for state in states.dropFirst() { document.redo(); XCTAssertEqual(document.graph, state, "seed \(seed)") }
            XCTAssertFalse(document.canRedo)
        }
    }
}

extension XCTestCase {
    /// Devices that share a photo with a raw's starting edit.
    func devices(_ names: String...) async throws -> ([EditDocumentTests.Device], sync: () async throws -> Void) {
        let dir = try temporaryDirectory(self), server = InMemorySyncServer()
        nonisolated(unsafe) var time: Int64 = 1_000_000
        let stores = try names.map { try LightmillStore(path: dir.appendingPathComponent("\($0).db").path, device: $0) { time += 10; return time } }
        try stores[0].addPhoto(EditDocumentTests.photo)
        try stores[0].save(EditDocument(isRaw: true), for: EditDocumentTests.photo.id)
        func sync() async throws { for store in stores + stores { try await store.sync(with: server) } }
        try await sync()
        return (try stores.map { EditDocumentTests.Device(store: $0, document: try $0.document(for: EditDocumentTests.photo.id)) }, sync)
    }
}
