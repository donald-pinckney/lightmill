import LightmillTestSupport
import XCTest
@testable import LightmillCore

/// Libraries written by other versions of Lightmill: ones from past versions open and
/// upgrade with everything in them, and ones from newer versions are never changed.
final class SavedLibraryTests: XCTestCase {
    /// One for each released version that stored things differently (`SavedLibraryWriter`
    /// says how they're made).
    static let saved = ["0.1.0-alpha.3", "0.1.0-alpha.4"]
    let ids = SavedLibraryWriter.photoIDs

    var dir: URL!
    override func setUpWithError() throws { dir = try temporaryDirectory(self) }

    /// A copy of a saved library to open.
    func savedLibrary(_ version: String = "0.1.0-alpha.3", name: String = "lightmill") throws -> URL {
        let source = try XCTUnwrap(Bundle.module.url(forResource: version, withExtension: "db", subdirectory: "Fixtures/Libraries"))
        let url = dir.appendingPathComponent(name + ".db")
        try Data(contentsOf: source).write(to: url)
        return url
    }

    /// A library a newer Lightmill has used: its version is higher, and it stores things
    /// this version doesn't know.
    func newerLibrary() throws -> URL {
        let url = try savedLibrary()
        do { _ = try open(url) }
        try FileManager.default.removeItem(atPath: LightmillStore.copyPath(of: url.path, version: 2))
        let db = try SQLiteDatabase(path: url.path)
        try db.execute("""
            CREATE TABLE future_table (id PRIMARY KEY, v, clock TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0);
            ALTER TABLE photos ADD COLUMN future_column;
            PRAGMA user_version = \(LightmillStore.schemaVersion + 1);
            """)
        return url
    }

    func open(_ url: URL, upgrades: [Upgrade] = LightmillStore.upgrades) throws -> LightmillStore {
        try LightmillStore(path: url.path, device: "mac", now: { 1_790_000_000_000 }, upgrades: upgrades)
    }

    /// Everything `SavedLibraryWriter` put in.
    func check(_ s: LightmillStore, line: UInt = #line) throws {
        XCTAssertEqual(try s.photos().map(\.info).filter { $0.maker == "Example" }.sorted { $0.id < $1.id }, [1, 2, 3, 4].map(SavedLibraryWriter.photo), line: line)
        XCTAssertEqual(try s.trashedPhotos().map(\.id), [ids[4]], line: line)
        XCTAssertNil(try s.photo(ids[5]), line: line)
        let first = try XCTUnwrap(s.summary(ids[0]))
        XCTAssertEqual(first.rating, 4, line: line)
        XCTAssertEqual(first.colorLabels, [0, 3], line: line)
        XCTAssertEqual(try s.summary(ids[2])?.rejected, true, line: line)
        XCTAssertEqual(try s.metadata("title", for: ids[0]), "Lighthouse", line: line)
        XCTAssertEqual(try s.metadata("rights", for: ids[0]), "© 2026 Example", line: line)
        XCTAssertEqual(try s.colorLabelNames(), [0: "To print"], line: line)
        XCTAssertEqual(try s.importTemplate().keywords, [["imported"]], line: line)
        XCTAssertEqual(try s.keywordPaths(for: ids[3]), [["imported"], ["places", "coast"]], line: line)

        XCTAssertEqual(try s.albums().map(\.name).sorted(), ["Best", "Coast", "Trips"], line: line)
        XCTAssertEqual(try s.album("album")?.parentID, "folder", line: line)
        XCTAssertEqual(try s.album("album")?.coverPhotoID, ids[0], line: line)
        XCTAssertEqual(try s.photoIDs(inAlbum: "album"), [ids[3], ids[0]], line: line)
        let smart = try XCTUnwrap(s.album("smart")?.query)
        XCTAssertEqual(try s.photos(matching: smart).map(\.id), [ids[0]], line: line)
        XCTAssertEqual(try s.shoots().map(\.name), ["Coast Walk"], line: line)
        let stack = try XCTUnwrap(first.stackID)
        XCTAssertEqual(Set(try s.stackMembers(stack)), [ids[0], ids[1]], line: line)
        XCTAssertEqual(try s.stackCover(stack), ids[0], line: line)

        // Undone to the photo's start, and redone to the end.
        var edit = try s.document(for: ids[0])
        XCTAssertEqual(edit.graph.settings(ExposureModule.self).exposure, 1.5, line: line)
        edit.undo()
        XCTAssertEqual(edit.graph, edit.start, line: line)
        XCTAssertFalse(edit.canUndo, line: line)
        while edit.canRedo { edit.redo() }
        XCTAssertEqual(edit.graph.settings(ExposureModule.self).exposure, 1.5, line: line)
        XCTAssertEqual(try s.graph(for: ids[1]), .defaults(isRaw: false), line: line)
        XCTAssertNotNil(try s.editTime(for: ids[0]), line: line)
        XCTAssertNil(try s.editTime(for: ids[1]), line: line)
        XCTAssertEqual(try s.originals(for: ids[0]), [.device(id: "mac", locator: Data("bookmark 1".utf8))], line: line)
        XCTAssertEqual(try s.proxy("proxy", for: ids[0])?.storageKey, "example/1", line: line)
        XCTAssertEqual(try s.exportJobs().map(\.photoID), [ids[3]], line: line)
        XCTAssertEqual(try s.deviceName("mac"), "Example Mac", line: line)

        // One from before the library was upgraded, and what the upgrade wrote.
        let written = try s.db.query("SELECT (SELECT COUNT(*) FROM edits) + (SELECT COUNT(*) FROM edit_nodes) + (SELECT COUNT(*) FROM edit_links) AS n").first?["n"]?.int
        XCTAssertEqual(s.pendingChangeCount, 1 + Int(written ?? 0), line: line)
        XCTAssertEqual(s.deferredChangeCount, 2, line: line)
        XCTAssertEqual(try s.localSetting("example"), "kept", line: line)
    }

