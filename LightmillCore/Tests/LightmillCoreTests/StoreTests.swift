import XCTest
@testable import LightmillCore

final class StoreTests: XCTestCase {
    /// A device with its own database, and a controllable wall clock.
    final class Device {
        let store: LightmillStore
        var now: Int64
        init(_ name: String, dir: URL, start: Int64 = 1_000_000) throws {
            now = start
            var ref: Device?
            store = try LightmillStore(path: dir.appendingPathComponent("\(name).db").path, device: name, now: { ref!.now })
            ref = self
        }
        func advance(_ ms: Int64 = 10) { now += ms }
    }

    var dir: URL!
    override func setUpWithError() throws { dir = try temporaryDirectory(self) }

    func photo(_ n: Int = 1) -> PhotoInfo {
        PhotoInfo(key: PhotoKey(contentHash: String(format: "%016x", n)), filename: "DSCF\(n).RAF",
                  captureTime: Date(timeIntervalSince1970: 1_780_000_000 + Double(n)), maker: "Fujifilm", model: "X-T5",
                  width: 7728, height: 5152, exposureBias: -0.3, orientation: 6)
    }

    func exposure(_ ev: Float) -> ExposureModule { var m = ExposureModule(); m.exposure = ev; return m }

    // MARK: Local behaviour

    func testPhotosAndFields() throws {
        let d = try Device("mac", dir: dir)
        let p = photo()
        try d.store.addPhoto(p)
        try d.store.addPhoto(p)  // idempotent
        try d.store.setRating(4, for: p.id)
        try d.store.setColorLabels([0, 3], for: p.id)
        try d.store.setMetadata("title", "Skógafoss", for: p.id)
        try d.store.addKeyword(path: ["places", "iceland"], to: [p.id])
        let waterfall = try d.store.addKeyword(path: ["waterfall"], to: [p.id])
        try d.store.removeKeyword(waterfall, from: [p.id])
        let s = try XCTUnwrap(d.store.summary(p.id))
        XCTAssertEqual(s.info, p)
        XCTAssertEqual(s.rating, 4)
        XCTAssertEqual(s.colorLabels, [0, 3])
        XCTAssertFalse(s.rejected)
        XCTAssertEqual(try d.store.metadata("title", for: p.id), "Skógafoss")
        XCTAssertEqual(try d.store.keywordPaths(for: p.id), [["places", "iceland"]])
        XCTAssertEqual(try d.store.photos(minimumRating: 5).count, 0)
        try d.store.removePhoto(p.id)
        XCTAssertTrue(try d.store.photos().isEmpty)
    }

    func testEditKeepsLocalUndoHistory() throws {
        let d = try Device("mac", dir: dir)
        let p = photo()
        try d.store.addPhoto(p)
        var h = EditHistory.sceneReferredDefaults()
        h.update(exposure(1))
        h.update(SigmoidModule())
        h.update(exposure(1.5))
        try d.store.saveEdit(h, for: p.id)
        let loaded = try d.store.edit(for: p.id)
        XCTAssertEqual(loaded, h, "undo steps survive a reload")
        XCTAssertEqual(loaded.settings(ExposureModule.self)?.exposure, 1.5)
    }

    func testOnlyChangedInstancesAreWritten() throws {
        let d = try Device("mac", dir: dir)
        let p = photo()
        try d.store.addPhoto(p)
        var h = EditHistory.sceneReferredDefaults()
        try d.store.saveEdit(h, for: p.id)
        let before = d.store.pendingChangeCount
        h.update(exposure(2))
        try d.store.saveEdit(h, for: p.id)
        XCTAssertEqual(d.store.pendingChangeCount - before, 2, "the changed module, and the photo's edit time")
    }

    func testClockSurvivesReopening() throws {
        var d: LightmillStore? = try LightmillStore(path: dir.appendingPathComponent("a.db").path, device: "a", now: { 5_000 })
        try d!.addPhoto(photo())
        try d!.setRating(1, for: photo().id)
        d = nil
        // Wall clock went backwards (or another device's clock is behind): still ordered.
        let reopened = try LightmillStore(path: dir.appendingPathComponent("a.db").path, device: "a", now: { 1_000 })
        try reopened.setRating(2, for: photo().id)
        XCTAssertEqual(try reopened.summary(photo().id)?.rating, 2)
    }

    // MARK: Sync

