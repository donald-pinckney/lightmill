import Foundation
import LightmillCore
import LightmillGPU
import XCTest

/// Makes the same engine calls the iOS app makes (App/Model, App/Engine, App/Views), with a
/// plain import, so it fails to compile if the app relies on anything that isn't public.
/// The app itself can only be built with Xcode.
final class AppAPITests: XCTestCase {
    func testEditSessionCalls() throws {
        var document = EditDocument(isRaw: true)
        var exposure = document.graph.settings(ExposureModule.self)
        exposure.exposure = 1
        document.change(NodeID(.exposure)) { $0.update(exposure) }
        document.change(NodeID(.exposure)) { $0.setEnabled(false, NodeID(.exposure)) }
        document.change { $0.setEnabled(true, NodeID(.toneEqualizer)) }
        XCTAssertTrue(document.graph.isEnabled(NodeID(.toneEqualizer)))
        document.undo()
        XCTAssertTrue(document.canRedo)
        document.redo()
        XCTAssertTrue(document.graph.differs(NodeID(.exposure), from: document.start))
        let command = EditCommand.reset(control: "exposure.exposure")
        document.change(command.node(in: nil)) { [start = document.start] in $0.apply(command, start: start, context: RenderContext()) }
        document.reset([NodeID(.exposure), NodeID(.crop)])
        document.paste(.defaults(isRaw: true))
        document.resetAll()
        XCTAssertTrue(document.canUndo)
        XCTAssertTrue(document.graph.changedControls(from: document.start, context: RenderContext()).isEmpty)
    }

    /// Every engine call that masks take (App/Shared/Editor/MaskTool and MasksPanel, macOS/MacMasks).
    func testMaskCalls() throws {
        var document = EditDocument(isRaw: true), pages = InspectorPages(page: .masks)
        let photo = PhotoOnScreen(PointMap(document.graph, width: 300, height: 200, context: RenderContext()), Viewport(), in: [300, 200])
        pages.draw(.radialGradient)
        var drag = MaskDrag(drawing: try XCTUnwrap(pages.drawing), at: [100, 100], on: photo)
        let shape = try XCTUnwrap(drag.shape(at: [150, 100], on: photo))
        document.change(drag.mask) { shape.write(to: drag.mask, in: &$0) }
        document.endStep()
        pages.use(document.graph.masks)
        pages.drew(drag.mask)
        let control = try XCTUnwrap(pages.allControls.first), command = EditCommand.resetModule(tool: control.tool)
        document.change(control.node) { control.set(1, in: &$0, context: RenderContext()) }
        XCTAssertTrue(document.graph.hasMask(of: control.node) && document.graph.hasSwitch(pages.node(control.tool)) && pages.shows(control.tool))
        document.change(command.node(in: pages.mask)) { [start = document.start] in $0.apply(command, in: pages.mask, start: start, context: RenderContext()) }
        document.cancelStep()
        let outline = MaskOutline(shape, on: photo), knob = try XCTUnwrap(outline.knobs.first)
        XCTAssertEqual(outline.handle(at: knob.point), knob.handle)
        XCTAssertTrue(outline.lines.contains { $0.handle == .edge && !$0.points.isEmpty })
        // By touch.
        let placed = MaskShape(placing: .radialGradient, on: photo), fingers: [SIMD2<Double>] = [[130, 100], [170, 100]], apart: [SIMD2<Double>] = [[120, 100], [180, 100]]
        var pinch = try XCTUnwrap(MaskDrag(fingers, of: drag.mask, shape: placed, on: photo, for: .finger))
        XCTAssertNil(pinch.handle)
        XCTAssertNotEqual(pinch.shape(at: apart, on: photo), placed)
        XCTAssertTrue(pages.tools.shows(.exposure, in: drag.mask))
        pages.toggleOverlay()
        XCTAssertTrue(pages.keepsOverlay)
        XCTAssertEqual(pages.escape(isDragging: false, hasActiveControl: false), .overlay)
    }