    // MARK: Older libraries

    func testSavedLibrariesOpenWithEverythingInThem() throws {
        for version in Self.saved {
            let url = try savedLibrary(version, name: version)
            let store = try open(url)
            XCTAssertFalse(store.isReadOnly)
            XCTAssertEqual(try store.db.userVersion(), LightmillStore.schemaVersion)
            try check(store)
            // And it's still a library that can be changed.
            try store.setRating(5, for: ids[1])
            XCTAssertEqual(try store.summary(ids[1])?.rating, 5)
        }
    }

    func testOpeningALibraryAgainChangesNothing() throws {
        let url = try savedLibrary()
        do { _ = try open(url) }
        let once = try Data(contentsOf: url)
        do { try check(try open(url)) }
        XCTAssertEqual(try Data(contentsOf: url), once)
    }

    /// The steps make exactly the tables and columns the store writes, whether the library
    /// is new or from a past version.
    func testUpgradesMakeTodaysLibrary() throws {
        XCTAssertEqual(LightmillStore.upgrades.map(\.version), Array(2...LightmillStore.schemaVersion))
        func shape(_ s: LightmillStore) throws -> [String: Set<String>] {
            var out: [String: Set<String>] = [:]
            for r in try s.db.query("SELECT type, name FROM sqlite_master WHERE name NOT LIKE 'sqlite_%'") {
                let name = r["name"]?.string ?? ""
                out[name] = r["type"]?.string == "table" ? try s.db.columns(of: name) : []
            }
            return out
        }
        let new = try shape(try open(dir.appendingPathComponent("new.db")))
        for t in LightmillStore.tables.values {
            XCTAssertEqual(new[t.name], Set(t.keys + t.values + ["clock", "deleted"]), t.name)
        }
        for version in Self.saved {
            XCTAssertEqual(try shape(try open(try savedLibrary(version, name: version))), new, version)
        }
    }

    func testUpgradeStepsRunOnceInOrder() throws {
        var ran: [Int] = []
        let steps = LightmillStore.upgrades + [
            Upgrade(version: 4) { s in ran.append(4); try s.db.execute("ALTER TABLE photos ADD COLUMN extra") },
            Upgrade(version: 5) { s in ran.append(5); try s.db.execute("UPDATE photos SET extra = 'x'") },
        ]
        let url = try savedLibrary()
        for _ in 0..<2 {
            let s = try open(url, upgrades: steps)
            XCTAssertEqual(ran, [4, 5])
            XCTAssertEqual(try s.db.userVersion(), 5)
            XCTAssertEqual(try s.db.query("SELECT DISTINCT extra FROM photos").map { $0["extra"] }, [.text("x")])
            try check(s)
        }
    }