    func testTwoDevicesConverge() async throws {
        let server = InMemorySyncServer()
        let mac = try Device("mac", dir: dir), ipad = try Device("ipad", dir: dir, start: 1_000_005)
        let p = photo()
        try mac.store.addPhoto(p)
        try mac.store.saveEdit(.sceneReferredDefaults(), for: p.id)
        try await mac.store.sync(with: server)
        try await ipad.store.sync(with: server)
        XCTAssertEqual(try ipad.store.summary(p.id)?.info, p)
        XCTAssertEqual(try ipad.store.edit(for: p.id).resolved, try mac.store.edit(for: p.id).resolved)

        // Offline on both: the Mac changes exposure and rates; the iPad adds a tone
        // equalizer and labels. Everything survives.
        mac.advance(); ipad.advance()
        var mh = try mac.store.edit(for: p.id); mh.update(exposure(1.2)); try mac.store.saveEdit(mh, for: p.id)
        try mac.store.setRating(5, for: p.id)
        var teq = ToneEqualizerModule(); teq.gains[8] = -1
        var ih = try ipad.store.edit(for: p.id); ih.update(teq); try ipad.store.saveEdit(ih, for: p.id)
        try ipad.store.setColorLabels([2], for: p.id)

        try await mac.store.sync(with: server)
        try await ipad.store.sync(with: server)
        try await mac.store.sync(with: server)

        for d in [mac, ipad] {
            let e = try d.store.edit(for: p.id)
            XCTAssertEqual(e.settings(ExposureModule.self)?.exposure, 1.2)
            XCTAssertEqual(e.settings(ToneEqualizerModule.self)?.gains[8], -1)
            let s = try XCTUnwrap(d.store.summary(p.id))
            XCTAssertEqual(s.rating, 5)
            XCTAssertEqual(s.colorLabels, [2])
        }
        XCTAssertEqual(try mac.store.edit(for: p.id).resolved.sorted { $0.instance.description < $1.instance.description },
                       try ipad.store.edit(for: p.id).resolved.sorted { $0.instance.description < $1.instance.description })
    }

