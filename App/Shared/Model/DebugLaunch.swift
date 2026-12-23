#if DEBUG
import Foundation
import LightmillCore

/// Launch arguments that arrange a debug build's throwaway UI-test library and open a
/// screen, for UI tests and for looking at a screen without tapping through to it.
/// They combine; each is optional:
///
///     -LightmillUITest -LightmillUITestPhotos <folder>       import copies of these photos
///                                                      (or of one: a photo's path)
///     -LightmillAlbum "Sample Raws"                       put them in a new album, opened
///     -LightmillAlbumOrder "IMG_0003, IMG_0001"           these first, in this order (the
///                                                      rest follow by file name)
///     -LightmillEdit "IMG_0001: color_grading.saturation=0.2; IMG_0002: exposure.exposure=1"
///     -LightmillCull "4,keep,reject,done"                 cull the album: these decisions,
///                                                      then (with "done") leave culling
///     -LightmillOpen "IMG_0001"                           select this photo (file name
///                                                      without its extension)
///     -LightmillOpenEditor Grade                          edit it, at this tool group
///     -LightmillFocus Saturation                          bring a control forward (its
///                                                      title, id or another name for it,
///                                                      or its module's)
///     -LightmillBefore                                    Mac: show the photo before its edit
///     -LightmillZoom 100                                  Mac: zoom into the photo's middle, in
///                                                      percent: at 100, a pixel of the
///                                                      photo is a pixel of the screen
///     -LightmillCommand "sat"                             open the Mac's command palette (in
///                                                      Develop, the search in its panel)
///
/// `tools/show.sh` opens one photo on the Mac with these. What can't be done (no such photo
/// or control) is logged as an error that starts with the argument's name. When everything
/// is applied and has had time to render, the app logs "launch arguments applied"
/// (subsystem app.lightmill), for a script to wait on.
enum DebugLaunch {
    static var album: String? { LocalData.argument("-LightmillAlbum") }
    static var albumOrder: [String] {
        LocalData.argument("-LightmillAlbumOrder")?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
    }
    static var open: String? { LocalData.argument("-LightmillOpen") }
    static var command: String? { LocalData.argument("-LightmillCommand") }
    static var before: Bool { LocalData.uiTesting && ProcessInfo.processInfo.arguments.contains("-LightmillBefore") }
    /// Percent.
    static var zoom: Double? { LocalData.argument("-LightmillZoom").flatMap(Double.init) }

    /// "stem: control=value; …"
    static var edits: [(stem: String, control: EditControl, value: Float)] {
        guard let arg = LocalData.argument("-LightmillEdit") else { return [] }
        return arg.split(separator: ";").compactMap { item in
            let parts = item.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let setting = parts[1].split(separator: "=", maxSplits: 1)
            guard setting.count == 2, let control = EditControls.control(setting[0].trimmingCharacters(in: .whitespaces)),
                  let value = Float(setting[1].trimmingCharacters(in: .whitespaces)) else { return nil }
            return (parts[0].trimmingCharacters(in: .whitespaces), control, value)
        }
    }

    /// The culling decisions, and whether culling ends after them ("done").
    static var cull: (decisions: [CullSession.Decision], done: Bool)? {
        guard let arg = LocalData.argument("-LightmillCull") else { return nil }
        var decisions: [CullSession.Decision] = []
        var done = false
        for word in arg.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces).lowercased() }) {
            switch word {
            case "keep": decisions.append(.keep)
            case "reject": decisions.append(.reject)
            case "skip": decisions.append(.skip)
            case "done": done = true
            default: if let n = Int(word), (1...5).contains(n) { decisions.append(.rate(n)) }
            }
        }
        return (decisions, done)
    }

    /// The control -LightmillFocus names.
    static var focusControl: EditControl? {
        guard let name = LocalData.debugFocus else { return nil }
        let found = control(named: name)
        if found == nil { Log.library.error("-LightmillFocus: no tool is called \(name, privacy: .public)") }
        return found
    }

    /// A control by its id or title, else by another name for it, else the first one of the
    /// module with that name ("Tone Equalizer").
    static func control(named name: String) -> EditControl? {
        if let control = EditControls.control(name) { return control }
        let names: [(EditControl) -> [String]] = [
            { [$0.id, $0.title] },
            { $0.aliases },
            { [$0.moduleName] + (EditControls.moduleAliases[$0.tool] ?? []) },
        ]
        for names in names {
            if let found = EditControls.all.first(where: { names($0).contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) {
                return found
            }
        }
        return nil
    }

    /// Whether the library is arranged by these arguments (rather than the editor simply
    /// opening on the first photo).
    static var arranges: Bool { album != nil || open != nil || cull != nil || !edits.isEmpty }

    /// The library, arranged.
    struct Arranged {
        /// The album made, if any.
        let albumID: String?
        /// The photos in it, or every photo, in order.
        let photoIDs: [String]
        /// The photo -LightmillOpen names.
        let open: String?
        /// The culling session, if -LightmillCull asked for one that stays open.
        let cull: CullModel?
    }

    /// Set once arranged, for views that appear afterwards.
    @MainActor static var arranged: Arranged?
}