    /// Set-aside changes are applied with the last step, in its transaction: were they
    /// applied after it, an app that quit in between would never apply them.
    func testChangesSetAsideAreAppliedByTheLastStep() throws {
        let url = try savedLibrary()
        do {
            let s = try open(url)
            let change = SyncChange(table: "settings", key: ["key": .text("late")], values: ["value": .text("yes")], clock: "001789000000000000.000000.phone")
            try s.db.query("INSERT INTO sync_deferred (change) VALUES (?)", [.blob(try JSONEncoder().encode(change))])
        }
        let s = try open(url, upgrades: LightmillStore.upgrades + [Upgrade(version: 4) { _ in }])
        XCTAssertEqual(try s.setting("late"), "yes")
        XCTAssertEqual(s.deferredChangeCount, 2, "the others still don't fit")
    }

    /// Each step is a transaction: the one that fails is undone, and those before it stay.
    func testAFailedStepLeavesTheVersionBeforeIt() throws {
        let url = try savedLibrary()
        let steps = LightmillStore.upgrades + [Upgrade(version: 4) { s in
            try s.db.execute("ALTER TABLE photos ADD COLUMN extra; DELETE FROM albums; DROP TABLE keywords")
            try s.db.execute("INSERT INTO no_such_table VALUES (1)")
        }]
        XCTAssertThrowsError(try open(url, upgrades: steps)) { error in
            guard case StoreError.upgradeFailed(from: 3, let reason) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(reason.contains("no_such_table"), reason)
        }
        let s = try open(url)
        XCTAssertEqual(try s.db.userVersion(), 3)
        XCTAssertFalse(try s.db.columns(of: "photos").contains("extra"))
        try check(s)
    }

    // MARK: Version 3: edits as graphs

    /// The rows of these tables, one JSON object a line.
    func rows(_ url: URL, _ tables: [String]) throws -> String {
        let db = try SQLiteDatabase(path: url.path, readOnly: true)
        return try tables.flatMap { table in
            try db.query("SELECT * FROM \(table)").map { "\"\(table)\": " + (try json($0.mapValues { SyncValue($0) })) }.sorted()
        }.joined(separator: "\n") + "\n"
    }
    static let edits = ["edits", "edit_nodes", "edit_links"], oldEdits = ["module_instances", "photo_pipe", "local_history"]

    /// Two devices upgrading the same library have to get the same rows, whichever version of
    /// Lightmill each upgrades with. If this fails because import changed, don't replace the
    /// files: `convertModulesToGraphs` needs its own copy of what import did.
    func testUpgradedEditsArePinned() throws {
        for version in Self.saved {
            var upgraded: [String] = []
            for (device, time) in [("mac", 1_790_000_000_000), ("phone", 1_800_000_000_000)] as [(String, Int64)] {
                let url = try savedLibrary(version, name: version + device), old = try rows(url, Self.oldEdits)
                do { _ = try LightmillStore(path: url.path, device: device, now: { time }) }
                XCTAssertEqual(try rows(url, Self.oldEdits), old, "an older app still reads these")
                upgraded.append(try rows(url, Self.edits))
            }
            XCTAssertEqual(upgraded[0], upgraded[1])
            XCTAssertFalse(upgraded[0].contains("edit_links"))
            try XCTAssertPinned(upgraded[0], "Libraries/\(version).upgraded.jsonl")
        }
    }

    /// The same pictures, sidecars and undo steps, for every kind of edit.
    func testUpgradedEditsAreAsTheyWere() throws {
        for version in Self.saved {
            let store = try open(try savedLibrary(version, name: version))
            let photos = try store.db.query("SELECT id, filename FROM photos WHERE deleted = 0")
            XCTAssertEqual(photos.count, version == "0.1.0-alpha.3" ? 5 : 21)
            for photo in photos {
                XCTAssertEqual(try UpgradeCheck.problems(photo["id"]!.string!, in: store), [], "\(version): \(photo["filename"]!.string!)")
            }
            // Those made here have nothing of darktable's left.
            for id in ids.prefix(5) {
                let nodes = try store.db.query("SELECT imported FROM edit_nodes WHERE photo_id = ? UNION SELECT imported FROM edits WHERE photo_id = ?", [.text(id), .text(id)])
                XCTAssertEqual(nodes, [["imported": .null]])
            }
        }
    }