    func testSameFieldLaterChangeWins() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let p = photo()
        try a.store.addPhoto(p); try await a.store.sync(with: server); try await b.store.sync(with: server)
        a.advance(10); try a.store.setRating(2, for: p.id)
        b.advance(20); try b.store.setRating(4, for: p.id)    // later
        // Sync in the "wrong" order: the earlier change arrives at the server last.
        try await b.store.sync(with: server); try await a.store.sync(with: server); try await b.store.sync(with: server)
        XCTAssertEqual(try a.store.summary(p.id)?.rating, 4)
        XCTAssertEqual(try b.store.summary(p.id)?.rating, 4)
    }

    func testDeletionsAndTagsConverge() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let p = photo(), q = photo(2)
        try a.store.addPhoto(p); try a.store.addPhoto(q)
        try a.store.addKeyword(path: ["keep"], to: [p.id])
        let drop = try a.store.addKeyword(path: ["drop"], to: [p.id])
        try await a.store.sync(with: server); try await b.store.sync(with: server)
        b.advance(); try b.store.removeKeyword(drop, from: [p.id]); try b.store.removePhoto(q.id)
        try await b.store.sync(with: server); try await a.store.sync(with: server)
        XCTAssertEqual(try a.store.keywordPaths(for: p.id), [["keep"]])
        XCTAssertEqual(try a.store.photos().map(\.id), [p.id])
    }

    func testRemoteChangesBecomeUndoableSteps() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let p = photo()
        try a.store.addPhoto(p)
        var h = EditHistory.sceneReferredDefaults(); h.update(exposure(1)); try a.store.saveEdit(h, for: p.id)
        try await a.store.sync(with: server); try await b.store.sync(with: server)
        b.advance(); var bh = try b.store.edit(for: p.id); bh.update(exposure(3)); try b.store.saveEdit(bh, for: p.id)
        try await b.store.sync(with: server); try await a.store.sync(with: server)

        var rebased = try a.store.edit(for: p.id)
        XCTAssertEqual(rebased.settings(ExposureModule.self)?.exposure, 3)
        XCTAssertEqual(rebased.items.count, h.items.count + 1, "remote change appended to local history")
        rebased.end -= 1   // undo it
        XCTAssertEqual(rebased.settings(ExposureModule.self)?.exposure, 1)
    }

    func testRemovedModuleOnAnotherDeviceIsRemovedHere() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let p = photo()
        try a.store.addPhoto(p)
        var h = EditHistory.sceneReferredDefaults(); h.update(ToneEqualizerModule()); try a.store.saveEdit(h, for: p.id)
        try await a.store.sync(with: server); try await b.store.sync(with: server)
        b.advance(); var bh = try b.store.edit(for: p.id); bh.end -= 1   // undo the tone equalizer on b
        try b.store.saveEdit(bh, for: p.id)
        try await b.store.sync(with: server); try await a.store.sync(with: server)
        let ah = try a.store.edit(for: p.id)
        XCTAssertFalse(ah.pipe.contains { $0.operation == "toneequal" && $0.enabled })
    }

    func testRemoteChangesAreValidated() throws {
        let d = try Device("a", dir: dir)
        // Unknown tables and columns never reach SQL: they're kept aside (for a newer
        // schema), not applied.
        XCTAssertEqual(try d.store.apply([SyncChange(table: "sqlite_master", key: ["name": .text("x")], values: [:], clock: "1")]), 0)
        XCTAssertEqual(try d.store.apply([SyncChange(table: "photos", key: ["id": .text("x")],
                                                      values: ["filename; DROP TABLE photos": .text("x")], clock: "1")]), 0)
        XCTAssertEqual(d.store.deferredChangeCount, 2)
        XCTAssertTrue(try d.store.db.tableExists("photos"))
        XCTAssertThrowsError(try d.store.apply([SyncChange(table: "photos", key: ["nope": .text("x")], values: [:], clock: "1")]))
    }

    func testServerKeepsTheNewestAndIsIdempotent() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir)
        try a.store.addPhoto(photo())
        try await a.store.sync(with: server)
        let rows = server.rowCount
        try await a.store.sync(with: server)  // nothing new
        XCTAssertEqual(server.rowCount, rows)
        let report = try await a.store.sync(with: server)
        XCTAssertEqual(report.pushed, 0)
    }

    // MARK: Originals and export jobs

    func testExportRequestedOnPhoneRunsOnTheMacWithTheRaw() async throws {
        let server = InMemorySyncServer()
        let mac = try Device("mac", dir: dir), phone = try Device("phone", dir: dir)
        let p = photo()
        try mac.store.addPhoto(p)
        try mac.store.addOriginal(.device(id: "mac", locator: Data("/Volumes/Photos/DSCF1.RAF".utf8)), for: p.id)
        try await mac.store.sync(with: server); try await phone.store.sync(with: server)

        XCTAssertEqual(try phone.store.originals(for: p.id).count, 1)
        phone.advance()
        let jobID = try phone.store.requestExport(of: p.id, settings: Data("jpeg".utf8))
        XCTAssertTrue(try phone.store.exportJobsRunnableHere().isEmpty, "the phone doesn't have the raw")
        try await phone.store.sync(with: server); try await mac.store.sync(with: server)

        let job = try XCTUnwrap(mac.store.exportJobsRunnableHere().first)
        XCTAssertEqual(job.id, jobID)
        mac.advance(); try mac.store.claim(job)
        mac.advance(); try mac.store.complete(job, result: "exports/DSCF1.jpg")
        try await mac.store.sync(with: server); try await phone.store.sync(with: server)
        let done = try XCTUnwrap(phone.store.exportJobs().first)
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.claimedBy, "mac")
        XCTAssertEqual(done.result, "exports/DSCF1.jpg")
    }

    func testOriginalsAndProxies() throws {
        let d = try Device("a", dir: dir)
        let p = photo()
        try d.store.addPhoto(p)
        try d.store.addOriginal(.provider(name: "dropbox", path: "/Photos/DSCF1.RAF"), for: p.id)
        try d.store.addOriginal(.lightmillCloud(storageKey: "u/1/raw/abc"), for: p.id)
        XCTAssertEqual(Set(try d.store.originals(for: p.id)),
                       [.provider(name: "dropbox", path: "/Photos/DSCF1.RAF"), .lightmillCloud(storageKey: "u/1/raw/abc")])
        try d.store.removeOriginal(.lightmillCloud(storageKey: "u/1/raw/abc"), for: p.id)
        XCTAssertEqual(try d.store.originals(for: p.id).count, 1)
        let proxy = ProxyInfo(kind: "proxy512", format: "jxl-f16", width: 512, height: 341, storageKey: "u/1/proxy/abc", contentHash: "ff")
        try d.store.setProxy(proxy, for: p.id)
        XCTAssertEqual(try d.store.proxy("proxy512", for: p.id), proxy)
        try d.store.registerDevice(name: "Studio Mac", platform: "macOS")
        XCTAssertEqual(try d.store.deviceName("a"), "Studio Mac")
    }

    func testSwitchingAccountsUploadsEverything() async throws {
        let first = InMemorySyncServer(cursorKey: "cursor:first"), second = InMemorySyncServer(cursorKey: "cursor:second")
        let d = try Device("d", dir: dir)
        try d.store.addPhoto(photo(1)); try d.store.addPhoto(photo(2)); try d.store.removePhoto(photo(2).id)
        try d.store.setRating(3, for: photo(1).id)
        try await d.store.sync(with: first)
        XCTAssertEqual(d.store.pendingChangeCount, 0)
        try d.store.enqueueEverythingForUpload()
        try await d.store.sync(with: second)
        let other = try Device("other", dir: dir)
        try await other.store.sync(with: second)
        XCTAssertEqual(try other.store.photos().map(\.id), [photo(1).id])
        XCTAssertEqual(try other.store.summary(photo(1).id)?.rating, 3)
        XCTAssertEqual(second.rowCount, first.rowCount, "deletions travel too")
        try d.store.setLocalSetting("lastUser", "u1")
        XCTAssertEqual(try d.store.localSetting("lastUser"), "u1")
    }

    func testPhotosOverTheLimitWaitOnTheDevice() async throws {
        let server = InMemorySyncServer()
        server.photoLimit = 3
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        for n in 1...5 { try a.store.addPhoto(photo(n)); try a.store.setRating(4, for: photo(n).id) }
        let first = try await a.store.sync(with: server)
        XCTAssertEqual(first.rejected, 2)
        XCTAssertEqual(a.store.photosWaitingForRoom, 2)
        XCTAssertEqual(try a.store.photos().count, 5, "the device keeps them")
        try await b.store.sync(with: server)
        XCTAssertEqual(try b.store.photos().count, 3)

        // Still no room: they stay queued.
        _ = try await a.store.sync(with: server)
        XCTAssertEqual(a.store.photosWaitingForRoom, 2)

        // Deleting one makes room for one; upgrading admits the rest.
        a.advance(); try a.store.removePhoto(photo(1).id)
        _ = try await a.store.sync(with: server)
        XCTAssertEqual(a.store.photosWaitingForRoom, 1)
        server.photoLimit = nil
        _ = try await a.store.sync(with: server)
        XCTAssertEqual(a.store.photosWaitingForRoom, 0)
        try await b.store.sync(with: server)
        XCTAssertEqual(Set(try b.store.photos().map(\.id)), Set((2...5).map { photo($0).id }))
        XCTAssertEqual(try b.store.summary(photo(5).id)?.rating, 4)
    }

    func testOwnChangesAreNotSentBack() async throws {
        let server = InMemorySyncServer(pageSize: 2)
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        for n in 1...5 { try a.store.addPhoto(photo(n)) }
        let first = try await a.store.sync(with: server)
        XCTAssertEqual(first.pushed, 5)
        XCTAssertEqual(first.pulled, 0, "a's own rows aren't sent back")
        // b writes one row after a's five; a must page past its own rows to reach it.
        b.advance(); try b.store.setRating(3, for: photo(5).id)
        try await b.store.sync(with: server)
        let second = try await a.store.sync(with: server)
        XCTAssertEqual(second.pulled, 1)
        XCTAssertEqual(try a.store.summary(photo(5).id)?.rating, 3)
    }

    func testPagedPullGetsEverything() async throws {
        let server = InMemorySyncServer(pageSize: 3)
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        for n in 1...10 { try a.store.addPhoto(photo(n)); try a.store.setRating(n % 6, for: photo(n).id) }
        try await a.store.sync(with: server)
        let report = try await b.store.sync(with: server)
        XCTAssertEqual(report.pulled, 20)
        XCTAssertEqual(try b.store.photos().count, 10)
        XCTAssertEqual(try b.store.summary(photo(7).id)?.rating, 1)
    }

    func testSyncValueJSONIsReadable() throws {
        let c = SyncChange(table: "photo_fields", key: ["photo_id": .text("p"), "field": .text("rating")],
                           values: ["value": .int(3), "x": .double(1.5), "b": .blob(Data([1, 2])), "n": .null],
                           clock: "c", deleted: false)
        let json = String(decoding: try JSONEncoder().encode(c), as: UTF8.self)
        XCTAssertTrue(json.contains(#""value":3"#))
        XCTAssertTrue(json.contains(#""x":{"d":1.5}"#))
        XCTAssertTrue(json.contains(#""b":{"b":"AQI="}"#))
        XCTAssertTrue(json.contains(#""n":null"#))
        XCTAssertEqual(try JSONDecoder().decode(SyncChange.self, from: Data(json.utf8)), c)
    }

    func testHLCEncodingSortsLikeClocks() {
        let a = HLC(millis: 9, counter: 5, device: "z"), b = HLC(millis: 10, counter: 0, device: "a")
        XCTAssertLessThan(a.encoded, b.encoded)
        XCTAssertEqual(HLC(encoded: a.encoded), a)
        XCTAssertEqual(HLC(encoded: HLC(millis: 1, device: "dev.with.dots").encoded)?.device, "dev.with.dots")
    }

    func testPhotoKeyIsStableAndContentBased() throws {
        let a = dir.appendingPathComponent("a.raf"), b = dir.appendingPathComponent("copy.raf"), c = dir.appendingPathComponent("c.raf")
        let bytes = Data((0..<300_000).map { UInt8($0 % 241) })
        try bytes.write(to: a); try bytes.write(to: b)
        var changed = bytes; changed[10] ^= 1
        try changed.write(to: c)
        XCTAssertEqual(try PhotoKey.forFile(at: a), try PhotoKey.forFile(at: b))
        XCTAssertNotEqual(try PhotoKey.forFile(at: a), try PhotoKey.forFile(at: c))
    }
}

final class DarktableTransferTests: XCTestCase {
    /// Tags, metadata and location come from darktable's library itself (library.db
    /// and data.db), not only its sidecars.
    func testImportReadsTagsMetadataAndLocationFromTheLibrary() throws {
        let dir = try temporaryDirectory(self)
        let raws = dir.appendingPathComponent("raws")
        try FileManager.default.createDirectory(at: raws, withIntermediateDirectories: true)
        try Data((0..<4000).map { UInt8($0 % 191) }).write(to: raws.appendingPathComponent("IMG_1.CR3"))
        let libURL = dir.appendingPathComponent("library.db")
        let db = try makeDarktableLibrary(at: libURL)
        try db.execute("""
            CREATE TABLE tagged_images (imgid INTEGER, tagid INTEGER, position INTEGER);
            CREATE TABLE meta_data (id INTEGER, key INTEGER, value VARCHAR);
            INSERT INTO images (id, film_id, filename, version, flags, width, height, history_end, orientation, latitude, longitude, altitude)
              VALUES (1, 1, 'IMG_1.CR3', 0, 8 | 2, 6000, 4000, 0, 0, 37.1761, -3.5881, 738.5);
            INSERT INTO tagged_images VALUES (1, 10, 0), (1, 11, 1), (1, 12, 2);
            INSERT INTO meta_data VALUES (1, 2, 'Alhambra'), (1, 3, 'From the Generalife'), (1, 7, '123');
            """)
        let data = try SQLiteDatabase(path: dir.appendingPathComponent("data.db").path, create: true)
        try data.execute("""
            CREATE TABLE tags (id INTEGER PRIMARY KEY, name VARCHAR, synonyms VARCHAR, flags INTEGER);
            INSERT INTO tags VALUES (10, 'places|Spain|Granada', NULL, 0), (11, 'darktable|format|cr3', NULL, 0), (12, 'app|art', NULL, 0);
            """)
        let store = try LightmillStore(path: dir.appendingPathComponent("lightmill.db").path, device: "mac")
        let lib = try DarktableLibrary(path: libURL.path, readOnly: true)
        let result = try DarktableTransfer.importLibrary(lib, into: store) { raws.appendingPathComponent($0.filename) }
        let id = try XCTUnwrap(result.photoIDs[1])
        XCTAssertEqual(Set(try store.keywordPaths(for: id)), [["places", "Spain", "Granada"], ["app", "art"]])
        XCTAssertEqual(try store.metadata("title", for: id), "Alhambra")
        XCTAssertEqual(try store.metadata("description", for: id), "From the Generalife")
        XCTAssertNil(try store.metadata("image id", for: id), "darktable's internal fields stay behind")
        XCTAssertEqual(try store.metadata("location", for: id), "37.1761000,-3.5881000,738.5")
        let s = try XCTUnwrap(store.summary(id))
        XCTAssertTrue(s.rejected); XCTAssertEqual(s.rating, 2)
    }

    func testImportThenExportSidecar() throws {
        let dir = try temporaryDirectory(self)
        let raws = dir.appendingPathComponent("raws")
        try FileManager.default.createDirectory(at: raws, withIntermediateDirectories: true)
        try Data((0..<5000).map { UInt8($0 % 199) }).write(to: raws.appendingPathComponent("DSCF0001.RAF"))
        var tagged = XMPSidecar(); tagged.setTags(["places|iceland|skógafoss", "darktable|format|raf"])
        try tagged.data().write(to: raws.appendingPathComponent("DSCF0001.RAF.xmp"))

        let libURL = dir.appendingPathComponent("library.db")
        let db = try makeDarktableLibrary(at: libURL)
        try db.query("""
            INSERT INTO images (id, film_id, filename, version, flags, width, height, maker_id, model_id, history_end, orientation)
            VALUES (1, 1, 'DSCF0001.RAF', 0, 4, 7728, 5152, 1, 1, 1, 6), (2, 1, 'MISSING.RAF', 0, 0, 1, 1, 1, 1, 0, 0)
            """)
        var e = ExposureModule(); e.exposure = 0.9
        try db.query("INSERT INTO history (imgid, num, module, operation, op_params, enabled, blendop_version, multi_priority, multi_name, multi_name_hand_edited) VALUES (1, 0, 7, 'exposure', ?, 1, 15, 0, '', 0)",
                     [.blob(e.darktableBlob())])
        try db.query("INSERT INTO color_labels VALUES (1, 1)")

        let store = try LightmillStore(path: dir.appendingPathComponent("lightmill.db").path, device: "mac")
        let lib = try DarktableLibrary(path: libURL.path, readOnly: true)
        let result = try DarktableTransfer.importLibrary(lib, into: store) { image in
            let url = raws.appendingPathComponent(image.filename)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        XCTAssertEqual(result.added.count, 1)
        XCTAssertEqual(result.missing.map(\.filename), ["MISSING.RAF"])
        let id = result.added[0]
        let s = try XCTUnwrap(store.summary(id))
        XCTAssertEqual(s.rating, 4)
        XCTAssertEqual(s.colorLabels, [1])
        XCTAssertEqual(s.info.maker, "Fujifilm")
        XCTAssertEqual(s.info.orientation, 6)
        XCTAssertEqual(try store.edit(for: id).settings(ExposureModule.self)?.exposure, 0.9)
        XCTAssertEqual(try store.keywordPaths(for: id), [["places", "iceland", "skógafoss"]])
        XCTAssertEqual(try store.originals(for: id).count, 1)

        // Importing again leaves Lightmill's copy alone.
        let again = try DarktableTransfer.importLibrary(lib, into: store) { raws.appendingPathComponent($0.filename) }
        XCTAssertEqual(again.alreadyPresent, [id])

        // Export: a sidecar darktable can read, keeping what was already in the file.
        try store.setRating(5, for: id)
        let existing = try Data(contentsOf: raws.appendingPathComponent("DSCF0001.RAF.xmp"))
        let out = try XMPSidecar(data: DarktableTransfer.sidecar(for: id, in: store, existing: existing))
        XCTAssertEqual(out.rating, 5)
        XCTAssertEqual(out.colorLabels, [1])
        XCTAssertEqual(out.history.settings(ExposureModule.self)?.exposure, 0.9)
        XCTAssertEqual(out.tags, ["places|iceland|skógafoss"])
    }

    func testSidecarNames() {
        let raw = URL(fileURLWithPath: "/p/DSCF0001.RAF")
        XCTAssertEqual(DarktableTransfer.sidecarName(for: raw, version: 0), "DSCF0001.RAF.xmp")
        XCTAssertEqual(DarktableTransfer.sidecarName(for: raw, version: 2), "DSCF0001_02.RAF.xmp")
    }
}
