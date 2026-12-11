#if DEBUG
import Foundation
import ScenicCore

/// Launch arguments that arrange a debug build's throwaway UI-test library and open a
/// screen, for UI tests and for looking at a screen without tapping through to it.
/// They combine; each is optional:
///
///     -ScenicUITest -ScenicUITestPhotos <folder>       import copies of these photos
///     -ScenicAlbum "Sample Raws"                       put them in a new album, opened
///     -ScenicAlbumOrder "IMG_0003, IMG_0001"           these first, in this order (the
///                                                      rest follow by file name)
///     -ScenicEdit "IMG_0001: colorbalancergb.saturation=0.2; IMG_0002: exposure.exposure=1"
///     -ScenicCull "4,keep,reject,done"                 cull the album: these decisions,
///                                                      then (with "done") leave culling
///     -ScenicOpen "IMG_0001"                           select this photo (file name
///                                                      without its extension)
///     -ScenicOpenEditor Grade                          edit it, at this tool group
///     -ScenicFocus Saturation                          bring a control forward (its
///                                                      title or id)
///     -ScenicCommand "sat"                             open the Mac's command palette
///
/// When everything is applied and has had time to render, the app logs "launch arguments
/// applied" (subsystem app.lightmill), for a script to wait on.
enum DebugLaunch {
    static var album: String? { LocalData.argument("-ScenicAlbum") }
    static var albumOrder: [String] {
        LocalData.argument("-ScenicAlbumOrder")?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
    }
    static var open: String? { LocalData.argument("-ScenicOpen") }
    static var command: String? { LocalData.argument("-ScenicCommand") }

    /// "stem: control=value; …"
    static var edits: [(stem: String, control: EditControl, value: Float)] {
        guard let arg = LocalData.argument("-ScenicEdit") else { return [] }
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
        guard let arg = LocalData.argument("-ScenicCull") else { return nil }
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

    /// The control -ScenicFocus names, by id or title.
    static var focusControl: EditControl? {
        guard let name = LocalData.debugFocus else { return nil }
        return EditControls.control(name) ?? EditControls.all.first { $0.title.caseInsensitiveCompare(name) == .orderedSame }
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
        /// The photo -ScenicOpen names.
        let open: String?
        /// The culling session, if -ScenicCull asked for one that stays open.
        let cull: CullModel?
    }

    /// Set once arranged, for views that appear afterwards.
    @MainActor static var arranged: Arranged?
}

extension Library {
    /// Waits for the UI test's photos to be imported with their proxies, then applies the
    /// album, edits and culling the launch arguments ask for. Nil if there's nothing to
    /// arrange, or the photos didn't arrive in time.
    @MainActor
    func arrangeForDebugLaunch() async -> DebugLaunch.Arranged? {
        guard DebugLaunch.arranges else { return nil }
        let images: Set<String> = ["jpg", "jpeg", "heic", "png", "tif", "tiff"]
        let expected = LocalData.uiTestPhotos.filter {
            PhotoInfo.isRaw(filename: $0.lastPathComponent) || images.contains($0.pathExtension.lowercased())
        }.count
        for _ in 0..<600 {
            if photos.count >= expected, importsPending == 0, photos.allSatisfy({ proxies.has($0.id) }) { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        func id(_ stem: String) -> String? {
            photos.first { ($0.info.filename as NSString).deletingPathExtension == stem }?.id
        }
        // -ScenicAlbumOrder's photos first, then the rest by file name.
        let first = DebugLaunch.albumOrder.compactMap(id)
        var ordered = first + photos.sorted { $0.info.filename < $1.info.filename }.map(\.id).filter { !first.contains($0) }
        var albumID: String?
        if let name = DebugLaunch.album, let created = createAlbum(name) {
            addToAlbum(ordered, created)
            albumID = created
        }
        for edit in DebugLaunch.edits {
            guard let photo = id(edit.stem) else {
                Log.library.error("-ScenicEdit: no photo named \(edit.stem, privacy: .public)")
                continue
            }
            var history = self.edit(for: photo)
            edit.control.set(edit.value, in: &history)
            save(history, for: photo)
        }
        var cull: CullModel?
        if let request = DebugLaunch.cull {
            let model = CullModel(session: CullSession(store: store, photoIDs: ordered))
            for decision in request.decisions { model.decide(decision) }
            if !request.done { cull = model }
        }
        refresh()
        if albumID == nil { ordered = photos.map(\.id) }
        let arranged = DebugLaunch.Arranged(albumID: albumID, photoIDs: ordered, open: DebugLaunch.open.flatMap(id), cull: cull)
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
#endif