    /// A version 2 library with these edits, as alpha 4 stored them.
    func version2Library(_ edits: [(photo: PhotoInfo, history: EditHistory)]) throws -> URL {
        let url = dir.appendingPathComponent("made-up.db"), store = try open(url, upgrades: Array(LightmillStore.upgrades.prefix(1)))
        let modules = LightmillStore.Table(name: "module_instances", keys: ["photo_id", "operation", "multi_priority"],
                                           values: ["module_version", "enabled", "params", "blend_version", "blend_params", "multi_name", "multi_name_hand_edited"])
        let pipe = LightmillStore.Table(name: "photo_pipe", keys: ["photo_id"], values: ["order_version", "iop_list"])
        try store.db.transaction {
            for (photo, history) in edits {
                try store.addPhoto(photo)
                let id = SyncValue.text(photo.id)
                for item in history.resolved {
                    try store.upsert(SyncChange(table: modules.name, key: ["photo_id": id, "operation": .text(item.operation), "multi_priority": .int(Int64(item.multiPriority))], values: [
                        "module_version": .int(Int64(item.moduleVersion)), "enabled": .int(item.enabled ? 1 : 0), "params": .blob(item.params),
                        "blend_version": .int(Int64(item.blendVersion)), "blend_params": .blob(item.blendParams), "multi_name": .text(item.multiName),
                        "multi_name_hand_edited": .int(item.multiNameHandEdited ? 1 : 0)], clock: store.clock.tick().encoded), into: modules)
                }
                try store.upsert(SyncChange(table: pipe.name, key: ["photo_id": id], values: [
                    "order_version": .int(Int64(history.order.version)), "iop_list": history.order.iopList.map(SyncValue.text) ?? .null], clock: store.clock.tick().encoded), into: pipe)
                try store.db.query("INSERT INTO local_history (photo_id, history) VALUES (?, ?)", [.text(photo.id), .blob(try JSONEncoder().encode(history))])
            }
        }
        return url
    }

    func testEveryKindOfEditIsUpgraded() throws {
        var random = SeededRandom(133), edits = DarktableGraphTests.histories
        for n in 0..<200 {
            var history = DarktableGraphTests.history(&random, renders: true)
            if n % 3 == 0 { history.end = Int.random(in: 0...history.items.count, using: &random) }
            edits.append(("random \(n)", history))
        }
        let photos = edits.indices.map { PhotoInfo(key: PhotoKey(contentHash: String(format: "%016x", $0)), filename: $0 % 5 == 4 ? "\($0).JPG" : "\($0).RAF") }
        let store = try open(try version2Library(zip(photos, edits.map(\.history)).map { ($0, $1) }))
        for (photo, edit) in zip(photos, edits) { XCTAssertEqual(try UpgradeCheck.problems(photo.id, in: store), [], edit.name) }
    }

    /// A photo deleted for good stays deleted, and so does a tool that was taken out.
    func testWhatWasDeletedStaysDeleted() throws {
        let url = try savedLibrary("0.1.0-alpha.4"), store = try open(url)
        XCTAssertFalse(try store.hasEdit(ids[5]))
        XCTAssertEqual(try store.db.query("SELECT DISTINCT deleted FROM edit_nodes WHERE photo_id = ?", [.text(ids[5])]), [["deleted": .int(1)]])
        let undone = try XCTUnwrap(store.db.query("SELECT id FROM photos WHERE filename = 'undone.RAF'").first?["id"]?.string)
        XCTAssertEqual(try store.db.query("SELECT node_id FROM edit_nodes WHERE photo_id = ? AND deleted = 1 ORDER BY node_id", [.text(undone)]).compactMap { $0["node_id"]?.string },
                       ["crop", "darktable.hazeremoval", "tone_equalizer"])
    }

