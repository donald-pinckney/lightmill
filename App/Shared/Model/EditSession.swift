import CoreGraphics
import Foundation
import Observation
import LightmillApple
import LightmillCore
#if canImport(UIKit)
import UIKit
#endif

/// Editing one photo: the history, the preview, undo and redo.
@MainActor @Observable
final class EditSession {
    let photoID: String
    let filename: String
    private let library: Library

    private(set) var history: EditHistory {
        // A line being drawn was drawn on the photo as it was.
        didSet { if levelling, history != oldValue { levelling = false } }
    }
    /// Where the preview lives on a Metal device: on the GPU, drawn straight to the screen
    /// by `MetalPreview`. Nil otherwise, when `preview` and `original` images are used.
    let surface: PreviewSurface?
    /// The surface has the edit (and the before view) to draw.
    private(set) var surfaceHasPreview = false
    private(set) var surfaceHasOriginal = false
    private(set) var preview: CGImage?
    private(set) var original: CGImage?
    private(set) var notes: [RenderNote] = []
    private(set) var isLoading = true
    /// Shown when this device has neither the original nor a proxy.
    private(set) var unavailable: String?
    /// Set when editing from the proxy because the original isn't on this device: where
    /// the original is, for the banner.
    private(set) var proxyOf: String?
    var error: String?

    /// The sharp preview: big enough for a full-screen iPad or a Mac window. Rendered
    /// once a change settles.
    static let previewEdge = 2560

    /// The live preview while a slider moves: about the size of the photo on screen, so
    /// each frame is a fraction of the work and keeps up with the finger.
    static var interactiveEdge: Int {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .phone ? 1440 : 2048
        #else
        2048
        #endif
    }

    /// How long after the last change the sharp preview is rendered.
    static let settleDelay: Duration = .milliseconds(200)

    enum Quality { case interactive, full }

    private var decoded: DecodedPhoto?
    /// `decoded`, downscaled to `interactiveEdge` (or `decoded` itself when it's small).
    private var interactive: DecodedPhoto?
    /// New whenever the decoded image changes, and for every session, so the GPU never
    /// reuses a stale one.
    private var sourceID = UUID()
    private var renderTask: Task<Void, Never>?
    private var settleTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    /// The next render to run when the current one finishes; the latest request wins.
    private var pendingRender: Quality?

    /// What the view is zoomed into, when that needs more detail than the preview has.
    struct DetailRequest: Equatable {
        /// The part of the finished photo to render, as fractions of it.
        var region: NormalizedRect
        /// How wide the whole finished photo is on screen at this zoom, in pixels.
        var photoWidthOnScreen: Double
    }

    /// What the view last asked for, and what's rendered for it (nothing while cropping).
    private var asked: DetailRequest?
    private var detailRequest: DetailRequest? { cropEditing ? nil : asked }
    /// What the detail on screen was rendered from, to skip rendering it again.
    private struct DetailKey: Equatable {
        var piece: PreviewSurface.Slots.Piece
        var history: EditHistory
    }
    private var lastDetail: DetailKey?
    /// What the last render of the whole photo was asked for, to skip asking again when a
    /// change doesn't show (the crop's frame moving).
    private struct Shown: Equatable {
        var steps: [HistoryItem]
        var order: ModuleOrder
        var lensProfiles: Int
    }
    private var lastShown: Shown?
    private var detailTask: Task<Void, Never>?
    private var pendingDetail = false
    /// The original at full resolution, loaded the first time the view zooms in past the
    /// preview, and held as half floats: a 24 MP raw takes about 145 MB (385 MB as floats).
    private var full: (image: CompactImage, context: RenderContext)?
    private var fullTask: Task<Void, Never>?
    private var originalURL: URL?
    /// A problem this camera's raws (or this mode of them) are known to have in this
    /// version (`CameraSupport`), for a quiet line under the photo.
    private(set) var knownProblem: KnownProblem?

    struct KnownProblem: Equatable {
        var note: String
        var issue: Int?
        var issueURL: URL? { issue.flatMap { URL(string: "https://github.com/donald-pinckney/lightmill/issues/\($0)") } }
    }

    init(photo: PhotoSummary, library: Library) {
        photoID = photo.id
        filename = photo.info.filename
        self.library = library
        history = library.edit(for: photo.id)
        surface = library.makePreviewSurface()
    }

