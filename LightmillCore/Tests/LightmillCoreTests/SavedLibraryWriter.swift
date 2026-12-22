import XCTest
@testable import LightmillCore

/// Writes the small library kept in Fixtures/Libraries for each released version that
/// stores things differently, so `SavedLibraryTests` can check it still opens with
/// everything in it. Everything in it is invented.
///
/// It has to be written by that version's own code, so this isn't run here: after
/// releasing a version with a new `LightmillStore.schemaVersion`,
///
///     tools/save-library.sh v0.1.0-alpha.5
///
/// builds that tag with this file added to its tests, and saves what it writes. So this
/// file uses only what that version has; when a version stores something new, add it here
/// first. Libraries already saved are never written again.
final class SavedLibraryWriter: XCTestCase {
    static let photoIDs = (1...6).map { photo($0).id }
    static let day = 1_780_000_000.0  // 2026-05-28

    static func photo(_ n: Int) -> PhotoInfo {
        PhotoInfo(key: PhotoKey(contentHash: String(format: "%016x", n)), filename: n == 2 ? "SAMPLE_1.JPG" : "SAMPLE_\(n).RAF",
                  captureTime: Date(timeIntervalSince1970: day + Double(n == 2 ? 1 : n) * 60), maker: "Example", model: "Example One",
                  lens: "Example 35mm F2", width: 6000, height: 4000, exposureBias: 0.3, orientation: 0)
    }

    func testWriteLibrary() async throws {
        guard let path = ProcessInfo.processInfo.environment["LIGHTMILL_SAVE_LIBRARY"] else {
            throw XCTSkip("Only tools/save-library.sh runs this")
        }
        var time = Int64(Self.day * 1000) + 86_400_000
        let store = try LightmillStore(path: path, device: "mac", now: { time += 1; return time })
        let ids = Self.photoIDs
        try store.registerDevice(name: "Example Mac", platform: "macOS", at: Date(timeIntervalSince1970: Self.day))
        var template = ImportTemplate()
        template.creator = "Example Photographer"
        template.rights = "© {year} Example"
        template.keywords = [["imported"]]
        try store.setImportTemplate(template)

        // An import: a shoot, and a RAW+JPEG pair stacked.
        try store.withoutUndo {
            for n in 1...6 {
                try store.addPhoto(Self.photo(n), addedTime: Date(timeIntervalSince1970: Self.day + 3600))
                try store.addOriginal(.device(id: "mac", locator: Data("bookmark \(n)".utf8)), for: ids[n - 1])
                try store.saveEdit(.defaults(isRaw: n != 2), for: ids[n - 1])
            }
            try store.finishImport(ids, sourceFolder: "/Example/Coast Walk")
        }
        try store.setProxy(ProxyInfo(kind: "proxy", format: "example", width: 1500, height: 1000, storageKey: "example/1", contentHash: "00"), for: ids[0])

        // Marks, details, keywords and albums.
        try store.setRating(4, for: ids[0])
        try store.setColorLabels([0, 3], for: ids[0])
        try store.setRejected(true, for: ids[2])
        try store.setMetadata("title", "Lighthouse", for: ids[0])
        try store.setColorLabelName(0, "To print")
        try store.addKeyword(path: ["places", "coast"], to: [ids[0], ids[3]])
        let folder = try store.createAlbum("Trips", kind: .folder, id: "folder")
        let album = try store.createAlbum("Coast", in: folder, id: "album")
        try store.addPhotos([ids[3], ids[0]], toAlbum: album)
        try store.setCover(ids[0], forAlbum: album)
        try store.createAlbum("Best", kind: .smart, query: PhotoQuery(all: [.rating(min: 4, max: 5)]), id: "smart")
        try store.trash([ids[4]])
        try store.removePhoto(ids[5])
        try store.requestExport(of: ids[3], settings: Data("{}".utf8), id: "export", at: Date(timeIntervalSince1970: Self.day))

        // An edit with an undone step, which only this device's history has.
        var edit = try store.edit(for: ids[0])
        var exposure = ExposureModule()
        exposure.exposure = 1.5
        edit.update(exposure)
        edit.update(SharpenModule())
        edit.end -= 1
        try store.saveEdit(edit, for: ids[0])

        // Synced once, then changed again; and changes from a newer version set aside.
        try await store.sync(with: InMemorySyncServer())
        try store.setLocalSetting("example", "kept")
        try store.setRating(3, for: ids[3])
        try store.apply([
            SyncChange(table: "future_table", key: ["id": .text("x")], values: ["v": .int(1)], clock: "001780100000000000.000000.phone"),
            SyncChange(table: "photos", key: ["id": .text(ids[0])], values: ["future_column": .int(1)], clock: "001780100000000000.000001.phone"),
        ])
    }
}
