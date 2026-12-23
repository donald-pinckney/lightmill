import Foundation
import ImageIO
import Observation
import Metal
import LightmillApple
import LightmillCore
import LightmillGPU
import UniformTypeIdentifiers

/// The app's view of the library: a thin, observable layer over `LightmillStore`.
/// Organising actions are in `Library+Organisation.swift`.
@MainActor @Observable
final class Library {
    /// Every photo not in the trash, in capture order.
    private(set) var photos: [PhotoSummary] = [] {
        didSet { photoIndex = nil }
    }
    /// `photos` by id, made when first asked for after `photos` changes.
    @ObservationIgnored private var photoIndex: [String: Int]?
    private(set) var albums: [Album] = []
    private(set) var shoots: [Shoot] = []
    private(set) var keywords: [Keyword] = []
    private(set) var keywordCounts: [String: Int] = [:]
    private(set) var labelNames: [Int: String] = [:]
    private(set) var trashCount = 0
    /// Goes up on every change, so views showing a query know to run it again.
    private(set) var revision = 0
    /// Goes up whenever a photo's edit may have changed (saved here, or synced in), so
    /// grids know to check their thumbnails.
    private(set) var editsRevision = 0
    /// lensfun's lens profiles: loaded from the cache, downloading, or failed (see
    /// Library+Lens).
    var lensProfiles: LensProfilesState = .none
    var lensDownload: Task<Bool, Never>?
    private(set) var undoName: String?
    private(set) var redoName: String?
    /// A short message after an organising action, with Undo.
    var toast: Toast?
    /// The edit Copy Edit took, and whose it was.
    var copiedEdit: (edit: EditGraph, photoID: String)?
    var lastError: String? {
        didSet { if let lastError { Log.library.error("\(lastError, privacy: .public)") } }
    }

    /// The album "Add to <album>" adds to (Lightroom's target collection). Per device.
    var targetAlbumID: String? = LocalData.defaults.string(forKey: "targetAlbumID") {
        didSet { LocalData.defaults.set(targetAlbumID, forKey: "targetAlbumID") }
    }
    /// Keywords used recently on this device, most recent first.
    var recentKeywordIDs: [String] = LocalData.defaults.stringArray(forKey: "recentKeywordIDs") ?? [] {
        didSet { LocalData.defaults.set(recentKeywordIDs, forKey: "recentKeywordIDs") }
    }

    let store: LightmillStore
    /// Syncing with other devices, when the build has a cloud (`CloudService`).
    let cloud: any CloudService
    /// The GPU, shared by rendering and the editor's preview (nil without Metal).
    let metal: MetalBackend? = try? MetalBackend()
    let renderer: RenderService
    let proxies = ProxyCache()
    /// Rendered grid thumbnails with the edit each was rendered from, so scrolling back to
    /// a photo shows it at once instead of rendering it again. Bounded by memory.
    private let thumbnails: NSCache<NSString, RenderedThumbnail> = {
        let cache = NSCache<NSString, RenderedThumbnail>()
        cache.totalCostLimit = 150 * 1024 * 1024
        return cache
    }()
    var deviceID: String { store.deviceID }
    /// A newer Lightmill has used this library, so it can be looked at but not changed.
    /// Every view that changes something is off then, and the store refuses whatever still
    /// gets to it.
    var isReadOnly: Bool { store.isReadOnly }

