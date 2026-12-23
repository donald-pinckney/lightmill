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
                try store.save(EditDocument(isRaw: n != 2), for: ids[n - 1])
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
        var edit = try store.document(for: ids[0])
        var exposure = ExposureModule()
        exposure.exposure = 1.5
        edit.change("exposure") { $0.update(exposure) }
        edit.change("local_contrast") { $0.update(LocalContrastModule()) }
        edit.undo()
        try store.save(edit, for: ids[0])

        // Harder edits, each photo named after what's special about its edit.
        var edits = Self.edits.map { ($0.filename, EditDocument(darktable: $0.history, isRaw: PhotoInfo.isRaw(filename: $0.filename))) }
        var wired = EditDocument(isRaw: true)
        wired.change { $0.insert(Node(tool: .exposure, priority: 5, settings: exposure.settings), as: "exposure-0") }
        wired.change { $0.insert(Node(tool: .crop, priority: 7, settings: CropModule().settings), as: "crop-0") }
        wired.undo()
        edits.append(("nodes of its own.RAF", wired))
        for (n, (name, document)) in edits.enumerated() {
            let photo = PhotoInfo(key: PhotoKey(contentHash: String(format: "%016x", 100 + n)), filename: name, captureTime: Date(timeIntervalSince1970: Self.day + Double(n)))
            try store.addPhoto(photo, addedTime: Date(timeIntervalSince1970: Self.day))
            // Undone in a later save, as the apps do: what a step added is a deleted row then.
            var redone = document
            while redone.canRedo { redone.redo() }
            try store.save(redone, for: photo.id)
            try store.save(document, for: photo.id)
        }

        // Synced once, then changed again; and changes from a newer version set aside.
        try await store.sync(with: InMemorySyncServer())
        try store.setLocalSetting("example", "kept")
        try store.setRating(3, for: ids[3])
        try store.apply([
            SyncChange(table: "future_table", key: ["id": .text("x")], values: ["v": .int(1)], clock: "001780100000000000.000000.phone"),
            SyncChange(table: "photos", key: ["id": .text(ids[0])], values: ["future_column": .int(1)], clock: "001780100000000000.000001.phone"),
        ])
    }

    // MARK: Harder edits

    static let edits: [(filename: String, history: EditHistory)] = {
        func with(_ item: HistoryItem, _ change: (inout HistoryItem) -> Void) -> HistoryItem {
            var item = item
            change(&item)
            return item
        }
        func words(_ operation: String, _ version: Int32, _ words: [Float]) -> HistoryItem {
            var w = BlobWriter()
            w.floats(words)
            return HistoryItem(operation: operation, moduleVersion: version, params: w.data)
        }
        /// darktable's blend params, as it writes them for every module.
        func blend(mode: UInt32 = 0, opacity: Float = 100) -> Data {
            var w = BlobWriter()
            w.u32(mode); w.u32(4); w.u32(0x18); w.f32(0); w.f32(opacity)
            for word in 5..<105 { w.u32(word == 8 ? 0 : word == 9 ? 5 : word == 103 ? .max : 0) }
            return w.data
        }
        func shadowsHighlights(_ shadows: Float, _ highlights: Float) -> HistoryItem {
            words("shadhi", 5, [0, 100, shadows, 0, highlights, 0, 50, 100, 50, 0, 0.000001, 1])
        }
        /// The input profile, with its blue mapping on and linear Rec.709 to work in.
        var profile = Data(count: 1044)
        for (offset, value) in [(0, 11), (524, 1), (528, 3)] as [(Int, UInt8)] { profile[offset] = value }

        var bright = ExposureModule(), zones = ToneEqualizerModule(), local = LocalContrastModule(), mixer = ColorEqualizerModule()
        bright.exposure = 1.3
        zones.gains = [1, 0.5, -0.5, 1, 0.3, 0, -1, -0.5, 0.2]
        local.detail = 0.6
        mixer.saturation = [1.5, 0.5, 1, 1.2, 0.8, 1.6, 1, 0.3]
        var grade = ColorBalanceRGBModule(), crop = CropModule(), turned = RotatePerspectiveModule(), light = ColorCalibrationModule(), tone = SigmoidModule.smooth
        grade.vibrance = 0.4; grade.shadows.chroma = 0.2; grade.shadows.hue = 200
        crop.left = 0.1; crop.top = 0.2
        turned.rotation = 3
        light.temperature = 6200; light.x = 0.36; light.y = 0.37
        tone.contrast = 1.9
        let raw = EditHistory.defaults(isRaw: true).items, agx = ToneMappingConversionTests.agx(contrast: 3.5, toe: 2.1), haze = words("hazeremoval", 3, [0.2, 0.3])
        let everyTool = [bright.historyItem(), zones.historyItem(), local.historyItem(), mixer.historyItem(), grade.historyItem(), crop.historyItem(),
                         turned.historyItem(), light.historyItem(), tone.historyItem(), FlipModule(orientation: 6).historyItem(), LensModule().historyItem(),
                         DenoiseModule().historyItem(), SharpenModule().historyItem()]
            .map { with($0) { $0.blendVersion = 14; $0.blendParams = blend(); $0.multiName = "scene-referred default" } }
        let sky = with(bright.historyItem()) { $0.multiPriority = 1; $0.multiName = "Sky"; $0.multiNameHandEdited = true }

        /// `kept`: how many of the items aren't undone.
        func edit(_ name: String, _ items: [HistoryItem], kept: Int? = nil, _ order: ModuleOrder = .v50) -> (String, EditHistory) {
            (name, EditHistory(items: items, end: kept, order: order))
        }
        return [
            edit("every tool.RAF", everyTool),
            edit("agx.RAF", [agx, bright.historyItem()]),
            edit("agx, then tone mapping.RAF", [agx, tone.historyItem()]),
            edit("agx, tone mapping undone.RAF", [agx, bright.historyItem(), tone.historyItem()], kept: 2),
            edit("filmic.RAF", [words("filmicrgb", 6, [1, 2, 3]), local.historyItem()]),
            edit("no tone mapping.RAF", [bright.historyItem(), local.historyItem()]),
            edit("shadows and highlights.RAF", raw + [shadowsHighlights(50, -50), tone.historyItem(), shadowsHighlights(20, -80)]),
            edit("primaries and blue mapping.RAF", raw + [HistoryItem(operation: "colorin", moduleVersion: 7, params: profile, blendVersion: 14, blendParams: blend()),
                                                          words("primaries", 1, [0, 0, 0, 1, 0, 1.153, 0, 1.4])]),
            edit("two exposures in an order of their own.RAF", raw + [sky, mixer.historyItem()], ModuleOrder(version: 0, iopList: "exposure,1,flip,0,sigmoid,0,exposure,0,sharpen,0")),
            edit("legacy order.RAF", raw + [bright.historyItem()], ModuleOrder(version: 1)),
            edit("unknown modules.RAF", raw + [haze, with(haze) { $0.multiPriority = 3 }, HistoryItem(operation: "futuremodule", moduleVersion: 99, params: Data(0..<77), multiName: "x")]),
            edit("unreadable versions.RAF", raw + [with(zones.historyItem()) { $0.moduleVersion = 1 }, with(tone.historyItem()) { $0.moduleVersion = 9 }]),
            edit("blended.RAF", [with(bright.historyItem()) { $0.blendVersion = 14; $0.blendParams = blend(mode: 1, opacity: 30) },
                                 with(mixer.historyItem()) { $0.blendVersion = 14; $0.blendParams = blend(mode: 7, opacity: 70) }]),
            edit("undone.RAF", raw + [bright.historyItem(), with(sky) { $0.multiPriority = 2 }, crop.historyItem(), haze, zones.historyItem()], kept: raw.count + 2),
            edit("all undone.RAF", [bright.historyItem(), crop.historyItem()], kept: 0),
            edit("a camera's.JPG", EditHistory.defaults(isRaw: false).items + [local.historyItem(), tone.historyItem()], ModuleOrder(version: 5, iopList: "")),
        ]
    }()
}