extension Library {
    /// Waits for the proxies of the UI test's photos (imported as the library opened), then
    /// applies the album, edits and culling the launch arguments ask for. Nil if there's
    /// nothing to arrange.
    @MainActor
    func arrangeForDebugLaunch() async -> DebugLaunch.Arranged? {
        guard DebugLaunch.arranges else { return nil }
        for _ in 0..<600 {
            if importsPending == 0, photos.allSatisfy({ proxies.has($0.id) }) { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        func id(_ stem: String) -> String? {
            photos.first { ($0.info.filename as NSString).deletingPathExtension == stem }?.id
        }
        // -LightmillAlbumOrder's photos first, then the rest by file name.
        let first = DebugLaunch.albumOrder.compactMap(id)
        var ordered = first + photos.sorted { $0.info.filename < $1.info.filename }.map(\.id).filter { !first.contains($0) }
        var albumID: String?
        if let name = DebugLaunch.album, let created = createAlbum(name) {
            addToAlbum(ordered, created)
            albumID = created
        }
        for edit in DebugLaunch.edits {
            guard let photo = id(edit.stem) else {
                Log.library.error("-LightmillEdit: no photo named \(edit.stem, privacy: .public)")
                continue
            }
            var document = self.document(for: photo)
            document.change(edit.control.node) { edit.control.set(edit.value, in: &$0, context: proxies.proxy(photo)?.renderContext ?? RenderContext()) }
            save(&document, for: photo)
        }
        var cull: CullModel?
        if let request = DebugLaunch.cull {
            let model = CullModel(session: CullSession(store: store, photoIDs: ordered))
            for decision in request.decisions { model.decide(decision) }
            if !request.done { cull = model }
        }
        refresh()
        if albumID == nil { ordered = photos.map(\.id) }
        let open = DebugLaunch.open.flatMap(id)
        if let name = DebugLaunch.open, open == nil {
            Log.library.error("-LightmillOpen: no photo named \(name, privacy: .public) was imported")
        }
        let arranged = DebugLaunch.Arranged(albumID: albumID, photoIDs: ordered, open: open, cull: cull)
        DebugLaunch.arranged = arranged
        return arranged
    }

    /// Logs that the launch arguments are applied, after giving thumbnails and previews
    /// time to render.
    @MainActor
    func debugLaunchApplied() async {
        try? await Task.sleep(for: .seconds(6))
        Log.library.notice("launch arguments applied")
    }
}

#if os(macOS)
import AppKit

extension DebugLaunch {
    /// The first photo Develop opened has loaded, and shows what the arguments ask for.
    @MainActor private static var developed = false

    /// Applies what waits for the photo: the zoom and the before view. Only to the first one
    /// opened, so moving to another photo afterwards starts as it always does.
    @MainActor
    static func photoLoaded(_ session: EditSession, showBefore: () -> Void) async {
        guard LocalData.uiTesting, !developed else { return }
        if let zoom { await self.zoom(to: zoom, session) }
        if before { showBefore() }
        developed = true
    }

    /// Waits until `photoLoaded` is done (or a photo that doesn't load has had long enough).
    @MainActor
    static func waitForPhoto() async {
        for _ in 0..<480 where !developed { try? await Task.sleep(for: .milliseconds(250)) }
    }

    /// Zooms into the middle of the photo as a pinch would (so between fit and the view's
    /// most), then waits for that part to be rendered from the original.
    @MainActor
    private static func zoom(to percent: Double, _ session: EditSession) async {
        func preview(in view: NSView?) -> MetalPreviewView? {
            (view as? MetalPreviewView) ?? view?.subviews.lazy.compactMap(preview).first
        }
        for _ in 0..<40 {
            if let view = NSApp.windows.lazy.compactMap({ preview(in: $0.contentView) }).first,
               let image = view.imageSize, let full = session.fullShownWidth, view.viewSize.x > 0 {
                let now = view.viewport.displayedSize(image, in: view.viewSize).x * view.screenScale
                view.zoom(by: full * percent / 100 / now, about: view.viewSize / 2)
                view.checkDetail()
                for _ in 0..<240 where view.sentDetail != nil && view.surface.imageSize(.detail) == nil {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        Log.library.error("-LightmillZoom: the photo never appeared")
    }
}
#endif
#endif