    /// Throws if the library can't be opened or upgraded.
    init() throws {
        // JPEG and HEIC proxies for photos developed elsewhere (ProxyEncoding).
        if ProxyCodec.images == nil { ProxyCodec.images = ImageIOProxyImages() }
        renderer = RenderService(backend: metal ?? GPUBackends.makeDefault())
        let support = LocalData.support
        let device = LocalData.defaults.string(forKey: "deviceID") ?? {
            let id = UUID().uuidString.lowercased()
            LocalData.defaults.set(id, forKey: "deviceID")
            return id
        }()
        do {
            store = try LightmillStore(path: support.appendingPathComponent("lightmill.db").path, device: device)
        } catch {
            Log.library.error("couldn't open the library: \(String(describing: error), privacy: .public)")
            throw error
        }
        // Syncing writes to the library, and pushes what's in it.
        cloud = store.isReadOnly ? LocalOnlyCloud() : CloudServices.make(store: store, proxies: proxies)
        // A newer version's library is only looked at: none of what follows happens to it.
        guard !store.isReadOnly else {
            Log.library.info("the library is from a newer version: opened read-only")
            refresh()
            loadLensProfiles()
            return
        }
        try? store.registerDevice(name: Platform.deviceName, platform: Platform.name)
        // Photos in the trash for more than 30 days go for good.
        if let expired = try? store.expiredTrash() { deleteOwnedOriginals(expired) }
        if let purged = try? store.emptyTrash() { for id in purged { try? FileManager.default.removeItem(at: proxies.url(id)) } }
        refresh()
        cloud.onRemoteChanges = { [weak self] in self?.refresh() }
        Task { await remakeOutdatedProxies() }
        loadLensProfiles()
        let testPhotos = LocalData.uiTestPhotos
        importsPending += testPhotos.count
        for url in testPhotos { importOwnedCopy(url); importsPending -= 1 }
    }

    /// Proxies made by an older decoder (`ProxyMetadata.isOutdated`) no longer match their
    /// originals: before 2026-11-25, raws decoded 0.2–0.5 EV too dark and JPEG/HEIC warm.
    /// Remake those whose original is on this device. Each new proxy is recorded with a
    /// new hash, so sync uploads it in place of the old one and other devices download it.
    /// Only each proxy's header is read to decide.
    private func remakeOutdatedProxies() async {
        let proxies = self.proxies
        let here = photos.map(\.id).filter { originalURL(for: $0) != nil }
        let outdated = await Task.detached(priority: .utility) {
            here.filter { id in
                guard let data = proxies.data(id), let metadata = try? ProxyCodec.metadata(data) else { return false }
                return metadata.isOutdated
            }
        }.value
        guard !outdated.isEmpty else { return }
        for id in outdated { await makeProxy(for: id) }
        thumbnails.removeAllObjects()
        editsRevision += 1
    }

    /// Lens profiles arrived or changed: thumbnails of edits that correct their lens are
    /// redrawn.
    func lensProfilesChanged() {
        thumbnails.removeAllObjects()
        editsRevision += 1
    }