    /// Whether there's an edited preview to show (on the surface or as an image).
    var hasPreview: Bool { surface == nil ? preview != nil : surfaceHasPreview }
    var hasOriginal: Bool { surface == nil ? original != nil : surfaceHasOriginal }

    var fileOrientation: Int32 { decoded?.context.fileOrientation ?? 0 }

    /// A raw (or other scene-referred) photo: the ones lens profiles are for.
    var isSceneReferred: Bool { decoded?.context.sceneReferred ?? true }

    /// The camera and lens, once the original is decoded (proxies don't carry them).
    var cameraInfo: CameraInfo? { decoded?.context.camera }

    /// What Lens Correction can say about this photo, for its panel.
    var lensStatus: String {
        let m = settings(LensModule.self)
        switch library.lensProfiles {
        case .downloading: return String(localized: "Downloading lens profiles from lensfun…")
        case .failed(let message) where LensProfiles.shared.database == nil: return message
        default: break
        }
        if history.pipe.contains(where: { $0.operation == LensModule.operation }) {
            if m.correction() == nil {
                return LensProfiles.shared.database == nil ? String(localized: "Lens profiles aren't downloaded yet") : String(localized: "No profile for \(m.lens)")
            }
            var parts = [m.lens]
            if m.focalLength > 0 { parts.append(String(localized: "\(Formats.number(m.focalLength, digits: 0)) mm", comment: "A focal length")) }
            if m.aperture > 0 { parts[parts.count - 1] += " " + String(localized: "f/\(Formats.number(m.aperture, digits: 1))", comment: "An aperture") }
            return parts.joined(separator: " · ")
        }
        guard let info = cameraInfo else { return String(localized: "Reading the photo…") }
        if let db = LensProfiles.shared.database, let decoded, LensModule(photo: decoded, database: db) == nil {
            return info.lens.isEmpty ? String(localized: "This photo doesn't say which lens took it") : String(localized: "No profile for \(info.lens)")
        }
        return info.lens.isEmpty ? String(localized: "Corrects the lens's distortion and shading") : info.lens
    }

    /// Turns Lens Correction on for this photo's lens, downloading the profiles first if
    /// this device hasn't got them.
    func correctLens() {
        Task {
            if history.pipe.contains(where: { $0.operation == LensModule.operation }) {
                setEnabled(true, operation: LensModule.operation)
                if await library.ensureLensProfiles() { render() }
                return
            }
            guard cameraInfo != nil, await library.ensureLensProfiles(), let db = LensProfiles.shared.database,
                  let decoded, let m = LensModule(photo: decoded, database: db) else { return }
            update(m)
        }
    }

    /// Turns one of Lens Correction's corrections (a bit of `LensModule.corrections`) on or
    /// off, and keeps the photo filling the frame.
    func setLensCorrection(_ bit: Int32, on: Bool) {
        var m = settings(LensModule.self)
        let corrections = on ? m.corrections | bit : m.corrections & ~bit
        if let decoded {
            m = m.correcting(corrections, width: decoded.fullWidth, height: decoded.fullHeight)
        } else {
            m.corrections = corrections
        }
        update(m)
    }

    /// The photo's orientation as shown (the Orientation module's, or the file's).
    var shownOrientation: Int32 {
        let o = settings(FlipModule.self).orientation
        return o == FlipModule.auto ? fileOrientation : o
    }

    /// The decoded photo's size, before orientation (for choosing a straightened crop).
    var sourceSize: (width: Int, height: Int)? { decoded.map { ($0.image.width, $0.image.height) } }

    /// Changes the straightening as seen on screen, and re-chooses its crop so the
    /// result is all photo.
    func straighten(rotation: Float? = nil, vertical: Float? = nil, horizontal: Float? = nil) {
        var m = settings(RotatePerspectiveModule.self)
        let o = shownOrientation
        let shown = m.displayed(orientation: o)
        m.setDisplayed(rotation: rotation ?? shown.rotation, vertical: vertical ?? shown.vertical,
                       horizontal: horizontal ?? shown.horizontal, orientation: o)
        if let size = sourceSize, m.cropMode != 0 { m = m.autoCropped(width: size.width, height: size.height) }
        update(m)
    }

