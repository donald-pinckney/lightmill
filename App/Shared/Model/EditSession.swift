import CoreGraphics
import Foundation
import Observation
import LightmillApple
import LightmillCore
#if canImport(UIKit)
import UIKit
#endif

/// Editing one photo: its edit, the preview, undo and redo.
@MainActor @Observable
final class EditSession {
    let photoID: String
    let filename: String
    private let library: Library

    private var document: EditDocument {
        // A line being drawn was drawn on the photo as it was.
        didSet {
            guard document.graph != oldValue.graph else { return }
            if levelling { levelling = false }
            updateTools()
        }
    }
    var graph: EditGraph { document.graph }
    /// The tools and controls that can do something to this photo, as it's edited now: the
    /// panels show no others.
    private(set) var tools: UsableTools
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
        var graph: EditGraph
    }
    private var lastDetail: DetailKey?
    /// What the last render of the whole photo was asked for, to skip asking again when a
    /// change doesn't show (the crop's frame moving).
    private struct Shown: Equatable {
        var graph: EditGraph
        var lensProfiles: Int
    }
    private var lastShown: Shown?
    /// What the before view was last rendered from.
    private struct Before: Equatable {
        var graph: EditGraph
        var sourceID: UUID
    }
    private var lastBefore: Before?
    private var beforeTask: Task<Void, Never>?
    /// What the red overlay on screen was rendered from: the mask, and the photo's shape.
    private struct OverlayKey: Equatable {
        var mask: NodeID
        var node: Node?
        var subject: PreviewSurface.Slots.Subject
    }
    private var lastOverlay: OverlayKey?
    private var overlayTask: Task<Void, Never>?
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
        let document = library.document(for: photo.id)
        self.document = document
        tools = UsableTools(document.graph, photo: Self.unread)
        surface = library.makePreviewSurface()
    }

    /// Whether there's an edited preview to show (on the surface or as an image).
    var hasPreview: Bool { surface == nil ? preview != nil : surfaceHasPreview }
    var hasOriginal: Bool { surface == nil ? original != nil : surfaceHasOriginal }

    private var fileOrientation: Int32 { decoded?.context.fileOrientation ?? 0 }

    /// A raw (or other scene-referred) photo: the ones lens profiles are for.
    var isSceneReferred: Bool { decoded?.context.sceneReferred ?? true }

    /// The camera and lens, once the original is decoded (proxies don't carry them).
    var cameraInfo: CameraInfo? { decoded?.context.camera }

    /// Whether Lens Correction has been set up for this photo's lens, on or off.
    var hasLens: Bool { graph.nodes[NodeID(.lensCorrection)] != nil }

    /// What Lens Correction can say about this photo, for its panel.
    var lensStatus: String {
        let m = settings(LensModule.self)
        switch library.lensProfiles {
        case .downloading: return String(localized: "Downloading lens profiles from lensfun…")
        case .failed(let message) where LensProfiles.shared.database == nil: return message
        default: break
        }
        if hasLens {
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
            if hasLens {
                setEnabled(true, tool: .lensCorrection)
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

    /// Changes asked for before the photo was read that depend on which way up its file
    /// says it is. They're made once it's read, also if it was closed meanwhile.
    private var waiting: [(EditSession) -> Void] = []

    private func whenRead(_ change: @escaping (EditSession) -> Void) {
        if decoded == nil { waiting.append(change) } else { change(self) }
    }

    /// Changes the straightening as seen on screen, and re-chooses its crop so the
    /// result is all photo.
    func straighten(rotation: Float? = nil, vertical: Float? = nil, horizontal: Float? = nil) {
        whenRead { $0.straightenNow(rotation: rotation, vertical: vertical, horizontal: horizontal) }
    }

    private func straightenNow(rotation: Float?, vertical: Float?, horizontal: Float?) {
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
        if library.editsNeedLensProfiles(graph), LensProfiles.shared.database == nil {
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
            renderBefore()
        } catch {
            self.error = error.localizedDescription
            Log.editor.error("\(String(describing: error), privacy: .public)")
            isLoading = false
        }
    }

    // MARK: Editing

    /// Current settings of a tool (defaults if it isn't in the edit yet).
    func settings<T: Tool>(_ type: T.Type) -> T { graph.settings(type) }

    func isEnabled(_ tool: ToolID) -> Bool { graph.isEnabled(NodeID(tool)) }

    /// False in a library that's only looked at, and for an edit from a newer Lightmill.
    var canEdit: Bool { !library.isReadOnly && !graph.isNewer }

    /// Applies a change. Consecutive changes to the same tool are one step for Undo, so a
    /// slider drag is.
    func update<T: Tool>(_ tool: T) { change(NodeID(T.tool)) { $0.update(tool) } }

    /// A drag has begun, or ended: it's a step of its own for Undo.
    func endStep() { document.endStep() }

    func setEnabled(_ enabled: Bool, tool: ToolID) { change(NodeID(tool)) { $0.setEnabled(enabled, NodeID(tool)) } }

    private func change(_ node: NodeID? = nil, _ change: (inout EditGraph) -> Void) {
        edit { $0.change(node, change) }
    }

    /// Escape in the middle of a drag: takes it back.
    func cancelStep() { edit { $0.cancelStep() } }

    /// Every edit goes through here. In a library that can't be changed it isn't made, so
    /// nothing on screen looks as if it was saved.
    private func edit(_ change: (inout EditDocument) -> Void) {
        var new = document
        change(&new)
        guard new.graph != graph, library.canChange() else { return }
        document = new
        render()
        scheduleSave()
    }

    /// Puts a tool back where this photo's develop started, as Reset All does: on a raw,
    /// its starting settings; on a JPEG or HEIC, or for a tool the start doesn't use,
    /// default settings and switched off.
    func reset<T: Tool>(_ type: T.Type) { edit { $0.reset([NodeID(T.tool)]) } }

    /// The Crop tab's tools: orientation, straightening and perspective, and the crop.
    static let cropTabTools: [ToolID] = [.orientation, .rotatePerspective, .crop]

    /// Whether anything on the Crop tab differs from where the photo started (what its
    /// tab's dot shows, and when its Reset is offered).
    var isCropTabChanged: Bool { Self.cropTabTools.contains(where: isChanged) }

    /// Puts rotation, flips, straightening, perspective and the crop back where the photo
    /// started.
    func resetCropTab() { edit { $0.reset(Self.cropTabTools.map(NodeID.init)) } }

    var canUndo: Bool { document.canUndo && !library.isReadOnly }
    var canRedo: Bool { document.canRedo && !library.isReadOnly }

    // MARK: What's changed

    /// The develop this photo started from, for marking what's been changed since: what
    /// reset goes back to, and what the Edited view compares against.
    var start: EditGraph { document.start }

    /// Whether a tool does something else to this photo than where it started.
    func isChanged(_ tool: ToolID) -> Bool { tools.isChanged(tool, in: graph, from: start) }

    // MARK: Masks

    /// Sets a mask's shape, as a handle is dragged; adds the mask if it's being drawn.
    func setShape(_ shape: MaskShape, of mask: NodeID) { change(mask) { shape.write(to: mask, in: &$0) } }

    func setEnabled(_ enabled: Bool, mask: NodeID) { change { $0.setEnabled(enabled, mask) } }

    /// Without a name it's called by its kind and number again.
    func rename(_ mask: NodeID, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        change { $0.nodes[mask]?.name = name.isEmpty ? nil : name }
    }

    func delete(_ mask: NodeID) { change { $0.delete(mask) } }

    /// Whether a radial mask is everything outside its ellipse. Nil for another kind.
    func isInverted(_ mask: NodeID) -> Bool? {
        if case .radial(let radial) = MaskShape(of: mask, in: graph) { radial.isInverted } else { nil }
    }

    func setInverted(_ inverted: Bool, _ mask: NodeID) {
        guard case .radial(var radial) = MaskShape(of: mask, in: graph) else { return }
        radial.isInverted = inverted
        change { $0.update(radial, of: mask) }
    }

    /// The mask whose red overlay is over the photo.
    var overlayMask: NodeID? {
        didSet { if overlayMask != oldValue { renderOverlay() } }
    }

    /// From the photo as decoded to what the preview shows, and back.
    var pointMap: PointMap? {
        decoded.map { PointMap(shownGraph, width: $0.image.width, height: $0.image.height, context: $0.context) }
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
        let graph = shownGraph, renderer = library.renderer
        Task {
            let image = try? await renderer.renderImage(source, graph: graph).0
            if self.levelling, self.shownGraph == graph { self.levelImage = image }
        }
    }

    /// Turns the photo so the line between two points (fractions of the photo as shown
    /// while cropping) is level, or upright if it's nearer vertical; then leaves levelling.
    func level(from a: CGPoint, to b: CGPoint) {
        levelling = false
        guard let size = shownSize else { return }
        let turn = RotatePerspectiveModule.levelling(dx: Double((b.x - a.x) * size.width), dy: Double((b.y - a.y) * size.height))
        let current = settings(RotatePerspectiveModule.self).displayed(orientation: shownOrientation).rotation
        endStep()
        straighten(rotation: min(max(current + turn, -45), 45))
        endStep()
    }

    /// The edit as the preview shows it: the edit itself, or without Crop while cropping.
    var shownGraph: EditGraph {
        guard cropEditing else { return graph }
        var shown = graph
        shown.setEnabled(false, NodeID(.crop))
        return shown
    }

    /// The size, in pixels of the decoded photo, of what the preview shows (after
    /// straightening, orientation and, unless cropping, the crop): for drawing over it.
    var shownSize: CGSize? {
        guard let d = decoded else { return nil }
        let s = RegionRender.outputSize(sourceWidth: d.image.width, sourceHeight: d.image.height, graph: shownGraph, context: d.context)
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
        guard isEnabled(.crop) else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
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

    /// Turns or flips the photo, and its crop with it. One step for Undo.
    func turn(_ turn: Turn) {
        whenRead { session in session.change { $0.turn(turn, fileOrientation: session.fileOrientation) } }
    }

    // MARK: Controls and commands

    /// What the photo's decode says about it, for controls that start from the photo
    /// (white balance's As Shot).
    var context: RenderContext { decoded?.context ?? Self.unread }

    /// What's taken for a photo's until it's read, usually a moment: gray if the last one was.
    /// Otherwise the tools for color would flash by between two gray photos.
    private static var unread = RenderContext()

    /// The photo was read, or its edit changed.
    private func updateTools() {
        let now = UsableTools(graph, photo: context, before: tools)
        if now != tools { tools = now }
    }

    /// Puts a tool on its page that's otherwise there only in edits that use it.
    func show(_ tool: ToolID) {
        var now = tools
        now.show(tool)
        if now != tools { tools = now }
    }

    /// A control's value now; exactly `startValue` when it's the same setting.
    func value(_ control: EditControl) -> Float {
        let value = control.value(in: graph, context: context), start = startValue(control)
        return control.differs(value, start) ? value : start
    }

    /// Where a control started on this photo: what its slider shows change from, and what
    /// a double-click puts back. On a raw that's Lightmill's develop (+0.7 EV, Tone
    /// Mapping's smooth look), not each control's own default.
    func startValue(_ control: EditControl) -> Float { control.value(in: start, context: context) }

    /// The same for one field of a module's settings.
    func startValue<T: Tool, V>(_ type: T.Type, _ keyPath: KeyPath<T, V>) -> V {
        start.settings(type)[keyPath: keyPath]
    }

    /// White balance starts from the light the camera recorded, which isn't known until the
    /// photo is read: a moment, usually. And a gray picture has none to change. A mask can be
    /// gone in the middle of a drag, undone or deleted on another device.
    private func canSet(_ control: EditControl) -> Bool {
        tools.canUse(control) && graph.hasMask(of: control.node) && (decoded != nil || control.tool != .colorCalibration)
    }

    /// Sets one control, as a slider does (a drag's changes merge into one undo step).
    func set(_ control: EditControl, _ value: Float) {
        guard canSet(control) else { return }
        change(control.node) { control.set(value, in: &$0, context: context) }
    }

    /// Puts one control back where the photo started.
    func reset(_ control: EditControl) {
        guard canSet(control) else { return }
        change(control.node) { control.reset(in: &$0, to: start, context: context) }
    }

    /// Those of some controls that differ from where the photo started.
    func changedControls(_ controls: [EditControl] = EditControls.all) -> [EditControl] {
        graph.changedControls(from: start, context: context, controls: controls)
    }

    /// Runs what the command bar or a header asked for (modules; the view runs actions and
    /// focus), for the whole photo or a mask.
    func apply(_ command: EditCommand, in mask: NodeID? = nil) {
        change(command.node(in: mask)) { $0.apply(command, in: mask, start: start, context: context) }
    }

    /// Pastes a copied edit over this one.
    func paste(_ source: EditGraph) { edit { $0.paste(source) } }

    func undo() { edit { $0.undo() } }
    func redo() { edit { $0.redo() } }

    /// Back to where this photo's develop started: Lightmill's develop for a raw, the photo
    /// as it is for a JPEG or HEIC.
    func resetAll() { edit { $0.resetAll() } }

    /// Picks up changes that arrived from other devices. This device's that aren't saved yet
    /// stay.
    func reloadFromStore() {
        var latest = document
        library.refresh(&latest, for: photoID)
        show(latest)
    }

    /// The edit after the library's changes were taken in.
    private func show(_ latest: EditDocument) {
        let isChanged = latest.graph != graph
        document = latest
        if isChanged { render() }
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
        Self.unread.isGray = photo.context.isGray
        updateTools()
        sourceID = UUID()
        lastShown = nil
        let changes = waiting
        waiting = []
        for change in changes { change(self) }
        renderOverlay()
    }

    /// Renders the before view if it has changed: the photo's default develop (for a raw, not
    /// the raw data), turned as the edit is.
    private func renderBefore() {
        guard beforeTask == nil else { return }
        beforeTask = Task {
            // Again if the photo was turned meanwhile.
            while let decoded, case let now = Before(graph: document.before, sourceID: sourceID), now != lastBefore {
                lastBefore = now
                do {
                    if let surface {
                        _ = try await library.renderer.renderToSurface(decoded, id: photoID, graph: now.graph, sourceKey: nil,
                                                                       surface: surface, slot: .before)
                        surfaceHasOriginal = true
                    } else {
                        original = try await library.renderer.renderImage(decoded, graph: now.graph).0
                    }
                } catch {
                    self.error = error.localizedDescription
                    Log.editor.error("\(String(describing: error), privacy: .public)")
                }
            }
            beforeTask = nil
        }
    }

    /// Renders the preview after a change: the live, screen-size preview now, and the
    /// sharp one once changes stop for a moment. Zoomed in past the preview, the live
    /// render is the zoomed-in detail itself (it's screen-sized too), unless the photo's
    /// shape changed: then the whole photo comes first, and the detail once it's settled.
    func render() {
        guard decoded != nil else { return }
        renderOverlay()
        var shown = shownGraph
        if !shown.isEnabled(NodeID(.crop)) { shown.nodes[NodeID(.crop)] = nil }
        let now = Shown(graph: shown, lensProfiles: LensProfiles.shared.revision)
        let zoomedIn = detailRequest != nil && full != nil && surface?.subject == shownSubject
        if !zoomedIn { dropDetail() }
        // Moving the crop's frame, or opening Geometry on a photo that isn't cropped: the
        // picture is the same.
        guard now != lastShown else { return renderDetail() }
        lastShown = now
        if zoomedIn { renderDetail() } else { request(.interactive) }
        renderBefore()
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
        let graph = self.shownGraph
        let renderer = library.renderer
        let surface = self.surface
        renderTask = Task {
            do {
                if let surface {
                    self.notes = try await renderer.renderToSurface(source, id: self.photoID, graph: graph, sourceKey: key,
                                                                    surface: surface, slot: .edited)
                    self.surfaceHasPreview = true
                    if quality == .full { self.renderDetail() }
                } else {
                    let (image, notes) = try await renderer.renderImage(source, graph: graph, sourceKey: key)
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

    /// Renders the mask's red overlay if the mask or the photo's shape changed, or takes it
    /// away. Like the preview, only the latest waits behind one that's running.
    private func renderOverlay() {
        guard let surface, interactive != nil else { return }
        let key = overlayMask.map { OverlayKey(mask: $0, node: graph.nodes[$0], subject: shownSubject) }
        guard key != lastOverlay else { return }
        lastOverlay = key
        guard overlayTask == nil else { return }
        let renderer = library.renderer
        overlayTask = Task {
            var drawn: OverlayKey?
            repeat {
                drawn = self.lastOverlay
                guard let drawn, let source = self.interactive else { surface.hide(.overlay); continue }
                do {
                    try await renderer.renderOverlay(of: drawn.mask, source, id: self.photoID, graph: self.shownGraph, surface: surface)
                } catch {
                    surface.hide(.overlay)
                    Log.editor.error("\(String(describing: error), privacy: .public)")
                }
            } while self.lastOverlay != drawn
            self.overlayTask = nil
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
        PreviewSurface.Slots.Subject(photo: photoID, shape: RegionRender.shape(shownGraph, context: context))
    }

    /// Renders the requested region from the full-resolution original, decoding it first
    /// if needed. Like the preview, only the latest request waits behind a running render.
    private func renderDetail() {
        guard let surface, let request = detailRequest else { return }
        guard let full else { return loadFullResolution() }
        let piece = PreviewSurface.Slots.Piece(subject: shownSubject, region: request.region,
                                               photoWidthOnScreen: request.photoWidthOnScreen)
        surface.want(piece)
        let key = DetailKey(piece: piece, graph: graph)
        guard key != lastDetail else { return }
        if detailTask != nil { pendingDetail = true; return }

        let output = RegionRender.outputSize(sourceWidth: full.image.width, sourceHeight: full.image.height,
                                             graph: graph, context: full.context)
        let image = full.image, context = full.context
        // Output pixels per original pixel; at most 1 (beyond that the GPU magnifies).
        let scale = min(1, request.photoWidthOnScreen / Double(max(output.width, 1)))
        let renderer = library.renderer, original = originalID
        detailTask = Task {
            do {
                try await renderer.renderDetail(image, context: context, sourceID: original, graph: key.graph,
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

    /// Names the full-resolution original for `RenderService.renderDetail`.
    private var originalID: String { "\(sourceID)-original" }

    /// When the photo closes: saves the edit, and lets go of what only zooming in needed.
    func close() {
        saveNow()
        pendingDetail = false
        let renderer = library.renderer, original = originalID
        Task { await renderer.closeDetail(sourceID: original) }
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
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    func saveNow() {
        guard !library.isReadOnly, !graph.isNewer else { return }
        saveTask?.cancel()
        var saved = document
        library.save(&saved, for: photoID)
        show(saved)
    }
}
