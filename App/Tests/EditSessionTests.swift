import LightmillCore
import LightmillTestSupport
import XCTest

/// Editing one photo: opening it, what's shown, saving, and Undo.
final class EditSessionTests: AppTestCase {
    // MARK: Opening

    func testOpening() async throws {
        for kind in Kind.allCases {
            for source in Source.allCases {
                let photo = try await addPhoto(kind), what = "\(kind), \(source)"
                try keep(source, of: photo)
                let session = EditSession(photo: photo, library: library)
                XCTAssertTrue(session.isLoading, what)
                await session.load()
                XCTAssertFalse(session.isLoading, what)
                XCTAssertNil(session.error, what)
                XCTAssertEqual(session.unavailable != nil, source == .neither, what)
                XCTAssertEqual(session.proxyOf != nil, source == .proxy, what)
                if source == .neither {
                    XCTAssertNil(session.sourceSize, what)
                    XCTAssertFalse(session.hasPreview, what)
                } else {
                    try await until("it's shown") { session.hasPreview && session.hasOriginal }
                    XCTAssertTrue(try isPortrait(session), what)
                    XCTAssertTrue(try isPortrait(session, .before), what)
                    XCTAssertEqual(session.sourceSize?.width, source == .proxy ? 512 : kind == .raw ? 900 : 1500, what)
                    XCTAssertEqual(session.isSceneReferred, kind == .raw, what)
                    XCTAssertEqual(session.shownOrientation, session.context.fileOrientation, what)
                }
                session.close()
            }
        }
    }

    /// With a proxy, there's a picture to edit before the file has been read.
    func testTheProxyIsShownWhileTheOriginalIsRead() async throws {
        let photo = try await addPhoto(.raw), session = EditSession(photo: photo, library: library)
        let hold = HeldDecodes()
        let loading = Task { await session.load() }
        try await until("the proxy is shown") { session.hasPreview && !session.isLoading }
        XCTAssertEqual(session.sourceSize?.width, 512)
        XCTAssertNil(session.proxyOf)
        let exposure = try control("exposure.exposure")
        session.set(exposure, 2)
        hold.release()
        await loading.value
        XCTAssertEqual(session.sourceSize?.width, 900)
        XCTAssertEqual(session.value(exposure), 2)
        session.close()
    }

    // MARK: Turning

    /// #117: the before view is turned as the photo is.
    func testTheBeforeViewTurnsWithThePhoto() async throws {
        let session = try await open(addPhoto())
        for turn in [Turn.left, .right, .right] {
            let wasPortrait = try isPortrait(session, .before)
            session.turn(turn)
            try await until("both are turned") { try isPortrait(session, .before) != wasPortrait && isPortrait(session) != wasPortrait }
        }
        session.undo()
        try await until("both are turned back") { try isPortrait(session, .before) && isPortrait(session) }
        session.close()
    }