    func load() async {
        // An edit that corrects its lens needs lensfun's profiles: fetch them if this
        // device hasn't yet, and redraw when they arrive.
        if library.editsNeedLensProfiles(history), LensProfiles.shared.database == nil {
            Task { if await library.ensureLensProfiles() { render() } }
        }
        do {
            let decoded: DecodedPhoto
            if let url = library.originalURL(for: photoID) {
                originalURL = url
                if PhotoInfo.isRaw(filename: filename) {
                    knownProblem = await Task.detached {
                        (try? Platform.withAccess(to: url) { RawSupport.knownProblem($0) }).map { KnownProblem(note: $0.note, issue: $0.issue) }
                    }.value
                }
                // Show the proxy at once while the original decodes (a raw takes a
                // second or two); editing works on it in the meantime.
                let proxies = library.proxies, id = photoID
                if let proxy = await Task.detached(operation: { proxies.proxy(id) }).value {
                    await use(DecodedPhoto(proxy: proxy))
                    isLoading = false
                    request(.full)
                }
                let edge = Self.previewEdge
                decoded = try await DecodeQueue.run(priority: .veryHigh) {
                    try Platform.withAccess(to: url) { try PhotoDecoding.decode($0, DecodeRequest(maxEdge: edge), with: .apple) }
                }
                // Photos imported before proxies existed get one now.
                if (try? library.store.proxy(Proxy.kind, for: photoID)) == nil {
                    library.queueProxy(for: photoID, bookmark: nil)
                }
            } else if let proxy = await library.proxy(for: photoID) {
                // Edits are resolution-independent, so editing the proxy edits the photo.
                decoded = DecodedPhoto(proxy: proxy)
                proxyOf = library.originalDescription(for: photoID)
            } else {
                unavailable = library.originalDescription(for: photoID)
                isLoading = false
                return
            }
            await use(decoded)
            isLoading = false
            request(.full)
            await renderBefore()
        } catch {
            self.error = error.localizedDescription
            Log.editor.error("\(String(describing: error), privacy: .public)")
            isLoading = false
        }
    }

    // MARK: Editing

    /// Current settings of a module (defaults if it isn't in the edit yet).
    func settings<M: DarktableModule>(_ type: M.Type, instance: Int32 = 0) -> M {
        history.settings(type, multiPriority: instance) ?? M()
    }

    func isEnabled(_ operation: String, instance: Int32 = 0) -> Bool {
        // Counts a converted tone mapper (an AgX edit from darktable) as Tone Mapping.
        history.isEnabled(ModuleInstanceID(operation: operation, multiPriority: instance))
    }

    /// Applies a change. Consecutive changes to the same module merge into one history
    /// item, so a slider drag is one undo step.
    func update<M: DarktableModule>(_ module: M, instance: Int32 = 0) {
        history.update(module, multiPriority: instance)
        changed()
    }

    func setEnabled(_ enabled: Bool, operation: String, instance: Int32 = 0) {
        let id = ModuleInstanceID(operation: operation, multiPriority: instance)
        if history.current(id) == nil, enabled, let type = ModuleRegistry.type(for: operation) {
            history.record(type.init().historyItem(multiPriority: instance))
        } else {
            history.setEnabled(enabled, for: id)
        }
        changed()
    }

    /// Puts a module back where this photo's develop started, as Reset All does: on a raw,
    /// its starting settings; on a JPEG or HEIC, or for a module the start doesn't use,
    /// default settings and switched off.
    func reset<M: DarktableModule>(_ type: M.Type, instance: Int32 = 0) {
        let before = history
        history.reset(ModuleInstanceID(operation: M.operation, multiPriority: instance), to: library.defaultEdit(for: photoID))
        if history != before { changed() }
    }

    /// The Crop tab's modules: orientation, straightening and perspective, and the crop.
    static let cropTabOperations = [FlipModule.operation, RotatePerspectiveModule.operation, CropModule.operation]

    /// Whether anything on the Crop tab differs from where the photo started (what its
    /// tab's dot shows, and when its Reset is offered).
    var isCropTabChanged: Bool { Self.cropTabOperations.contains(where: isChanged) }