    /// Every engine call the organisation screens make (App/Shared/Model/Library+Organisation,
    /// LibraryScope, Organisation/*, iOS/LibraryView, macOS/MacRootView).
    func testOrganisationCalls() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-org-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LightmillStore(path: dir.appendingPathComponent("s.db").path, device: "app")
        let a = PhotoInfo(key: PhotoKey(contentHash: "a"), filename: "A.RAF", captureTime: Date())
        let b = PhotoInfo(key: PhotoKey(contentHash: "b"), filename: "A.JPG", captureTime: Date())
        try store.addPhoto(a); try store.addPhoto(b)
        _ = try store.finishImport([a.id, b.id], sourceFolder: "/x/Shoot")
        let ids = [a.id, b.id]

        // Library refresh
        let albums: [Album] = try store.albums()
        let shoots: [Shoot] = try store.shoots()
        let keywords: [Keyword] = try store.allKeywords()
        let counts: [String: Int] = try store.keywordPhotoCounts()
        let names: [Int: String] = try store.colorLabelNames()
        _ = (albums, shoots.map { ($0.id, $0.name, $0.photoCount) }, keywords.map { ($0.id, $0.name, $0.parentID) }, counts, names)
        _ = try store.count(matching: PhotoQuery(all: [.trashed(true)]))
        let undoName: String? = store.undoActionName, redoName: String? = store.redoActionName
        _ = (undoName, redoName)

        // Queries, search, scopes
        var q = PhotoQuery(all: [.rejected(false)], sort: .albumOrder)
        q.all += [.text("a"), .unmarked, .colorLabel(1), .rating(min: 1, max: 5), .stack("s"), .shoot("s"), .keyword("k")]
        let results: [PhotoSummary] = try store.photos(matching: q, collapseStacks: true)
        _ = results.map { ($0.stackSize, $0.stackID, $0.shootID) }
        let suggestions: [PhotoFilter] = try store.filterSuggestions(for: "a")
        let d: FilterDescription = store.describe(suggestions.first ?? .unmarked)
        _ = (d.title, d.symbol, LightmillStore.colorNames, LightmillStore.captureCalendar.timeZone)
        _ = DateGrouping.group(results, by: .day, calendar: LightmillStore.captureCalendar).map { ($0.start, $0.photoIDs) }
        _ = LightmillStore.normalizedKeywordName("A")

        // Marks and undo
        try store.setRating(3, for: ids)
        try store.setRejected(false, for: ids)
        try store.setColorLabel(2, true, for: ids)
        try store.undoable("Rate") { try store.setRating(2, for: ids) }
        _ = try store.undo(); _ = try store.redo()
        _ = try store.toggle(.colorLabel(1), on: ids)

        // Albums
        let folder = try store.createAlbum("F", kind: .folder, in: nil, query: nil)
        let album = try store.createAlbum("A", kind: .album, in: folder, query: nil)
        let smart = try store.createAlbum("S", kind: .smart, in: nil, query: PhotoQuery(all: [.unmarked]))
        try store.renameAlbum(album, to: "B")
        try store.moveAlbum(album, into: nil)
        try store.addPhotos(ids, toAlbum: album)
        try store.movePhotos([b.id], inAlbum: album, before: a.id)
        try store.setCover(a.id, forAlbum: album)
        _ = try store.photoIDs(inAlbum: album)
        try store.removePhotos([a.id], fromAlbum: album)
        try store.setQuery(PhotoQuery(), forSmartAlbum: smart)
        if let x = try store.album(smart) { _ = (x.id, x.kind, x.name, x.parentID, x.query) }
        try store.deleteAlbum(folder)

        // Keywords
        let k = try store.addKeyword(path: ["P", "Q"], to: ids)
        let k2 = try store.ensureKeyword(path: ["R"])
        try store.addKeyword(k2, to: ids)
        try store.removeKeyword(k2, from: ids)
        _ = try store.keywordPath(k).map(\.name)
        _ = try store.keywords(for: a.id)
        _ = try store.suggestKeywords("p").map { $0.map(\.id) }
        _ = try store.photoIDs(withKeyword: k)
        try store.renameKeyword(k, to: "Q2")
        try store.moveKeyword(k2, under: k)
        try store.mergeKeyword(k2, into: k)
        try store.deleteKeyword(k)