    /// The photo with this id, if it's in `photos` (not in the trash).
    func photo(_ id: String) -> PhotoSummary? {
        let index = photoIndex ?? Dictionary(photos.indices.map { (photos[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        photoIndex = index
        return index[id].map { photos[$0] }
    }

    func refresh() {
        do {
            photos = try store.photos()
            albums = try store.albums()
            shoots = try store.shoots()
            keywords = try store.allKeywords()
            keywordCounts = try store.keywordPhotoCounts()
            labelNames = try store.colorLabelNames()
            trashCount = try store.count(matching: PhotoQuery(all: [.trashed(true)]))
        } catch {
            lastError = "\(error)"
        }
        undoName = store.undoActionName
        redoName = store.redoActionName
        revision += 1
        editsRevision += 1
    }

    /// Whether the library can be changed. If it can't, says why.
    func canChange() -> Bool {
        guard isReadOnly else { return true }
        toast = Toast(message: "This library needs a newer version of Lightmill to be changed.", undoable: false, warning: true)
        return false
    }

    /// Runs a change to the store, reports failures, refreshes the views and schedules a
    /// sync. Returns whether it was made. In a library that can't be changed it doesn't
    /// run at all: some changes delete files too.
    @discardableResult
    func attempt(_ what: LocalizedStringResource, _ body: () throws -> Void) -> Bool {
        guard canChange() else { return false }
        var made = true
        do { try body() } catch {
            made = false
            lastError = String(localized: "\(String(localized: what)): \(String(describing: error))", comment: "What failed, and the error")
        }
        refresh()
        cloud.scheduleSoon()
        return made
    }

    // MARK: Importing

    /// Photos whose grid thumbnail is, for now, the file's embedded preview.
    @ObservationIgnored private var provisionalThumbnails = Set<String>()

    /// The preview a photo file carries (or, without one, ImageIO's quick downscale), turned
    /// upright, for the grid while the real thumbnail is made.
    private func embeddedPreview(_ url: URL) async -> CGImage? {
        try? await DecodeQueue.run(priority: .veryHigh) {
            try Platform.withAccess(to: url) { url -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                                                kCGImageSourceThumbnailMaxPixelSize: 400,
                                                kCGImageSourceCreateThumbnailWithTransform: true]
                return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
        }
    }

    /// Proxies waiting to be made, and how many are being made now. Two at a time: each
    /// holds a decoded photo in memory, and importing a batch used to start one per photo
    /// at once (20 HEICs: ~2 GB, and the app stopped responding).
    @ObservationIgnored private var proxyQueue: [(id: String, bookmark: Data?)] = []
    @ObservationIgnored private var proxyWorkers = 0
    static let proxyConcurrency = 1

    func queueProxy(for id: String, bookmark: Data?) {
        guard !proxyQueue.contains(where: { $0.id == id }) else { return }
        proxyQueue.append((id, bookmark))
        startProxyWorkers()
    }

    private func startProxyWorkers() {
        while proxyWorkers < Self.proxyConcurrency, !proxyQueue.isEmpty {
            let next = proxyQueue.removeFirst()
            proxyWorkers += 1
            Task {
                await makeProxy(for: next.id, bookmark: next.bookmark)
                proxyWorkers -= 1
                startProxyWorkers()
            }
        }
    }

    /// Photos on their way in: picked, but not yet handed over (copying out of Photos can
    /// take seconds, longer from iCloud). Shown as progress so the app never looks idle.
    var importsPending = 0 {
        didSet { if importsPending == 0 && oldValue > 0 { showImportSummary() } }
    }

    /// What a batch of imports did, said once when the batch is done rather than per photo.
    struct ImportSummary {
        var added = 0, putBack = 0, already = 0, failed = 0
        /// New photos whose camera (or mode) has a known problem in this version.
        var knownProblems = 0
        /// Raws left out because Lightmill can't develop them yet, by camera.
        var refused: [String: Int] = [:]
    }
    @ObservationIgnored private var importSummary = ImportSummary()

    private func showImportSummary() {
        let s = importSummary
        importSummary = ImportSummary()
        var parts: [String] = []
        // Fragments of one sentence, joined with semicolons.
        if s.added > 0 { parts.append(String(localized: "added \(s.added) photos", comment: "Part of an import summary")) }
        if s.knownProblems > 0 {
            parts.append(String(localized: "\(s.knownProblems) have a known problem, noted in Develop",
                                comment: "Part of an import summary: photos whose camera has a known problem in this version"))
        }
        if s.putBack > 0 { parts.append(String(localized: "put back \(s.putBack) photos from the Trash", comment: "Part of an import summary")) }
        if s.already > 0 { parts.append(String(localized: "\(s.already) were already in your library", comment: "Part of an import summary")) }
        if let refused = CameraSupport.notImported(s.refused) { parts.append(refused) }
        if s.failed > 0 { parts.append(String(localized: "\(s.failed) files weren't photos Lightmill can add", comment: "Part of an import summary")) }
        guard !parts.isEmpty else { return }
        let message = parts.joined(separator: String(localized: "; ", comment: "Between the parts of an import summary"))
        toast = Toast(message: .verbatim(message.prefix(1).localizedUppercase + message.dropFirst()), undoable: s.putBack > 0 && s.added == 0,
                      warning: s.failed > 0 || s.knownProblems > 0 || !s.refused.isEmpty)
    }

    /// Adds files picked by the user (Files, Finder, drag and drop). The new photos become
    /// a shoot, named after their folder (or their dates), with RAW+JPEG pairs stacked.
    /// Importing a photo that's in the Trash puts it back; one already in the library keeps
    /// its edit and marks. A toast says which happened.
    func importFiles(_ urls: [URL]) {
        Task { await importFilesInBackground(urls) }
    }

    /// `importFiles`, finishing when the photos are in the library: the caller can then
    /// let go of the access it holds (a folder on the Mac). The files are read off the
    /// main thread, with "Importing…" showing meanwhile; reading 860 raws on it froze the
    /// Mac app for 10 s (the Mac session, 2026-12-10).
    func importFilesInBackground(_ urls: [URL]) async {
        guard !urls.isEmpty, canChange() else { return }
        importsPending += urls.count
        let read = await Task.detached(priority: .userInitiated) { Self.read(urls) }.value
        _ = record(read, from: urls)
        importsPending -= urls.count
    }

    /// A file read for importing: its photo, the bookmark that reaches it again, and for a
    /// raw, whether Lightmill can develop it (`RawSupport`).
    struct ReadFile: Sendable {
        let url: URL
        let info: PhotoInfo
        let bookmark: Data
        var support: RawSupport.Check?
    }

    /// Reads each file's identity, metadata and bookmark: the slow part of importing,
    /// with no store access, so it runs anywhere. A file that can't be read is an error.
    nonisolated static func read(_ urls: [URL]) -> [Result<ReadFile, Error>] {
        urls.map { url in
            Result {
                try Platform.withAccess(to: url) { url in
                    let (info, identity) = try PhotoInfo.read(url, with: .apple)
                    return ReadFile(url: url, info: info, bookmark: try Platform.bookmark(for: url),
                                    support: info.isRaw ? RawSupport.check(url, identity: identity) : nil)
                }
            }
        }
    }

    /// `importFiles` done here and now, returning the owned copies that turned out to be
    /// duplicates (the photo was already here with its original on this device), for the
    /// caller to delete.
    private func importRecording(_ urls: [URL], owned: Bool = false) -> [URL] {
        record(Self.read(urls), from: urls, owned: owned)
    }

    /// Adds files already read to the store, as one transaction (each file its own
    /// savepoint, so one that fails leaves the rest in), and says what happened.
    private func record(_ files: [Result<ReadFile, Error>], from urls: [URL], owned: Bool = false) -> [URL] {
        var added: [String] = [], putBack: [String] = [], already = 0, failed = 0
        var knownProblems = 0, refused: [String: Int] = [:]
        var duplicates: [URL] = []
        attempt("Couldn't add photos") {
            try store.withoutUndo {
                for file in files {
                    // One unreadable file (damaged, or a type that isn't a photo) doesn't
                    // stop the rest; the summary counts it.
                    do {
                        let file = try file.get()
                        let info = file.info, url = file.url
                        let status = try store.importStatus(info.id)
                        // A raw Lightmill can't develop yet stays out of the library, so
                        // everything in it can be developed; one already here stays.
                        if status == .new, file.support?.verdict == .cantDevelop {
                            refused[file.support?.camera ?? info.camera ?? "", default: 0] += 1
                            continue
                        }
                        if status == .new, case .knownProblem = file.support?.verdict { knownProblems += 1 }
                        func count() {
                            switch status {
                            case .new: added.append(info.id)
                            case .inTrash: putBack.append(info.id)
                            case .inLibrary: already += 1
                            }
                        }
                        // A copy the app made of a photo it already has the original of
                        // here isn't needed: keep the original it knows.
                        if owned, status != .new, let existing = originalURL(for: info.id),
                           existing.standardizedFileURL != url.standardizedFileURL,
                           FileManager.default.fileExists(atPath: existing.path) {
                            duplicates.append(url)
                            count()
                            continue
                        }
                        try store.withoutUndo {
                            try store.addPhoto(info)
                            try store.addOriginal(.device(id: deviceID, locator: file.bookmark), for: info.id)
                            // A new photo starts from its defaults (a raw from Lightmill's
                            // develop, a JPEG or HEIC as it is); a known one keeps its edit.
                            if try !store.hasEdit(info.id) { try store.save(EditDocument(isRaw: info.isRaw), for: info.id) }
                        }
                        count()
                        if try store.proxy(Proxy.kind, for: info.id) == nil {
                            queueProxy(for: info.id, bookmark: file.bookmark)
                        }
                    } catch {
                        failed += 1
                        Log.library.error("couldn't import a file: \(String(describing: error), privacy: .public)")
                    }
                }
                try store.finishImport(added, sourceFolder: urls.first?.deletingLastPathComponent().path)
                if !putBack.isEmpty { try store.restore(putBack) }
            }
        }
        importSummary.added += added.count
        importSummary.putBack += putBack.count
        importSummary.already += already
        importSummary.failed += failed
        importSummary.knownProblems += knownProblems
        importSummary.refused.merge(refused, uniquingKeysWith: +)
        Log.library.info("imported \(added.count) new (\(knownProblems) with a known problem), \(putBack.count) put back, \(already) already here, \(failed) failed, \(refused.values.reduce(0, +)) can't be developed")
        // More of this batch on the way (from Photos, one at a time): say it when it's done.
        if importsPending == 0 { showImportSummary() }
        return duplicates
    }

    /// Adds a file the app holds itself (e.g. copied out of the Photos library). With
    /// `move`, the file is moved in rather than copied (it's the app's own temporary copy).
    func importOwnedCopy(_ url: URL, move: Bool = false) {
        guard canChange() else { return }
        let originals = LocalData.ownedOriginals
        // Never replace a file already here: two cameras (or two years) can both make an
        // IMG_0001.
        var dest = originals.appendingPathComponent(url.lastPathComponent)
        let stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = originals.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        do {
            if move { try FileManager.default.moveItem(at: url, to: dest) } else { try FileManager.default.copyItem(at: url, to: dest) }
            for duplicate in importRecording([dest], owned: true) { try? FileManager.default.removeItem(at: duplicate) }
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Deletes the app's own copies of these photos' originals (copied out of Photos):
    /// once a photo is deleted for good nothing refers to them. The user's own files, in
    /// Files or on disk, are never touched.
    func deleteOwnedOriginals(_ ids: [String]) {
        let owned = LocalData.ownedOriginals.standardizedFileURL.path
        for id in ids {
            guard let url = originalURL(for: id), url.standardizedFileURL.path.hasPrefix(owned + "/") else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// One-time import of a darktable library. Images are matched by file name inside
    /// `photoFolder` (darktable's paths are from the computer it ran on).
    func importDarktable(library libraryURL: URL, photoFolder: URL) -> DarktableTransfer.ImportResult? {
        var result: DarktableTransfer.ImportResult?
        attempt("Couldn't import the darktable library") {
            try Platform.withAccess(to: libraryURL) { libraryURL in
                try Platform.withAccess(to: photoFolder) { folder in
                    var byName: [String: URL] = [:]
                    if let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) {
                        for case let url as URL in e { byName[url.lastPathComponent] = url }
                    }
                    let lib = try DarktableLibrary(path: libraryURL.path, readOnly: true)
                    result = try DarktableTransfer.importLibrary(lib, into: store, locate: { byName[$0.filename] },
                                                                 locator: Platform.bookmark(for:))
                }
            }
        }
        return result
    }

    /// Writes darktable sidecars next to the originals this device has, keeping anything
    /// else already in them, and says what of the edits they don't have. Returns how many
    /// were written.
    @discardableResult
    func exportDarktableSidecars(for ids: [String]) -> Int {
        var written = 0, incomplete = 0, notes: [String] = []
        attempt("Couldn't write sidecars") {
            for id in ids {
                guard let summary = photos.first(where: { $0.id == id }), let raw = originalURL(for: id) else { continue }
                try Platform.withAccess(to: raw) { raw in
                    let xmp = raw.deletingLastPathComponent()
                        .appendingPathComponent(DarktableTransfer.sidecarName(for: raw, version: summary.info.key.version))
                    let sidecar = try DarktableTransfer.sidecar(for: id, in: store, existing: try? Data(contentsOf: xmp))
                    try sidecar.data.write(to: xmp, options: .atomic)
                    written += 1
                    if !sidecar.notes.isEmpty { incomplete += 1 }
                    for note in sidecar.notes {
                        let text = "\(ModuleRegistry.type(for: note.instance.operation)?.displayName ?? note.instance.operation): \(note.detail)"
                        if !notes.contains(text) { notes.append(text) }
                    }
                }
            }
        }
        if incomplete > 0 {
            toast = Toast(message: "darktable won't show \(incomplete) photos exactly as Lightmill does: \(notes.joined(separator: "; "))",
                          undoable: false, warning: true)
        }
        return written
    }

    /// Moves photos to the trash (kept 30 days, on every device; the files aren't touched).
    func remove(_ ids: [String]) { trash(ids) }

    // MARK: Previews

    /// A photo rendered with its current edit, for grids and culling. Uses the proxy (fast,
    /// and works without the original) unless a bigger image is wanted and the original
    /// is on this device.
    /// A grid thumbnail with the photo's current edit: from the cache when the edit hasn't
    /// changed since it was rendered.
    func thumbnail(for id: String) async -> CGImage? {
        let graph = edit(for: id)
        if LensProfiles.shared.database == nil, lensDownload == nil, lensProfiles != .ready,
           editsNeedLensProfiles(graph), case .none = lensProfiles {
            Task { await ensureLensProfiles() }
        }
        if let hit = thumbnails.object(forKey: id as NSString), hit.graph == graph { return hit.image }
        // Just imported, no proxy made yet: show the file's own embedded preview at once
        // (HEICs and raws carry one; reading it takes milliseconds) rather than decoding the
        // whole original. It isn't cached; when the proxy is ready the rendered thumbnail
        // replaces it (`makeProxy`). In a library that can't be changed none is made.
        if !isReadOnly, (try? store.proxy(Proxy.kind, for: id)) == nil, let local = originalURL(for: id) {
            queueProxy(for: id, bookmark: nil)
            if let quick = await embeddedPreview(local) {
                provisionalThumbnails.insert(id)
                return quick
            }
        }
        guard let image = await preview(for: id) else { return nil }
        thumbnails.setObject(RenderedThumbnail(graph: graph, image: image), forKey: id as NSString,
                             cost: image.bytesPerRow * image.height)
        return image
    }

    func preview(for id: String, maxEdge: Int = 400) async -> CGImage? {
        let graph = edit(for: id)
        let local = originalURL(for: id)
        var decoded: DecodedPhoto?
        if maxEdge <= Proxy.defaultMaxEdge || local == nil, let proxy = await proxy(for: id) {
            decoded = DecodedPhoto(proxy: proxy)
        } else if let local {
            decoded = try? await DecodeQueue.run(priority: .high) {
                try Platform.withAccess(to: local) { try PhotoDecoding.decode($0, DecodeRequest(maxEdge: maxEdge), with: .apple) }
            }
        }
        guard let decoded else { return nil }
        return try? await renderer.renderImage(decoded, graph: graph).0
    }

    /// Downloads the proxies of these photos that aren't on this device yet, so they can
    /// be culled offline. Reports progress as (done, total).
    func makeAvailableOffline(_ ids: [String], progress: @escaping (Int, Int) -> Void) async {
        // Checked by the file being there: decoding each one to find out took 10 s on the
        // main thread for a shoot of 860 photos (the Mac session, 2026-12-10).
        let missing = ids.filter { !proxies.has($0) }
        progress(0, missing.count)
        for (i, id) in missing.enumerated() {
            if Task.isCancelled { return }
            _ = await proxy(for: id)
            progress(i + 1, missing.count)
        }
    }

    // MARK: Proxies

    /// Makes, caches and records a photo's proxy from its original. The upload happens
    /// with the next sync.
    func makeProxy(for id: String, bookmark: Data? = nil) async {
        guard !isReadOnly, let url = bookmark.flatMap({ try? Platform.resolve(bookmark: $0) }) ?? originalURL(for: id) else { return }
        do {
            let (proxy, data, encoding) = try await DecodeQueue.run(.background) { try ProxyCache.make(fromOriginal: url) }
            proxies.save(data, for: id)
            try store.setProxy(ProxyInfo(kind: Proxy.kind, format: Proxy.format(for: encoding), width: proxy.image.width,
                                         height: proxy.image.height,
                                         storageKey: StoredFiles.key(.proxies, photoID: id, name: Proxy.fileName),
                                         contentHash: ContentHash.of(data)), for: id)
            if provisionalThumbnails.remove(id) != nil {
                // The grid showed the file's embedded preview: now the rendered thumbnail.
                thumbnails.removeObject(forKey: id as NSString)
                editsRevision += 1
            }
            cloud.scheduleSoon()
            Log.library.info("proxy made: \(data.count) bytes")
        } catch {
            // No proxy is not an error the user needs to see; it's made again next time.
            Log.library.error("proxy failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// The photo's proxy: from this device's cache, or downloaded if another device made
    /// it. Nil when there isn't one (yet).
    func proxy(for id: String) async -> Proxy? {
        // Reading and decoding the file is off the main thread, so scrolling stays smooth.
        let proxies = proxies
        if let cached = await Task.detached(priority: .userInitiated, operation: { proxies.proxy(id) }).value { return cached }
        guard let record = try? store.proxy(Proxy.kind, for: id),
              let (proxy, data) = await cloud.downloadProxy(record, photoID: id) else { return nil }
        proxies.save(data, for: id)
        return proxy
    }

    // MARK: Originals

    /// This device's copy of the original, if it has one.
    func originalURL(for id: String) -> URL? {
        guard let originals = try? store.originals(for: id) else { return nil }
        for case .device(let device, let locator) in originals where device == deviceID {
            return try? Platform.resolve(bookmark: locator)
        }
        return nil
    }

    /// The original as a local file: this device's copy, a copy downloaded before, or
    /// (paid plan) a fresh download from Lightmill's storage. Nil if none of those exist.
    func fetchOriginal(for id: String) async -> URL? {
        if let local = originalURL(for: id) { return local }
        guard let originals = try? store.originals(for: id) else { return nil }
        for case .cloud(let key) in originals {
            let cached = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(LocalData.folderName + "/Originals", isDirectory: true).appendingPathComponent(key)
            if FileManager.default.fileExists(atPath: cached.path) { return cached }
            guard let data = await cloud.downloadRaw(storageKey: key) else { continue }
            try? FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard (try? data.write(to: cached, options: .atomic)) != nil else { continue }
            return cached
        }
        return nil
    }

    /// Where the original is, for display ("On Studio Mac", "In Dropbox").
    func originalDescription(for id: String) -> String {
        guard let originals = try? store.originals(for: id), !originals.isEmpty else { return String(localized: "Original not available") }
        for o in originals {
            switch o {
            case .device(let device, _) where device == deviceID: return String(localized: "On this device")
            case .cloud: return String(localized: "In Lightmill Cloud")
            case .provider(let name, _): return String(localized: "In \(name.capitalized)", comment: "Where an original is: a storage provider, like Dropbox")
            default: continue
            }
        }
        if case .device(let device, _) = originals[0] {
            let name = (try? store.deviceName(device)) ?? String(localized: "another device")
            return String(localized: "On \(name)", comment: "Where an original is: a device")
        }
        return String(localized: "Elsewhere", comment: "Where an original is")
    }

    // MARK: Ratings and labels

    /// Rates photos, un-rejecting them (rating a photo means keeping it). One undo step.
    func setRating(_ stars: Int, for ids: [String]) {
        attempt("Couldn't rate") {
            try store.undoable(stars == 0 ? String(localized: "Clear Rating", comment: "An undo step") : String(localized: "Rate", comment: "An undo step")) {
                try store.setRating(stars, for: ids)
                try store.setRejected(false, for: ids)
            }
        }
    }

    func setRejected(_ rejected: Bool, for ids: [String]) {
        attempt("Couldn't reject") { try store.setRejected(rejected, for: ids) }
    }

    /// Keeps one photo of those compared and rejects the others. One undo step.
    func keep(_ id: String, rejecting others: [String]) {
        attempt("Couldn't rate") { try store.keep(id, rejecting: others) }
    }

    /// Adds the label to all of the photos, or removes it if they all have it.
    func toggleColorLabel(_ label: Int, for ids: [String]) {
        attempt("Couldn't label") { try store.toggle(.colorLabel(label), on: ids) }
    }

    func labelTitle(_ label: Int) -> String {
        labelNames[label] ?? LightmillStore.colorNames[min(max(label, 0), 4)]
    }

    // MARK: Edits

    /// A photo's edit, for showing it.
    func edit(for id: String) -> EditGraph { (try? store.graph(for: id)) ?? .defaults(isRaw: isRaw(id)) }

    /// A photo's edit with its undo steps, for changing it.
    func document(for id: String) -> EditDocument { (try? store.document(for: id)) ?? EditDocument(isRaw: isRaw(id)) }

    private func isRaw(_ id: String) -> Bool { photo(id)?.info.isRaw ?? true }

    /// Takes in what other devices changed since. Unsaved changes stay.
    func refresh(_ document: inout EditDocument, for id: String) { try? store.refresh(&document, for: id) }

    /// Saves what's changed in a photo's edit, and takes in what other devices changed since.
    func save(_ document: inout EditDocument, for id: String) {
        attempt("Couldn't save the edit") { try store.save(merging: &document, for: id) }
        editsRevision += 1
    }

    // MARK: Copying edits

    /// Copy Edit: a photo's edit, to paste onto others (`EditGraph.paste`).
    func copyEdit(from id: String) {
        copiedEdit = (edit(for: id), id)
        let name = photo(id)?.info.filename ?? String(localized: "this photo")
        toast = Toast(message: "Copied the edit of \(name)", undoable: false)
    }

    /// Paste Edit onto photos not open in Develop (there it goes through the session, so
    /// its undo covers it). The look comes over; framing and the lens stay each photo's.
    func pasteEdit(to ids: [String]) {
        guard let source = copiedEdit?.edit, canChange() else { return }
        var changed = 0
        for id in ids where id != copiedEdit?.photoID {
            let before = document(for: id)
            var after = before
            after.paste(source)
            if after.graph != before.graph { save(&after, for: id); changed += 1 }
        }
        cloud.scheduleSoon()
        toast = Toast(message: changed == 0 ? "Those photos already have that edit" : "Pasted the edit onto \(changed) photos",
                      undoable: false)
    }
}

/// A cached thumbnail and the edit it shows.
final class RenderedThumbnail {
    let graph: EditGraph
    let image: CGImage
    init(graph: EditGraph, image: CGImage) {
        self.graph = graph
        self.image = image
    }
}

extension Library {
    /// A GPU surface for an editor's preview, or nil without Metal (the editor then shows
    /// rendered images instead).
    func makePreviewSurface() -> PreviewSurface? {
        metal.flatMap { PreviewSurface(device: $0.device, queue: $0.commandQueue) }
    }
}