    /// Puts rotation, flips, straightening, perspective and the crop back where the photo
    /// started.
    func resetCropTab() {
        let before = history
        let start = library.defaultEdit(for: photoID)
        for op in Self.cropTabOperations {
            history.reset(ModuleInstanceID(operation: op, multiPriority: 0), to: start)
        }
        if history != before { changed() }
    }

    var canUndo: Bool { history.end > 0 && !library.isReadOnly }
    var canRedo: Bool { history.end < history.items.count && !library.isReadOnly }

    // MARK: What's changed

    /// The develop this photo started from, for marking what's been changed since: what
    /// reset goes back to, and what the Edited view compares against.
    @ObservationIgnored private(set) lazy var start: EditHistory = library.defaultEdit(for: photoID)

    /// Whether a module differs from where this photo started (settings or on/off).
    func isChanged(_ operation: String) -> Bool {
        guard !isUnavailable(operation) else { return false }
        let id = ModuleInstanceID(operation: operation, multiPriority: 0)
        let a = history.current(id), b = start.current(id)
        let onA = a?.enabled ?? false, onB = b?.enabled ?? false
        if onA != onB { return true }
        return onA && a?.params != b?.params
    }

    // MARK: Cropping on the photo

    /// While cropping, the preview shows the whole photo (straightened, but not cropped),
    /// so the crop can be moved and widened; the crop is drawn over it.
    var cropEditing = false {
        didSet {
            guard cropEditing != oldValue else { return }
            if cropEditing, library.isReadOnly { cropEditing = false; return }
            if !cropEditing { levelling = false }
            render()
        }
    }

    /// While cropping: a line drawn on the photo levels it (`level(from:to:)`) instead of
    /// moving the crop.
    var levelling = false {
        didSet {
            guard levelling != oldValue else { return }
            if levelling { renderLevelImage() } else { levelImage = nil }
        }
    }

    /// The photo as shown while levelling, as an image, for the magnifier that helps put
    /// the line's ends exactly on an edge. (The preview itself is drawn on the GPU.)
    private(set) var levelImage: CGImage?

    private func renderLevelImage() {
        guard let source = decoded else { return }
        let history = shownHistory, renderer = library.renderer
        Task {
            let image = try? await renderer.renderImage(source, history: history).0
            if self.levelling, self.shownHistory == history { self.levelImage = image }
        }
    }

    /// Turns the photo so the line between two points (fractions of the photo as shown
    /// while cropping) is level, or upright if it's nearer vertical; then leaves levelling.
    func level(from a: CGPoint, to b: CGPoint) {
        levelling = false
        guard let size = shownSize else { return }
        let turn = RotatePerspectiveModule.levelling(dx: Double((b.x - a.x) * size.width), dy: Double((b.y - a.y) * size.height))
        let current = settings(RotatePerspectiveModule.self).displayed(orientation: shownOrientation).rotation
        straighten(rotation: min(max(current + turn, -45), 45))
    }

    /// The edit as the preview shows it: the edit itself, or without Crop while cropping.
    var shownHistory: EditHistory {
        guard cropEditing else { return history }
        var h = history
        h.setEnabled(false, for: ModuleInstanceID(operation: CropModule.operation, multiPriority: 0))
        return h
    }

    /// The size, in pixels of the decoded photo, of what the preview shows (after
    /// straightening, orientation and, unless cropping, the crop): for drawing over it.
    var shownSize: CGSize? {
        guard let d = decoded else { return nil }
        let s = RegionRender.outputSize(sourceWidth: d.image.width, sourceHeight: d.image.height, history: shownHistory, context: d.context)
        return CGSize(width: s.width, height: s.height)
    }

    #if DEBUG
    /// How wide what the preview shows is at the original's full size, in pixels
    /// (`DebugLaunch`'s zoom).
    var fullShownWidth: Double? {
        guard let d = decoded, let shown = shownSize else { return nil }
        return shown.width * Double(d.fullWidth) / Double(max(d.image.width, 1))
    }
    #endif

    /// The crop, as fractions of the uncropped photo (as shown).
    var cropRect: CGRect {
        let c = settings(CropModule.self)
        guard isEnabled(CropModule.operation) else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(x: CGFloat(c.left), y: CGFloat(c.top), width: CGFloat(c.right - c.left), height: CGFloat(c.bottom - c.top))
    }

