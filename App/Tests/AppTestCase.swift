import ImageIO
import LightmillApple
import LightmillCore
import LightmillTestSupport
import SQLite3
import XCTest

/// A test of the app's own code (`App/Shared/Model`), on a library of its own in a temporary
/// folder. `tools/app-tests.sh` runs these; there's no app and no window.
///
/// They can't touch the user's library, settings or account: `LocalData`, which knows where
/// those are, isn't built into them, and a `Library` has to be told its place. In case something
/// finds a folder by itself, the script gives them another home folder, and they don't run
/// without it. Settings are in memory. Nor do they use the network.
@MainActor
class AppTestCase: XCTestCase {
    private(set) var folder: URL!
    private(set) var place: LibraryPlace!
    private(set) var library: Library!
    private var photosMade = 0

    override func setUp() async throws {
        continueAfterFailure = false
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        for home in [NSHomeDirectory(), URL.applicationSupportDirectory.path, URL.cachesDirectory.path, URL.documentsDirectory.path] {
            let path = URL(fileURLWithPath: home).resolvingSymlinksInPath().path
            guard path.hasPrefix(temporary), path != temporary else { throw NotIsolated(home: home) }
        }
        URLProtocol.registerClass(NoNetwork.self)
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-app-test-\(UUID().uuidString)")
        place = try makePlace("library")
        library = try Library(in: place)
        XCTAssert(library.cloud is LocalOnlyCloud)
        XCTAssertEqual(place.defaults.string(forKey: "deviceID"), library.deviceID)
        continueAfterFailure = true
    }

    override func tearDown() async throws {
        guard folder != nil else { return }
        // Work that's still running can use the library's files.
        weak var last = library
        library = nil
        try await until("the library is let go of") { last == nil }
        XCTAssertEqual(NoNetwork.asked, [], "the network was used")
        try FileManager.default.removeItem(at: folder)
    }

    struct NotIsolated: LocalizedError {
        var home: String
        var errorDescription: String? { "\(home) isn't temporary, so these tests could reach the user's own library. Run them with tools/app-tests.sh." }
    }

    func makePlace(_ name: String) throws -> LibraryPlace {
        func make(_ path: String) throws -> URL {
            let url = folder.appendingPathComponent(name).appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        return LibraryPlace(support: try make("Support"), proxies: try make("Proxies"), lensProfiles: try make("LensProfiles"),
                            ownedOriginals: try make("Originals"), downloadedOriginals: try make("Downloaded"),
                            defaults: Settings())
    }

    // MARK: Waiting

    /// Waits for something to become true, however busy the Mac is (a proxy is made at low
    /// priority, which can take 20 s then). The time is only so that a test of something that
    /// never happens ends.
    func until(_ what: String, _ isTrue: () throws -> Bool, line: UInt = #line) async throws {
        let end = ContinuousClock.now + .seconds(300)
        while try !isTrue() {
            guard ContinuousClock.now < end else { throw NeverHappened(what: what, line: line) }
            try await Task.sleep(for: .milliseconds(2))
        }
    }
    struct NeverHappened: LocalizedError {
        var what: String, line: UInt
        var errorDescription: String? { "waited in vain (line \(line)): \(what)" }
    }

    // MARK: Photos

    /// The picture of every photo here is wider than high, and its file says to turn it: a portrait.
    enum Kind: CaseIterable { case jpeg, raw }

    /// Makes a photo, no two alike, imports it as the Mac app does, and waits for its proxy.
    func addPhoto(_ kind: Kind = .jpeg) async throws -> PhotoSummary {
        photosMade += 1
        let n = photosMade, url = folder.appendingPathComponent("portrait \(n).\(kind == .raw ? "dng" : "jpg")")
        switch kind {
        case .raw:
            var dng = SyntheticDNG()
            (dng.width, dng.height, dng.orientation) = (900, 600, 6)
            dng.scene = { x, y in SIMD3(0.1 + 0.3 * Double(x) / 900, 0.1 + 0.3 * Double(y) / 600, 0.1 + 0.01 * Double(n)) }
            try dng.data().write(to: url)
        case .jpeg:
            let c = CGContext(data: nil, width: 1500, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.setFillColor(red: 0.7, green: 0.4, blue: 0.2, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 1500, height: 1000))
            c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); c.fill(CGRect(x: 40, y: 150, width: 200, height: 100 + 20 * n))
            let file = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
            CGImageDestinationAddImage(file, c.makeImage()!, [kCGImagePropertyOrientation: 6] as CFDictionary)
            XCTAssert(CGImageDestinationFinalize(file))
        }
        await library.importFilesInBackground([url])
        let photo = try XCTUnwrap(library.photos.first { $0.info.filename == url.lastPathComponent }, library.lastError ?? "not imported")
        try await until("the proxy is made") { try library.store.proxy(Proxy.kind, for: photo.id) != nil && library.proxies.has(photo.id) }
        return photo
    }

    /// What of a photo is on this device.
    enum Source: CaseIterable { case original, originalAndProxy, proxy, neither }

    func keep(_ source: Source, of photo: PhotoSummary) throws {
        if source == .original || source == .neither { try FileManager.default.removeItem(at: library.proxies.url(photo.id)) }
        if source == .proxy || source == .neither { try FileManager.default.removeItem(at: try XCTUnwrap(library.originalURL(for: photo.id))) }
    }

    /// Opens a photo as the editor does, and waits until it's shown.
    func open(_ photo: PhotoSummary) async throws -> EditSession {
        let session = EditSession(photo: photo, library: library)
        await session.load()
        try await until("the photo is shown") { session.hasPreview && session.hasOriginal }
        XCTAssertNil(session.error)
        return session
    }

    /// Whether the size of what the preview shows is that of a portrait.
    func isPortrait(_ session: EditSession, _ slot: PreviewSurface.Slot = .edited) throws -> Bool {
        let size = try XCTUnwrap(XCTUnwrap(session.surface, "no Metal here").imageSize(slot))
        return size.y > size.x
    }

    func control(_ id: String) throws -> EditControl { try XCTUnwrap(EditControls.control(id)) }

    // MARK: Another device, or version

    /// Another device's library, with all this one has.
    func otherDevice(_ server: InMemorySyncServer) async throws -> LightmillStore {
        let other = try LightmillStore(path: folder.appendingPathComponent("other.db").path, device: "other")
        _ = try await library.store.sync(with: server)
        _ = try await other.sync(with: server)
        return other
    }

    /// Changes the library's file behind its back, as another version would have written it.
    func execute(_ sql: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(database.path, &db) == SQLITE_OK, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            return XCTFail(String(cString: sqlite3_errmsg(db)))
        }
    }
    var database: URL { place.support.appendingPathComponent("lightmill.db") }

    /// Closes the library and opens it again, as the next launch does.
    func reopenLibrary(after change: () throws -> Void = {}) async throws {
        weak var last = library
        library = nil
        try await until("the library is let go of") { last == nil }
        try change()
        library = try Library(in: place)
    }
}

/// Settings in memory. The system keeps any others in the user's real home folder, whatever the
/// home folder is for this process.
private final class Settings: UserDefaults {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

/// Refuses every request, and remembers it.
private final class NoNetwork: URLProtocol {
    nonisolated(unsafe) static var asked: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        DispatchQueue.main.async { [request] in Self.asked.append("\(request)") }
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}