        // Stacks, shoots, labels, trash
        let st = try store.stack(ids)
        try store.setStackCover(b.id)
        try store.removeFromStack([a.id])
        try store.stack(ids, cover: nil)
        try store.unstack(st)
        if let shoot = shoots.first { try store.renameShoot(shoot.id, to: "N") }
        try store.setColorLabelName(0, "Print")
        _ = store.colorLabelTitle(0)
        try store.trash([a.id])
        try store.restore([a.id])
        try store.withoutUndo { try store.removePhoto(b.id) }
        _ = try store.emptyTrash(olderThan: 0)
        _ = try store.emptyTrash()

        // Culling
        let session = try CullSession(store: store, query: .unmarked)
        _ = (session.queue, session.current, session.remaining, session.kept, session.rejected, session.canUndo, session.isFinished)
        _ = session.upcoming(3)
        try session.decide(.rate(2))
        try session.decide(.keep)
        _ = try session.undo()
        let tools: [ApplyTool] = [.keyword("k"), .colorLabel(0), .rating(1), .album("a"), .reject]
        _ = tools
    }

    func testPanelKeyPaths() {
        // Every key path the tool panels bind to must be public and writable.
        let exposure: [WritableKeyPath<ExposureModule, Float>] = [\.exposure, \.black]
        let compensate: WritableKeyPath<ExposureModule, Bool> = \.compensateExposureBias
        let sigmoid: [WritableKeyPath<SigmoidModule, Float>] = [\.contrast, \.skew, \.huePreservation]
        let teqGains: WritableKeyPath<ToneEqualizerModule, [Float]> = \.gains
        let teq: [WritableKeyPath<ToneEqualizerModule, Float>] = [\.blending, \.feathering, \.exposureBoost, \.contrastBoost]
        let wheel: WritableKeyPath<ColorBalanceRGBModule, ColorBalanceRGBModule.Wheel> = \.shadows
        let cb: [WritableKeyPath<ColorBalanceRGBModule, Float>] = [
            \.vibrance, \.chroma.global, \.saturation.global, \.contrast, \.hueAngle,
            \.shadows.luminance, \.midtones.luminance, \.highlights.luminance,
            \.saturation.shadows, \.saturation.highlights, wheel.appending(path: \.hue), wheel.appending(path: \.chroma),
        ]
        let crop: [WritableKeyPath<CropModule, Float>] = [\.left, \.right, \.top, \.bottom]
        XCTAssertEqual(exposure.count + sigmoid.count + teq.count + cb.count + crop.count, 25)
        _ = (compensate, teqGains)

        var cal = ColorCalibrationModule()
        cal.illuminant = ColorCalibrationModule.Illuminant.blackBody.rawValue
        cal.illuminant = ColorCalibrationModule.Illuminant.daylight.rawValue
        cal.temperature = 3000
        _ = cal.illuminant == ColorCalibrationModule.Illuminant.asShot.rawValue
        _ = ColorCalibrationModule.whiteBalance(kelvin: 5000)

        let flip = FlipModule()
        _ = flip.rotatedClockwise(fileOrientation: 6).rotatedCounterClockwise(fileOrientation: 6)
            .flippedHorizontally(fileOrientation: 6)
        _ = FlipModule.orientation(exif: 6)
        _ = (ExposureModule.displayName, ExposureModule.operation)
    }

    func testRenderingCalls() throws {
        var ctx = RenderContext(exposureBias: -0.3, fileOrientation: FlipModule.orientation(exif: 1))
        ctx.asShotIlluminant = Chromaticity.planckian(kelvin: 3200)
        ctx.asShotIlluminant = Chromaticity.daylight(kelvin: 5200)
        ctx.scale = 0.5
        let image = ImageBuffer(width: 8, height: 8, pixels: [Float](repeating: 0.2, count: 8 * 8 * 4))
        let graph = EditGraph.defaults(isRaw: true)
        let gpu = GPUBackends.makeDefault().map(GPURenderer.init(backend:))
        let result = try gpu?.render(image, graph: graph, context: ctx) ?? Pipeline.render(image, graph: graph, context: ctx)
        _ = OutputEncoder.rgba8(result.image, space: .displayP3)
        _ = PNGWriter.encode(result.image, space: .displayP3, sixteenBit: true)
        for note in result.notes {
            _ = note.kind == .moduleMissing || note.kind == .unreadable
            _ = note.description
        }
    }

    func testStoreCalls() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-app-api-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LightmillStore(path: dir.appendingPathComponent("lightmill.db").path, device: "test")
        let file = dir.appendingPathComponent("a.raf")
        try Data(repeating: 1, count: 1000).write(to: file)
        let info = PhotoInfo(key: try PhotoKey.forFile(at: file, version: 0), filename: "a.raf", captureTime: Date(),
                             width: 10, height: 10, exposureBias: 0, orientation: 0)
        try store.addPhoto(info)
        try store.addOriginal(.device(id: store.deviceID, locator: Data()), for: info.id)
        try store.registerDevice(name: "Test", platform: "linux")
        XCTAssertFalse(try store.hasEdit(info.id))
        try store.save(EditDocument(isRaw: true), for: info.id)
        XCTAssertEqual(try store.document(for: info.id).graph, try store.graph(for: info.id))
        try store.setRating(3, for: info.id)
        try store.setRejected(false, for: info.id)
        try store.setColorLabels([1], for: info.id)
        try store.addKeyword(path: ["x"], to: [info.id])
        for s in try store.photos() { _ = (s.id, s.info.filename, s.rating, s.rejected, s.colorLabels, s.addedTime) }
        for o in try store.originals(for: info.id) {
            switch o {
            case .device(let id, let locator): _ = (id, locator)
            case .provider(let name, let path): _ = (name, path)
            case .cloud(let key): _ = key
            }
        }
        let job = try store.requestExport(of: info.id, settings: Data())
        _ = (job, try store.exportJobsRunnableHere(), try store.exportJobs(status: .requested))
        for j in try store.exportJobsRunnableHere() {
            _ = (j.id, j.photoID, j.settings)
            try store.claim(j)
            try store.complete(j, result: "x.jpg")
            try store.fail(j, reason: "no")
        }
        for s in try store.photos() {
            _ = (s.info.key.version, s.info.maker, s.info.model, s.info.lens, s.info.captureTime, s.info.filename)
        }
        _ = PhotoInfo(key: PhotoKey(contentHash: "0", version: 0), filename: "x", captureTime: nil, maker: nil, model: nil,
                      lens: nil, width: 1, height: 1, exposureBias: nil, orientation: FlipModule.orientation(exif: 1))
        try store.removePhoto(info.id)
        _ = try store.deviceName(store.deviceID)
        _ = store.pendingChangeCount
        _ = try await store.sync(with: InMemorySyncServer())
        _ = try DarktableTransfer.sidecar(for: info.id, in: store)
        _ = DarktableTransfer.sidecarName(for: file, version: 0)
    }

    func testDarktableCalls() throws {
        // Signatures only: the behaviour is covered in LightmillCoreTests.
        let open: (String) throws -> DarktableLibrary = { try DarktableLibrary(path: $0, readOnly: true) }
        let use: (DarktableLibrary, LightmillStore, URL) throws -> Void = { lib, store, folder in
            let result = try DarktableTransfer.importLibrary(lib, into: store, locate: { folder.appendingPathComponent($0.filename) },
                                                             locator: { Data($0.path.utf8) })
            _ = (result.added.count, result.missing.count, result.alreadyPresent.count)
        }
        _ = (open, use)
    }
}