    /// #150: turning a cropped photo changes two tools, and is one step for Undo.
    func testOneUndoForTurningACroppedPhoto() async throws {
        let session = try await open(addPhoto())
        session.setCrop(CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4))
        let cropped = session.graph
        for turn in [Turn.left, .right, .flip] {
            session.turn(turn)
            let turned = session.graph
            XCTAssertNotEqual(session.cropRect, CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4))
            session.undo()
            XCTAssertEqual(session.graph, cropped, "\(turn)")
            session.redo()
            XCTAssertEqual(session.graph, turned, "\(turn)")
            session.undo()
        }
        session.close()
    }

    /// #178: turned, flipped or straightened before the photo was read is the same as after, also
    /// when it's closed before that, and when the library has the file's orientation wrong.
    func testTurningBeforeThePhotoIsRead() async throws {
        let changes: [(String, (EditSession) -> Void)] = [
            ("left", { $0.turn(.left) }), ("flip", { $0.turn(.flip) }), ("left twice", { $0.turn(.left); $0.turn(.left) }),
            ("straighten", { $0.straighten(vertical: 0.2) }),
        ]
        for source in [Source.original, .originalAndProxy, .proxy] {
            let photo = try await addPhoto()
            try keep(source, of: photo)
            for (name, change) in changes {
                let late = try await open(photo)
                change(late)
                let want = late.graph
                late.resetAll()
                late.close()
                XCTAssertNotEqual(want, late.graph)

                for closed in [false, true] {
                    let what = "\(name), \(source), closed: \(closed)"
                    var asLibraryHasIt = photo
                    asLibraryHasIt.info.orientation = closed ? 0 : 3
                    let early = EditSession(photo: asLibraryHasIt, library: library)
                    change(early)
                    let loading = Task { await early.load() }
                    if closed { early.close(); loading.cancel() }
                    await loading.value
                    if closed {
                        try await until("it's saved: \(what)") { library.edit(for: photo.id) != early.start }
                        assertTurned(library.edit(for: photo.id), want, what)
                    }
                    assertTurned(early.graph, want, what)
                    early.resetAll()
                    early.close()
                }
            }
        }
    }

    /// The crop that straightening chooses depends a little on the picture's size: a proxy's is
    /// a rounded one.
    private func assertTurned(_ graph: EditGraph, _ want: EditGraph, _ what: String, line: UInt = #line) {
        XCTAssertEqual(graph.settings(FlipModule.self), want.settings(FlipModule.self), what, line: line)
        var a = graph.settings(RotatePerspectiveModule.self)
        let b = want.settings(RotatePerspectiveModule.self)
        for crop in [\RotatePerspectiveModule.cropLeft, \.cropRight, \.cropTop, \.cropBottom] {
            XCTAssertEqual(a[keyPath: crop], b[keyPath: crop], accuracy: 0.003, what, line: line)
            a[keyPath: crop] = b[keyPath: crop]
        }
        XCTAssertEqual(a, b, what, line: line)
    }

    // MARK: Saving

    func testAnEditIsSavedAfterAPause() async throws {
        let photo = try await addPhoto(.raw), session = try await open(photo), exposure = try control("exposure.exposure")
        session.set(exposure, 1)
        session.set(exposure, 1.5)
        XCTAssertNotEqual(library.edit(for: photo.id), session.graph, "it's saved once the slider rests")
        try await until("it's saved") { library.edit(for: photo.id) == session.graph }
        XCTAssertEqual(session.value(exposure), 1.5)
        session.close()
    }

    /// Closed right after a change, it's all there at the next launch, with its undo steps.
    func testAnEditIsSavedWhenThePhotoIsClosed() async throws {
        let photo = try await addPhoto(.raw), exposure = try control("exposure.exposure")
        var edited: EditGraph?
        do {
            let session = try await open(photo)
            session.set(exposure, 1.5)
            session.turn(.left)
            session.close()
            edited = session.graph
        }
        try await reopenLibrary()
        let session = try await open(try XCTUnwrap(library.photo(photo.id)))
        XCTAssertEqual(session.graph, edited)
        session.undo()
        XCTAssertEqual(session.value(exposure), 1.5)
        XCTAssertFalse(session.isChanged(.orientation))
        session.undo()
        XCTAssertEqual(session.graph, session.start)
        XCTAssertFalse(session.canUndo)
        session.redo(); session.redo()
        XCTAssertEqual(session.graph, edited)
        session.close()
    }

    /// #154: what isn't saved yet stays when another device's change arrives, and both are saved.
    func testAnUnsavedEditStaysWhenAnotherDevicesChangeArrives() async throws {
        let photo = try await addPhoto(.raw), session = try await open(photo), exposure = try control("exposure.exposure")
        let server = InMemorySyncServer(), other = try await otherDevice(server)
        for (opacity, isShown) in [(0.5, true), (0.25, false)] as [(Float, Bool)] {
            var theirs = try other.document(for: photo.id)
            theirs.change { $0.nodes[NodeID(.sharpening)]!.opacity = opacity }
            try other.save(theirs, for: photo.id)
            _ = try await other.sync(with: server)

            session.set(exposure, 1 + opacity)
            _ = try await library.store.sync(with: server)
            // The editor takes them in when the library says so. Saving does by itself.
            if isShown {
                session.reloadFromStore()
                XCTAssertEqual(session.value(exposure), 1.5)
                XCTAssertEqual(session.graph.nodes[NodeID(.sharpening)]?.opacity, opacity)
                XCTAssertTrue(session.canUndo)
            }
            session.saveNow()
            for graph in [session.graph, library.edit(for: photo.id)] {
                XCTAssertEqual(graph.settings(ExposureModule.self).exposure, 1 + opacity)
                XCTAssertEqual(graph.nodes[NodeID(.sharpening)]?.opacity, opacity)
            }
            _ = try await library.store.sync(with: server)
            _ = try await other.sync(with: server)
            XCTAssertEqual(try other.graph(for: photo.id), session.graph)
        }
        session.close()
    }

    /// A library from a newer Lightmill can be looked at, and isn't changed.
    func testALibraryFromANewerVersionIsntChanged() async throws {
        let photo = try await addPhoto(.raw)
        try await reopenLibrary { try execute("PRAGMA user_version = 1000") }
        XCTAssertTrue(library.isReadOnly)
        let file = try Data(contentsOf: database)
        try await checkNothingChanges(photo.id)
        XCTAssertEqual(try Data(contentsOf: database), file)
    }

    /// And so is one edit, in a library that can be changed otherwise.
    func testAnEditFromANewerVersionIsntChanged() async throws {
        let photo = try await addPhoto(.raw)
        try await reopenLibrary { try execute("UPDATE edits SET graph_version = 1000") }
        XCTAssertFalse(library.isReadOnly)
        try await checkNothingChanges(photo.id)
    }

    private func checkNothingChanges(_ id: String) async throws {
        let before = library.edit(for: id), session = try await open(try XCTUnwrap(library.photo(id)))
        session.set(try control("exposure.exposure"), 2)
        session.turn(.left)
        session.straighten(rotation: 3)
        session.paste(TestGraphs.graph([TestGraphs.bright]))
        session.resetAll()
        session.undo()
        session.saveNow()
        session.close()
        XCTAssertEqual(session.graph, before)
        XCTAssertFalse(session.canUndo)
        XCTAssertEqual(library.edit(for: id), before)
    }

    // MARK: Undo, and what's shown

    func testUndoAcrossADragAPasteAndResetAll() async throws {
        let session = try await open(addPhoto(.raw)), exposure = try control("exposure.exposure")
        /// What the panels and both pictures show.
        func check(_ what: String, exposure value: Float, crop: Bool, portrait: Bool, line: UInt = #line) async throws {
            XCTAssertEqual(session.value(exposure), value, accuracy: 1e-5, what, line: line)
            XCTAssertEqual(session.isEnabled(.crop), crop, what, line: line)
            XCTAssertEqual(session.isChanged(.exposure), value != session.startValue(exposure), what, line: line)
            XCTAssertEqual(session.isCropTabChanged, crop || !portrait, what, line: line)
            XCTAssertEqual(session.changedControls().contains { $0.id == exposure.id }, value != session.startValue(exposure), what, line: line)
            // The crop is square; the before view isn't cropped.
            try await until("the pictures are of it: \(what)", {
                guard let after = session.surface?.imageSize(.edited) else { return false }
                return try isPortrait(session, .before) == portrait && (abs(after.x - after.y) < 3) == crop && (crop || (after.y > after.x) == portrait)
            }, line: line)
        }
        let start = session.startValue(exposure)
        XCTAssertFalse(session.canUndo)
        try await check("opened", exposure: start, crop: false, portrait: true)
        for i in 1...20 { session.set(exposure, start + Float(i) * 0.05) }
        try await check("dragged", exposure: start + 1, crop: false, portrait: true)
        session.turn(.left)
        try await check("turned", exposure: start + 1, crop: false, portrait: false)
        // Turned, it's 900 × 600.
        session.setCrop(CGRect(x: 0.2, y: 0.1, width: 0.4, height: 0.6))
        try await check("cropped", exposure: start + 1, crop: true, portrait: false)
        var other = TestGraphs.graph([TestGraphs.cropped])
        other.update({ var m = ExposureModule(); m.exposure = -1; return m }())
        session.paste(other)
        try await check("pasted", exposure: -1, crop: true, portrait: false)
        session.resetAll()
        XCTAssertEqual(session.graph, session.start)
        try await check("reset", exposure: start, crop: false, portrait: true)

        let steps: [(what: String, exposure: Float, crop: Bool, portrait: Bool)] = [
            ("reset", start, false, true), ("pasted", -1, true, false), ("cropped", start + 1, true, false),
            ("turned", start + 1, false, false), ("dragged", start + 1, false, true), ("opened", start, false, true),
        ]
        for step in steps.dropFirst() {
            session.undo()
            try await check("back to " + step.what, exposure: step.exposure, crop: step.crop, portrait: step.portrait)
        }
        XCTAssertFalse(session.canUndo)
        for step in steps.dropLast().reversed() {
            session.redo()
            try await check("again " + step.what, exposure: step.exposure, crop: step.crop, portrait: step.portrait)
        }
        XCTAssertFalse(session.canRedo)
        session.close()
    }

    // MARK: Masks

    /// Drawing a mask, each drag of a handle and each drag of its sliders is a step for Undo, the
    /// red overlay follows the mask, and the whole of it is saved.
    func testAMaskFromDrawingToDeleting() async throws {
        let photo = try await addPhoto(.raw), session = try await open(photo), view = SIMD2<Double>(600, 900)
        let pages = Pages(), tool = MaskTool(session, pages)
        tool.place(Viewport(), in: view)
        func overlay(_ isShown: Bool, _ what: String, line: UInt = #line) async throws {
            try await until("the overlay is right: \(what)", { (session.surface?.imageSize(.overlay) != nil) == isShown }, line: line)
        }
        var steps = [session.graph]
        func drag(_ from: SIMD2<Double>, _ to: SIMD2<Double>) {
            XCTAssertTrue(tool.press(at: [from]))
            for part in [0.3, 0.7, 1] { tool.drag(to: [from + (to - from) * part]) }
            tool.release()
            pages.pages.use(session.graph.masks)
            steps.append(session.graph)
        }
        pages.pages.draw(.radialGradient)
        drag([300, 450], [450, 450])
        let mask = try XCTUnwrap(pages.pages.mask)
        session.overlayMask = mask
        try await overlay(true, "drawn")
        for y in [500.0, 400] {
            let middle = try XCTUnwrap(tool.outline?.knobs.first { $0.handle == .center }).point
            drag(middle, [300, y])
            let moved = try XCTUnwrap(tool.outline?.knobs.first { $0.handle == .center }).point
            XCTAssertEqual(moved.y, y, accuracy: 0.1)
        }
        XCTAssertFalse(tool.press(at: [[10, 10]]), "that's the photo's")
        let exposure = try XCTUnwrap(EditControls.control("exposure.exposure", ofMask: mask)), whole = try control("exposure.exposure")
        let wholeBefore = session.value(whole)
        for value in [0.5, 1, 1.5] as [Float] { session.set(exposure, value) }
        session.endStep()
        XCTAssertEqual(session.value(exposure), 1.5)
        XCTAssertEqual(session.value(whole), wholeBefore)
        steps.append(session.graph)
        XCTAssertEqual(session.isInverted(mask), false)
        session.setInverted(true, mask)
        XCTAssertEqual(session.isInverted(mask), true)
        steps.append(session.graph)
        session.rename(mask, "Face")
        XCTAssertEqual(session.graph.masks.map(\.name), ["Face"])
        steps.append(session.graph)
        session.delete(mask)
        XCTAssertTrue(session.graph.masks.isEmpty)
        steps.append(session.graph)
        try await overlay(false, "deleted")

        for (i, step) in steps.enumerated().reversed().dropFirst() {
            session.undo()
            XCTAssertEqual(session.graph, step, "undone to step \(i)")
        }
        XCTAssertFalse(session.canUndo)
        for (i, step) in steps.enumerated().dropFirst().dropLast() {
            session.redo()
            XCTAssertEqual(session.graph, step, "redone to step \(i)")
        }
        try await overlay(true, "back")
        session.close()
        XCTAssertEqual(library.edit(for: photo.id), session.graph)
        XCTAssertEqual(library.edit(for: photo.id).masks.map(\.name), ["Face"])
    }

    /// The iPhone's +: in the middle of what's on screen, and the pages turn to it. Deleted during
    /// a drag, it stays deleted.
    func testAddingAMaskInTheMiddle() async throws {
        let session = try await open(addPhoto()), pages = Pages(), tool = MaskTool(session, pages)
        tool.place(Viewport(), in: [600, 900])
        for gradient in [ToolID.linearGradient, .radialGradient] {
            tool.add(gradient)
            let mask = try XCTUnwrap(pages.pages.mask), handle = gradient == .linearGradient ? MaskHandle.line : .center
            XCTAssertEqual(session.graph.masks.map(\.tool), [gradient])
            let middle = try XCTUnwrap(tool.outline?.knobs.first { $0.handle == handle }).point
            XCTAssertEqual(middle.x, 300, accuracy: 0.1)
            XCTAssertEqual(middle.y, 450, accuracy: 0.1)
            XCTAssertTrue(tool.press(at: [middle]))
            session.delete(mask)
            pages.pages.use(session.graph.masks)
            tool.drag(to: [[100, 100]])
            tool.release()
            XCTAssertTrue(session.graph.masks.isEmpty)
            session.undo()
            session.undo()
            XCTAssertEqual(session.graph, session.start)
            XCTAssertFalse(session.canUndo)
        }
        session.close()
    }

    private final class Pages: PagesHolder {
        var pages = InspectorPages(page: .masks)
    }

    /// Turned off and on, and its shape: a mask off has no overlay.
    func testAMaskThatIsOff() async throws {
        let session = try await open(addPhoto()), mask = NodeID.random(.linearGradient)
        let onScreen = PhotoOnScreen(try XCTUnwrap(session.pointMap), Viewport(), in: [600, 900])
        var drag = MaskDrag(drawing: .linearGradient, at: [300, 200], on: onScreen)
        session.setShape(try XCTUnwrap(drag.shape(at: [300, 600], on: onScreen)), of: mask)
        XCTAssertNil(session.isInverted(mask))
        session.overlayMask = mask
        for isOn in [true, false, true] {
            session.setEnabled(isOn, mask: mask)
            XCTAssertEqual(session.graph.masks.map(\.isEnabled), [isOn])
            try await until("the overlay is there only when the mask is on") { (session.surface?.imageSize(.overlay) != nil) == isOn }
        }
        session.close()
    }

    // MARK: Memory

    /// Zoomed in, a photo holds its whole original. Closed, all of it goes.
    func testAClosedPhotoIsLetGoOf() async throws {
        let photo = try await addPhoto()
        weak var gone: EditSession?
        weak var surface: PreviewSurface?
        do {
            let session = try await open(photo)
            (gone, surface) = (session, session.surface)
            session.requestDetail(.init(region: NormalizedRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), photoWidthOnScreen: 1000))
            try await until("the detail is shown") { session.surface?.imageSize(.detail) != nil }
            session.set(try control("exposure.exposure"), 1)
            session.close()
        }
        try await until("it's let go of") { gone == nil && surface == nil }
    }
}

/// Keeps the editor's decodes waiting, until released.
private final class HeldDecodes {
    private let gate = DispatchSemaphore(value: 0)
    /// As many as it runs at once.
    private static let lanes = 2

    init() {
        let gate = gate
        for _ in 0..<Self.lanes { Task { try await DecodeQueue.run(priority: .veryHigh) { gate.wait() } } }
    }
    func release() { for _ in 0..<Self.lanes { gate.signal() } }
}