    // MARK: The copy from before

    func testAnUpgradeKeepsACopyOfTheOldLibrary() throws {
        let url = try savedLibrary(), files = FileManager.default
        let old = try rows(url, ["photos", "photo_fields", "sync_outbox"] + Self.oldEdits)
        do { _ = try open(url) }
        let copy = URL(fileURLWithPath: LightmillStore.copyPath(of: url.path, version: 2))
        XCTAssertEqual(copy.lastPathComponent, "lightmill-version-2.db")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: dir.path).sorted(), ["lightmill-version-2.db", "lightmill.db"])
        XCTAssertEqual(try SQLiteDatabase(path: copy.path, readOnly: true).userVersion(), 2)
        XCTAssertEqual(try rows(copy, ["photos", "photo_fields", "sync_outbox"] + Self.oldEdits), old)
        // Opening it again leaves it, and the next upgrade puts its own in its place.
        let before = try Data(contentsOf: copy)
        do { _ = try open(url) }
        XCTAssertEqual(try Data(contentsOf: copy), before)
        do { _ = try open(url, upgrades: LightmillStore.upgrades + [Upgrade(version: 4) { _ in }]) }
        XCTAssertEqual(try files.contentsOfDirectory(atPath: dir.path).sorted(), ["lightmill-version-3.db", "lightmill.db"])
        // A new library has nothing to copy.
        do { _ = try open(dir.appendingPathComponent("new.db")) }
        XCTAssertFalse(files.fileExists(atPath: LightmillStore.copyPath(of: dir.appendingPathComponent("new.db").path, version: 0)))
        // One that's tried again after a failure takes the place of the last try's.
        let again = try savedLibrary(name: "again")
        try Data("junk".utf8).write(to: URL(fileURLWithPath: LightmillStore.copyPath(of: again.path, version: 2)))
        do { _ = try open(again) }
        XCTAssertEqual(try SQLiteDatabase(path: LightmillStore.copyPath(of: again.path, version: 2), readOnly: true).userVersion(), 2)
    }

    /// Whether it stops half way or runs out of space, the library is as it was.
    func testAnUpgradeThatFailsLeavesTheLibraryAsItWas() throws {
        let real = LightmillStore.upgrades[1]
        func upgrades(_ run: @escaping (LightmillStore) throws -> Void) -> [Upgrade] { [LightmillStore.upgrades[0], Upgrade(version: 3, run: run)] }
        let failures: [(name: String, upgrades: [Upgrade], error: StoreError)] = [
            ("half way", upgrades { try real.run($0); throw StoreError.notFound("x") }, .upgradeFailed(from: 2, reason: "x not found")),
            ("out of space", upgrades { s in
                let pages = try s.db.query("PRAGMA page_count").first?["page_count"]?.int ?? 0
                try s.db.execute("PRAGMA max_page_count = \(pages + 5)")
                try real.run(s)
            }, .noRoomToUpgrade),
        ]
        let tables = ["photos", "photo_fields", "albums", "keywords", "sync_outbox"] + Self.oldEdits
        for failure in failures {
            let url = try savedLibrary("0.1.0-alpha.4", name: failure.name), before = try rows(url, tables)
            XCTAssertThrowsError(try open(url, upgrades: failure.upgrades), failure.name) { XCTAssertEqual($0 as? StoreError, failure.error) }
            do {
                let db = try SQLiteDatabase(path: url.path, readOnly: true)
                XCTAssertEqual(try db.userVersion(), 2)
                XCTAssertFalse(try db.tableExists("edits"))
            }
            XCTAssertEqual(try rows(url, tables), before)
            try check(try open(url))
        }
        // No copy, no upgrade.
        let folder = dir.appendingPathComponent("full"), url = folder.appendingPathComponent("lightmill.db")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("lightmill-version-2.db.unfinished/x"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try savedLibrary(), to: url)
        let before = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        XCTAssertThrowsError(try open(url)) {
            guard case StoreError.upgradeFailed(from: 2, _)? = $0 as? StoreError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    // MARK: Newer libraries

    func testANewerLibraryCanBeReadButNotChanged() async throws {
        let url = try newerLibrary()
        let before = try Data(contentsOf: url)
        do {
            let s = try open(url)
            XCTAssertTrue(s.isReadOnly)
            try check(s)

            let edit = try s.document(for: ids[0])
            let coast = try XCTUnwrap(try s.allKeywords().first { $0.name == "coast" }).id
            let imported = try XCTUnwrap(try s.allKeywords().first { $0.name == "imported" }).id
            let shoot = try XCTUnwrap(try s.shoots().first).id, stack = try XCTUnwrap(try s.stackID(of: ids[0]))
            let job = try XCTUnwrap(try s.exportJobs().first)
            let cull = try CullSession(store: s, photoIDs: ids)
            let change = SyncChange(table: "settings", key: ["key": .text("a")], values: ["value": .text("b")], clock: "001790000000000000.000000.phone")
            let one = [ids[0]]
            let writes: [(String, () throws -> Void)] = [
                ("add a photo", { try s.addPhoto(SavedLibraryWriter.photo(9)) }),
                ("finish an import", { try s.finishImport(one, sourceFolder: nil) }),
                ("delete a photo", { try s.removePhoto(one[0]) }),
                ("empty the trash", { try s.emptyTrash(olderThan: 0) }),
                ("empty the trash at launch", { try s.emptyTrash() }),
                ("trash", { try s.trash(one) }), ("put back", { try s.restore([self.ids[4]]) }),
                ("rate one", { try s.setRating(1, for: one[0]) }), ("rate", { try s.setRating(1, for: one) }),
                ("reject", { try s.setRejected(true, for: one) }), ("label", { try s.setColorLabel(1, true, for: one) }),
                ("name a label", { try s.setColorLabelName(1, "x") }),
                ("details", { try s.setMetadata("title", "x", for: one[0]) }),
                ("import template", { try s.setImportTemplate(ImportTemplate()) }),
                ("edit", { try s.save(EditDocument(isRaw: true), for: one[0]) }), ("save the same edit", { try s.save(edit, for: one[0]) }),
                ("add a keyword", { try s.addKeyword(path: ["new"], to: one) }), ("remove a keyword", { try s.removeKeyword(coast, from: one) }),
                ("make a keyword", { try s.createKeyword("new") }),
                ("rename a keyword", { try s.renameKeyword(coast, to: "x") }), ("move a keyword", { try s.moveKeyword(coast, under: nil) }),
                ("merge keywords", { try s.mergeKeyword(coast, into: imported) }), ("delete a keyword", { try s.deleteKeyword(coast) }),
                ("make an album", { try s.createAlbum("x") }), ("rename an album", { try s.renameAlbum("album", to: "x") }),
                ("smart album", { try s.setQuery(PhotoQuery(), forSmartAlbum: "smart") }), ("cover", { try s.setCover(nil, forAlbum: "album") }),
                ("move an album", { try s.moveAlbum("album", into: nil) }), ("delete an album", { try s.deleteAlbum("album") }),
                ("add to an album", { try s.addPhotos([self.ids[2]], toAlbum: "album") }), ("remove from an album", { try s.removePhotos(one, fromAlbum: "album") }),
                ("reorder an album", { try s.movePhotos(one, inAlbum: "album", before: self.ids[3]) }),
                ("make a shoot", { try s.createShoot("x") }), ("rename a shoot", { try s.renameShoot(shoot, to: "x") }),
                ("set a shoot", { try s.setShoot(shoot, for: one) }),
                ("stack", { try s.stack([self.ids[2], self.ids[3]]) }), ("unstack", { try s.unstack(stack) }),
                ("take out of a stack", { try s.removeFromStack(one) }), ("stack cover", { try s.setStackCover(self.ids[1]) }),
                ("apply mode", { try s.toggle(.rating(2), on: one) }), ("cull", { try cull.decide(.reject) }),
                ("original", { try s.addOriginal(.cloud(storageKey: "x"), for: one[0]) }),
                ("remove an original", { try s.removeOriginal(.cloud(storageKey: "x"), for: one[0]) }),
                ("proxy", { try s.setProxy(ProxyInfo(kind: "p", format: "f", width: 1, height: 1, storageKey: "k", contentHash: "h"), for: one[0]) }),
                ("export request", { try s.requestExport(of: one[0], settings: Data()) }), ("claim an export", { try s.claim(job) }),
                ("finish an export", { try s.complete(job, result: "x") }), ("fail an export", { try s.fail(job, reason: "x") }),
                ("register the device", { try s.registerDevice(name: "x", platform: "x") }),
                ("sync's changes", { try s.apply([change]) }), ("queue everything", { try s.enqueueEverythingForUpload() }),
                ("local setting", { try s.setLocalSetting("a", "b") }), ("clear a local setting", { try s.setLocalSetting("example", nil) }),
                ("setting", { try s.setSetting("a", "b") }),
                // Whatever goes round the store's own methods.
                ("SQL", { try s.db.execute("DELETE FROM photos") }), ("the version", { try s.db.execute("PRAGMA user_version = 2") }),
                ("a table", { try s.db.execute("CREATE TABLE t (x)") }),
            ]
            for (what, write) in writes {
                XCTAssertThrowsError(try write(), what) { XCTAssertEqual($0 as? StoreError, .newerLibrary, "\(what): \($0)") }
            }

            let server = InMemorySyncServer()
            do {
                try await s.sync(with: server)
                XCTFail("synced")
            } catch { XCTAssertEqual(error as? StoreError, .newerLibrary) }
            XCTAssertEqual(server.rowCount, 0, "nothing is pushed")

            XCTAssertFalse(s.canUndo)
            try check(s)
        }
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["lightmill.db"], "no journal left behind")
    }

    /// A newer version may use SQLite's write-ahead log, and may have quit before the log
    /// was moved into the library. Closing the library normally does that; here it must
    /// neither happen nor lose what's in the log.
    func testANewerLibrarysWriteAheadLogIsLeftAlone() throws {
        let url = try newerLibrary(), crashed = dir.appendingPathComponent("crashed.db")
        do {
            let db = try SQLiteDatabase(path: url.path)
            try db.execute("PRAGMA journal_mode = WAL; UPDATE photo_fields SET value = 'In the log' WHERE field = 'meta.title'")
            for suffix in ["", "-wal"] {
                try FileManager.default.copyItem(atPath: url.path + suffix, toPath: crashed.path + suffix)
            }
        }
        let before = try Data(contentsOf: crashed), log = try Data(contentsOf: URL(fileURLWithPath: crashed.path + "-wal"))
        XCTAssertFalse(log.isEmpty)
        for _ in 0..<2 {
            let s = try open(crashed)
            XCTAssertTrue(s.isReadOnly)
            XCTAssertEqual(try s.metadata("title", for: ids[0]), "In the log")
            XCTAssertThrowsError(try s.setRating(1, for: ids[0])) { XCTAssertEqual($0 as? StoreError, .newerLibrary) }
        }
        XCTAssertEqual(try Data(contentsOf: crashed), before)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: crashed.path + "-wal")), log)
    }

    /// A newer version that crashed in the middle of a change: SQLite has to undo the
    /// unfinished change before anyone can read the library, and then it's read-only.
    func testANewerLibraryWithAnUnfinishedChangeOpens() throws {
        let url = try newerLibrary(), crashed = dir.appendingPathComponent("crashed.db")
        let before = try Data(contentsOf: url)
        do {
            let db = try SQLiteDatabase(path: url.path)
            // A tiny cache, so the unfinished change reaches the file.
            try db.execute("PRAGMA cache_spill = 1; PRAGMA cache_size = 1; BEGIN IMMEDIATE; UPDATE photo_fields SET value = zeroblob(20000); DELETE FROM albums")
            for suffix in ["", "-journal"] {
                try FileManager.default.copyItem(atPath: url.path + suffix, toPath: crashed.path + suffix)
            }
            try db.execute("ROLLBACK")
        }
        XCTAssertNotEqual(try Data(contentsOf: crashed), before, "the test needs the change to have reached the file")
        let s = try open(crashed)
        XCTAssertTrue(s.isReadOnly)
        XCTAssertTrue(s.db.readOnly, "opened again without write access")
        try check(s)
        XCTAssertFalse(FileManager.default.fileExists(atPath: crashed.path + "-journal"))
    }
}