    func setCrop(_ r: CGRect, ratio: CropAspect? = nil) {
        var c = settings(CropModule.self)
        c.left = Float(max(0, r.minX)); c.top = Float(max(0, r.minY))
        c.right = Float(min(1, r.maxX)); c.bottom = Float(min(1, r.maxY))
        if let ratio { (c.ratioNumerator, c.ratioDenominator) = ratio.darktable }
        update(c)
    }

    /// The crop's aspect ratio setting.
    var cropAspect: CropAspect { CropAspect(settings(CropModule.self)) }

    /// Chooses an aspect ratio: the largest crop of it around the current crop's centre.
    func setCropAspect(_ aspect: CropAspect) {
        guard let size = shownSize, size.width > 0, size.height > 0 else { return }
        let r = cropRect
        guard let ratio = aspect.ratio(imageAspect: size.width / size.height) else { setCrop(r, ratio: aspect); return }
        // In fractions of the photo, a crop of pixel aspect `ratio` has w / h = ratio · H / W.
        let k = ratio * size.height / size.width
        var w = r.width, h = w / k
        if h > r.height { h = r.height; w = h * k }
        // As large as fits in the photo around the centre.
        let cx = r.midX, cy = r.midY
        let grow = min(min(cx, 1 - cx) * 2 / w, min(cy, 1 - cy) * 2 / h)
        if grow > 1 { w *= grow; h *= grow }
        setCrop(CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h), ratio: aspect)
    }

    /// Quarter turns and flips carry the crop with the photo.
    func rotateLeft() {
        let r = cropRect, a = cropAspect
        update(settings(FlipModule.self).rotatedCounterClockwise(fileOrientation: fileOrientation))
        if r != Self.whole { setCrop(CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width), ratio: a.turned) }
    }

    func rotateRight() {
        let r = cropRect, a = cropAspect
        update(settings(FlipModule.self).rotatedClockwise(fileOrientation: fileOrientation))
        if r != Self.whole { setCrop(CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width), ratio: a.turned) }
    }

    func flipHorizontally() {
        let r = cropRect
        update(settings(FlipModule.self).flippedHorizontally(fileOrientation: fileOrientation))
        if r != Self.whole { setCrop(CGRect(x: 1 - r.maxX, y: r.minY, width: r.width, height: r.height)) }
    }

    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)

    // MARK: Controls and commands

    /// What the photo's decode says about it, for controls that start from the photo
    /// (white balance's As Shot).
    var context: RenderContext { decoded?.context ?? RenderContext() }

    /// A control's value now; exactly `startValue` when it's the same setting.
    func value(_ control: EditControl) -> Float {
        let value = control.value(in: history, context: context), start = startValue(control)
        return control.differs(value, start) ? value : start
    }

    /// Where a control started on this photo: what its slider shows change from, and what
    /// a double-click puts back. On a raw that's Lightmill's develop (+0.7 EV, Tone
    /// Mapping's smooth look), not each control's own default.
    func startValue(_ control: EditControl) -> Float { control.value(in: start, context: context) }

    /// The same for one field of a module's settings.
    func startValue<M: DarktableModule, V>(_ type: M.Type, _ keyPath: KeyPath<M, V>) -> V {
        (start.settings(type) ?? M())[keyPath: keyPath]
    }

    /// White balance starts from the light the camera recorded, which isn't known until the
    /// photo is read: a moment, usually. And a photo without color has none to change.
    private func canSet(_ control: String) -> Bool {
        if let control = EditControls.control(control), isUnavailable(control) { return false }
        return decoded != nil || !control.hasPrefix(ColorCalibrationModule.tool.rawValue + ".")
    }

    /// Whether a control, or a whole module, does nothing on this photo because the photo has
    /// no color.
    func isUnavailable(_ control: EditControl) -> Bool { context.isGray && control.needsColor }
    func isUnavailable(_ operation: String) -> Bool { EditControls.isUnavailable(operation, for: context) }

    /// Sets one control, as a slider does (a drag's changes merge into one undo step).
    func set(_ control: EditControl, _ value: Float) {
        guard canSet(control.id) else { return }
        var h = history
        control.set(value, in: &h, context: context)
        guard h != history else { return }
        history = h
        changed()
    }

    /// Puts one control back where the photo started.
    func reset(_ control: EditControl) { apply([.reset(control: control.id)]) }

    /// The controls that differ from where the photo started, in a group or anywhere.
    func changedControls(in group: ToolGroup? = nil) -> [EditControl] {
        history.changedControls(from: start, context: context, controls: group.map(EditControls.controls(in:)) ?? EditControls.all)
    }

    /// Runs what the command bar or a key asked for (controls and modules; the view runs
    /// actions and focus).
    func apply(_ commands: [EditCommand]) {
        let commands = commands.filter { if case .reset(let id) = $0 { canSet(id) } else { true } }
        var h = history
        h.apply(commands, start: start, context: context)
        guard h != history else { return }
        history = h
        changed()
    }

    /// Pastes a copied edit over this one (each module a step, so Undo takes it back).
    func paste(_ source: EditHistory) {
        let h = history.pasting(source)
        guard h != history else { return }
        history = h
        changed()
    }

    func undo() { guard canUndo else { return }; history.end -= 1; changed() }
    func redo() { guard canRedo else { return }; history.end += 1; changed() }

    /// Back to where this photo's develop started: Lightmill's develop for a raw, the photo
    /// as it is for a JPEG or HEIC.
    func resetAll() {
        history = library.defaultEdit(for: photoID)
        changed()
    }

    /// Picks up changes that arrived from other devices.
    func reloadFromStore() {
        let latest = library.edit(for: photoID)
        guard latest != history else { return }
        history = latest
        render()
    }

    /// Every edit ends here. In a library that can't be changed the edit goes back to
    /// what's stored, so nothing on screen looks as if it was saved.
    private func changed() {
        guard library.canChange() else {
            history = library.edit(for: photoID)
            return
        }
        render()
        scheduleSave()
    }

    // MARK: Rendering

    /// Makes `photo` the image being edited, with its smaller copy for live previews.
    private func use(_ photo: DecodedPhoto) async {
        let edge = Self.interactiveEdge
        let small = await Task.detached(priority: .userInitiated) { () -> DecodedPhoto in
            guard max(photo.image.width, photo.image.height) > edge else { return photo }
            let image = photo.image.resampled(maxEdge: edge)
            var context = photo.context
            context.scale = Float(image.width) / Float(max(photo.fullWidth, 1))
            return DecodedPhoto(image: image, context: context, fullWidth: photo.fullWidth, fullHeight: photo.fullHeight)
        }.value
        decoded = photo
        interactive = small
        sourceID = UUID()
        lastShown = nil
    }

    /// The "before" view: the photo's default develop (for a raw, not the raw data).
    private func renderBefore() async {
        guard let decoded else { return }
        var before = library.defaultEdit(for: photoID)
        before.update(history.settings(FlipModule.self) ?? FlipModule())
        do {
            if let surface {
                _ = try await library.renderer.renderToSurface(decoded, id: photoID, history: before, sourceKey: nil,
                                                               surface: surface, slot: .before)
                surfaceHasOriginal = true
            } else {
                original = try await library.renderer.renderImage(decoded, history: before).0
            }
        } catch {
            self.error = error.localizedDescription
            Log.editor.error("\(String(describing: error), privacy: .public)")
        }
    }

    /// Renders the preview after a change: the live, screen-size preview now, and the
    /// sharp one once changes stop for a moment. Zoomed in past the preview, the live
    /// render is the zoomed-in detail itself (it's screen-sized too), unless the photo's
    /// shape changed: then the whole photo comes first, and the detail once it's settled.
    func render() {
        guard decoded != nil else { return }
        let edit = shownHistory
        let now = Shown(steps: edit.pipe.filter { $0.enabled || $0.operation != CropModule.operation }, order: edit.order,
                        lensProfiles: LensProfiles.shared.revision)
        let zoomedIn = detailRequest != nil && full != nil && surface?.subject == shownSubject
        if !zoomedIn { dropDetail() }
        // Moving the crop's frame, or opening Geometry on a photo that isn't cropped: the
        // picture is the same.
        guard now != lastShown else { return renderDetail() }
        lastShown = now
        if zoomedIn { renderDetail() } else { request(.interactive) }
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.request(.full)
        }
    }

    /// Runs a render, or queues it behind the one running. Only the latest request waits,
    /// so a drag never builds up a backlog of stale frames.
    private func request(_ quality: Quality) {
        if renderTask != nil { pendingRender = quality; return }
        guard let source = quality == .full ? decoded : (interactive ?? decoded) else { return }
        // Same key while the same image is rendered, so it stays on the GPU between frames.
        let key = "\(sourceID)-\(quality == .full ? "full" : "live")"
        let history = self.shownHistory
        let renderer = library.renderer
        let surface = self.surface
        renderTask = Task {
            do {
                if let surface {
                    self.notes = try await renderer.renderToSurface(source, id: self.photoID, history: history, sourceKey: key,
                                                                    surface: surface, slot: .edited)
                    self.surfaceHasPreview = true
                    if quality == .full { self.renderDetail() }
                } else {
                    let (image, notes) = try await renderer.renderImage(source, history: history, sourceKey: key)
                    self.preview = image
                    self.notes = notes
                }
            } catch {
                self.error = error.localizedDescription
                self.lastShown = nil
                Log.editor.error("\(String(describing: error), privacy: .public)")
            }
            self.renderTask = nil
            if let next = self.pendingRender {
                self.pendingRender = nil
                self.request(next)
            }
        }
    }

    // MARK: True zoom

    /// Called by the view as it zooms and pans: the region it needs at screen resolution,
    /// or nil when the preview is sharp enough.
    func requestDetail(_ request: DetailRequest?) {
        guard request != asked else { return }
        asked = request
        if detailRequest == nil { dropDetail() } else { renderDetail() }
    }

    /// Takes the detail away, and any on its way (`PreviewSlots`).
    private func dropDetail() {
        lastDetail = nil
        surface?.want(nil)
    }

    /// What the preview shows, for matching a detail to it.
    private var shownSubject: PreviewSurface.Slots.Subject {
        PreviewSurface.Slots.Subject(photo: photoID, shape: RegionRender.shape(shownHistory, context: context))
    }

    /// Renders the requested region from the full-resolution original, decoding it first
    /// if needed. Like the preview, only the latest request waits behind a running render.
    private func renderDetail() {
        guard let surface, let request = detailRequest else { return }
        guard let full else { return loadFullResolution() }
        let piece = PreviewSurface.Slots.Piece(subject: shownSubject, region: request.region,
                                               photoWidthOnScreen: request.photoWidthOnScreen)
        surface.want(piece)
        let key = DetailKey(piece: piece, history: history)
        guard key != lastDetail else { return }
        if detailTask != nil { pendingDetail = true; return }

        let output = RegionRender.outputSize(sourceWidth: full.image.width, sourceHeight: full.image.height,
                                             history: history, context: full.context)
        let image = full.image, context = full.context
        // Output pixels per original pixel; at most 1 (beyond that the GPU magnifies).
        let scale = min(1, request.photoWidthOnScreen / Double(max(output.width, 1)))
        let renderer = library.renderer, original = "\(sourceID)-original"
        detailTask = Task {
            do {
                try await renderer.renderDetail(image, context: context, sourceID: original, history: key.history,
                                                piece: piece, scale: scale, surface: surface)
                if surface.wanted == piece { self.lastDetail = key }
            } catch {
                self.dropDetail()
                self.error = error.localizedDescription
                Log.editor.error("\(String(describing: error), privacy: .public)")
            }
            self.detailTask = nil
            if self.pendingDetail {
                self.pendingDetail = false
                self.renderDetail()
            }
        }
    }

    private func loadFullResolution() {
        guard full == nil, fullTask == nil, let url = originalURL else { return }
        fullTask = Task {
            // Converted as soon as it's decoded, so the float copy only lives briefly.
            let decoded = try? await DecodeQueue.run(priority: .high) { () -> (CompactImage, RenderContext) in
                let photo = try Platform.withAccess(to: url) { try PhotoDecoding.decode($0, with: .apple) }
                return (CompactImage(photo.image), photo.context)
            }
            self.full = decoded.map { (image: $0.0, context: $0.1) }
            self.fullTask = nil
            if decoded != nil { self.renderDetail() }
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let history = self.history
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            library.save(history, for: photoID)
        }
    }

    func saveNow() {
        guard !library.isReadOnly else { return }
        saveTask?.cancel()
        library.save(history, for: photoID)
    }
}
