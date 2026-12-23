import XCTest
import LightmillTestSupport
@testable import LightmillCore

final class OrganisationTests: XCTestCase {
    typealias Device = StoreTests.Device

    var dir: URL!
    override func setUpWithError() throws { dir = try temporaryDirectory(self) }

    func photo(_ n: Int, name: String? = nil, at t: Double? = nil, model: String = "X-T5", lens: String? = "XF23mm") -> PhotoInfo {
        PhotoInfo(key: PhotoKey(contentHash: String(format: "%016x", n)), filename: name ?? "DSCF\(n).RAF",
                  captureTime: Date(timeIntervalSince1970: t ?? 1_780_000_000 + Double(n) * 60), maker: "Fujifilm", model: model,
                  lens: lens, width: 7728, height: 5152)
    }

    /// A device with `n` photos, ids returned in capture order.
    func device(_ name: String = "mac", photos n: Int = 0) throws -> (Device, [String]) {
        let d = try Device(name, dir: dir)
        var ids: [String] = []
        for i in 0..<n { let p = photo(i); try d.store.addPhoto(p); ids.append(p.id) }
        return (d, ids)
    }

    func ids(_ s: LightmillStore, _ q: PhotoQuery) throws -> [String] { try s.photos(matching: q).map(\.id) }

    // MARK: Fractional index

    func testFractionalIndexStaysOrderedAndShort() {
        var keys = [FractionalIndex.first]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            let i = Int.random(in: 0...keys.count, using: &rng)
            let k = FractionalIndex.between(i > 0 ? keys[i - 1] : nil, i < keys.count ? keys[i] : nil)
            if i > 0 { XCTAssertLessThan(keys[i - 1], k) }
            if i < keys.count { XCTAssertLessThan(k, keys[i]) }
            keys.insert(k, at: i)
        }
        XCTAssertEqual(keys, keys.sorted())
        XCTAssertEqual(Set(keys).count, keys.count)

        // Appending or prepending one at a time stays short.
        var last: String?
        for _ in 0..<10_000 { let k = FractionalIndex.after(last); if let last { XCTAssertLessThan(last, k) }; last = k }
        XCTAssertLessThanOrEqual(last!.count, 4)
        var first: String?
        for _ in 0..<10_000 { let k = FractionalIndex.before(first); if let first { XCTAssertLessThan(k, first) }; first = k }
        XCTAssertLessThanOrEqual(first!.count, 4)
        XCTAssertEqual(FractionalIndex.keys(3906, between: nil, nil).last, "bzz")  // 62 two-character keys, then 62² three-character ones

        // Many keys squeezed between two neighbours.
        let batch = FractionalIndex.keys(500, between: "a0", "a1")
        XCTAssertEqual(batch, batch.sorted())
        XCTAssertEqual(Set(batch).count, 500)
        XCTAssertTrue(batch.allSatisfy { $0 > "a0" && $0 < "a1" })
        XCTAssertLessThanOrEqual(batch.map(\.count).max()!, 5)
        // Repeatedly inserting at the same spot grows, but slowly.
        var hi = "a1"
        for _ in 0..<100 { let k = FractionalIndex.between("a0", hi); XCTAssertTrue(k > "a0" && k < hi); hi = k }
        XCTAssertLessThanOrEqual(hi.count, 25)
        // Equal neighbours (from concurrent inserts) don't crash.
        XCTAssertGreaterThan(FractionalIndex.between("a5", "a5"), "a5")
    }

    // MARK: Keywords

    func testKeywordsAreObjectsWithStableIDs() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        let reyk = try s.addKeyword(path: ["Places", "Iceland", "Reykjavík"], to: [p[0]])
        // Same path, different case and spacing: same keyword.
        XCTAssertEqual(try s.addKeyword(path: ["places", " ICELAND ", "reykjavík"], to: [p[1]]), reyk)
        XCTAssertEqual(try s.allKeywords().count, 3)
        XCTAssertEqual(try s.keywordPaths(for: p[1]), [["Places", "Iceland", "Reykjavík"]])

        // Rename: one row, every photo sees it, the id stays.
        let iceland = try XCTUnwrap(s.keywordPath(reyk).dropLast().last?.id)
        try s.renameKeyword(iceland, to: "Ísland")
        XCTAssertEqual(try s.keywordPaths(for: p[0]), [["Places", "Ísland", "Reykjavík"]])
        // Creating "Iceland" again is a new keyword, not the renamed one.
        let newIceland = try s.ensureKeyword(path: ["Places", "Iceland"])
        XCTAssertNotEqual(newIceland, iceland)
        XCTAssertThrowsError(try s.renameKeyword(newIceland, to: "ísland")) { XCTAssertEqual($0 as? StoreError, .duplicateName("ísland")) }

        // Move, with a cycle check.
        let places = try XCTUnwrap(s.keywordPath(iceland).first?.id)
        XCTAssertThrowsError(try s.moveKeyword(places, under: reyk)) { XCTAssertEqual($0 as? StoreError, .wouldCreateCycle) }
        try s.moveKeyword(reyk, under: nil)
        XCTAssertEqual(try s.keywordPaths(for: p[0]), [["Reykjavík"]])

        // A keyword filter matches descendants.
        try s.moveKeyword(reyk, under: iceland)
        XCTAssertEqual(Set(try ids(s, PhotoQuery(all: [.keyword(places)]))), [p[0], p[1]])

        // Delete takes the subtree and its links.
        try s.deleteKeyword(iceland)
        XCTAssertEqual(try s.keywordPaths(for: p[0]), [])
        XCTAssertEqual(Set(try s.allKeywords().map(\.name)), ["Places", "Iceland"])
    }

    func testKeywordMerge() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        let a = try s.addKeyword(path: ["Animals", "Dog"], to: [p[0]])
        let dogs = try s.addKeyword(path: ["Dogs"], to: [p[1]])
        try s.addKeyword(path: ["Dogs", "Puppy"], to: [p[2]])
        let animalsDogPuppy = try s.ensureKeyword(path: ["Animals", "Dog", "Puppy"])
        try s.mergeKeyword(dogs, into: a)
        XCTAssertNil(try s.keyword(dogs))
        XCTAssertEqual(try s.keywordPaths(for: p[1]), [["Animals", "Dog"]])
        // Same-named children merge too.
        XCTAssertEqual(try s.keywordPaths(for: p[2]), [["Animals", "Dog", "Puppy"]])
        XCTAssertEqual(try s.keywords(for: p[2]).map(\.id), [animalsDogPuppy])
    }

    func testKeywordSuggestions() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        try s.addKeyword(path: ["Places", "Iceland", "Reykjavík"], to: [p[0]])
        try s.addKeyword(path: ["Reykjanes Peninsula"], to: [p[0], p[1], p[2]])
        try s.addKeyword(path: ["Birds", "Great Auk"], to: [p[0]])
        try s.addKeyword(path: ["Stockholm"], to: [])
        let reyk = try s.suggestKeywords("reyk").map { $0.map(\.name) }
        // Both start with "reyk"; the more used one first. Their ancestors don't match.
        XCTAssertEqual(reyk, [["Reykjanes Peninsula"], ["Places", "Iceland", "Reykjavík"]])
        // A word inside the name, then an ancestor's name.
        XCTAssertEqual(try s.suggestKeywords("auk").map { $0.last!.name }, ["Great Auk"])
        XCTAssertEqual(try s.suggestKeywords("ice").map { $0.last!.name }, ["Iceland", "Reykjavík"])
        XCTAssertEqual(try s.suggestKeywords("ockh").map { $0.last!.name }, ["Stockholm"])
        XCTAssertEqual(try s.suggestKeywords("  "), [])
    }

    func testDevicesCreatingTheSameKeywordOfflineConverge() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let p = photo(1), q = photo(2)
        try a.store.addPhoto(p); try b.store.addPhoto(q)
        let ka = try a.store.addKeyword(path: ["Places", "Iceland"], to: [p.id])
        b.advance()
        let kb = try b.store.addKeyword(path: ["places", "iceland"], to: [q.id])
        XCTAssertEqual(ka, kb)
        for _ in 0..<2 { try await a.store.sync(with: server); try await b.store.sync(with: server) }
        for s in [a.store, b.store] {
            XCTAssertEqual(try s.allKeywords().count, 2)
            XCTAssertEqual(Set(try ids(s, PhotoQuery(all: [.keyword(ka)]))), [p.id, q.id])
        }
        // The later write's spelling wins, the same on both.
        XCTAssertEqual(try a.store.keyword(ka)?.name, try b.store.keyword(ka)?.name)
    }

    // MARK: Albums

    func testAlbumsFoldersAndOrder() throws {
        let (d, p) = try device(photos: 5)
        let s = d.store
        let trips = try s.createAlbum("Trips", kind: .folder)
        let iceland = try s.createAlbum("Iceland", in: trips)
        let norway = try s.createAlbum("Norway", in: trips)
        XCTAssertEqual(try s.albums(in: trips).map(\.name), ["Iceland", "Norway"])
        XCTAssertThrowsError(try s.createAlbum("x", in: iceland)) { XCTAssertEqual($0 as? StoreError, .wrongKind("only folders can hold albums")) }
        XCTAssertThrowsError(try s.moveAlbum(trips, into: trips)) { XCTAssertEqual($0 as? StoreError, .wouldCreateCycle) }
        try s.moveAlbum(norway, into: trips, before: iceland)
        XCTAssertEqual(try s.albums(in: trips).map(\.name), ["Norway", "Iceland"])

        try s.addPhotos([p[3], p[1], p[3], p[0]], toAlbum: iceland)
        XCTAssertEqual(try s.photoIDs(inAlbum: iceland), [p[3], p[1], p[0]])
        try s.addPhotos([p[1], p[4]], toAlbum: iceland)  // p1 already there: stays put
        XCTAssertEqual(try s.photoIDs(inAlbum: iceland), [p[3], p[1], p[0], p[4]])
        try s.movePhotos([p[4], p[0]], inAlbum: iceland, before: p[3])
        XCTAssertEqual(try s.photoIDs(inAlbum: iceland), [p[0], p[4], p[3], p[1]])
        try s.movePhotos([p[0]], inAlbum: iceland, before: nil)
        XCTAssertEqual(try s.photoIDs(inAlbum: iceland), [p[4], p[3], p[1], p[0]])
        XCTAssertEqual(try s.photos(inAlbum: iceland).map(\.id), [p[4], p[3], p[1], p[0]])

        // A folder's photos are its albums' photos.
        try s.addPhotos([p[2]], toAlbum: norway)
        XCTAssertEqual(Set(try s.photos(inAlbum: trips).map(\.id)), Set(p))
        XCTAssertEqual(try s.albums(containing: p[1]).map(\.name), ["Iceland"])

        // Deleting the folder deletes its albums, never photos.
        try s.deleteAlbum(trips)
        XCTAssertEqual(try s.albums(), [])
        XCTAssertEqual(try s.photos().count, 5)
        XCTAssertEqual(try s.albums(containing: p[1]), [])
    }

    func testConcurrentAlbumEditsBothSurvive() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let ps = (0..<6).map { photo($0) }
        for p in ps { try a.store.addPhoto(p) }
        let album = try a.store.createAlbum("Picks")
        try a.store.addPhotos([ps[0].id, ps[1].id, ps[2].id], toAlbum: album)
        try await a.store.sync(with: server); try await b.store.sync(with: server)

        // Offline: a adds two and moves one to the front; b adds one and removes one.
        a.advance(); b.advance(20)
        try a.store.addPhotos([ps[3].id, ps[4].id], toAlbum: album)
        try a.store.movePhotos([ps[2].id], inAlbum: album, before: ps[0].id)
        try b.store.addPhotos([ps[5].id], toAlbum: album)
        try b.store.removePhotos([ps[1].id], fromAlbum: album)
        for _ in 0..<2 { try await a.store.sync(with: server); try await b.store.sync(with: server) }

        let onA = try a.store.photoIDs(inAlbum: album), onB = try b.store.photoIDs(inAlbum: album)
        XCTAssertEqual(onA, onB)
        XCTAssertEqual(Set(onA), Set([ps[0], ps[2], ps[3], ps[4], ps[5]].map(\.id)))
        XCTAssertEqual(onA.first, ps[2].id)
    }

    // MARK: Queries and smart albums

    func testQueryFilters() throws {
        let (d, p) = try device(photos: 6)
        let s = d.store
        try s.setRating(3, for: [p[0], p[1]])
        try s.setRating(5, for: [p[2]])
        try s.setRejected(true, for: [p[3]])
        try s.setColorLabel(2, true, for: [p[0], p[4]])
        try s.setMetadata("title", "Skógafoss at dawn", for: p[5])
        try s.addKeyword(path: ["waterfall"], to: [p[1]])
        try s.addOriginal(.device(id: s.deviceID, locator: Data()), for: p[0])
        try s.addOriginal(.device(id: "other", locator: Data()), for: p[1])
        try s.addOriginal(.cloud(storageKey: "k"), for: p[2])

        XCTAssertEqual(try ids(s, PhotoQuery(all: [.rating(min: 3, max: 5)])), [p[0], p[1], p[2]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.rejected(true)])), [p[3]])
        XCTAssertEqual(try ids(s, .unmarked), [p[4], p[5]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.colorLabel(2)])), [p[0], p[4]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.colorLabel(1)])), [])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("skóga")])), [p[5]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("WATERF")])), [p[1]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("DSCF3")])), [p[3]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("100%")])), [])  // % isn't a wildcard
        // Words from their start: not the middle of a word, not a file's extension.
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("foss")])), [])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("dawn")])), [p[5]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("raf")])), [])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("3")])), [p[3]], "a number anywhere in the file name")
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.hasKeywords(true)])), [p[1]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.camera("fujifilm x-t5")])).count, 6)
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.lens("23mm")])).count, 6)
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.originalOnThisDevice(true)])), [p[0]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.originalInCloud(true)])), [p[2]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.not(.originalOnThisDevice(true)), .rating(min: 1, max: 5)])), [p[1], p[2]])
        let t0 = try XCTUnwrap(s.photo(p[2])?.captureTime)
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.captured(from: t0, to: t0.addingTimeInterval(120))])), [p[2], p[3]])

        // One level of "any of": (3 stars or rejected) and green.
        let q = PhotoQuery(all: [.colorLabel(2)], any: [[.rating(min: 3, max: 3), .rejected(true)]])
        XCTAssertEqual(try ids(s, q), [p[0]])
        XCTAssertEqual(try s.count(matching: q), 1)

        // Sorting.
        XCTAssertEqual(try ids(s, PhotoQuery(sort: .captureTime, descending: true)), p.reversed())
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.rating(min: 1, max: 5)], sort: .rating, descending: true)).first, p[2])
    }

    func testRelativeDatesAndEditedState() throws {
        let (d, p) = try device(photos: 2)
        let s = d.store
        d.now = Int64((1_780_000_000 + 10 * 86_400) * 1000)
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.capturedInLast(days: 30)])), p)
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.capturedInLast(days: 5)])), [])

        // Saving Lightmill's defaults (as import does) isn't an edit; changing them is;
        // going back to the defaults clears it.
        try s.save(EditDocument(isRaw: true), for: p[0])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.edited(true)])), [])
        try s.edit(p[0]) { $0.update(TestGraphs.bright) }
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.edited(true)])), [p[0]])
        XCTAssertNotNil(try s.editTime(for: p[0]))
        try s.save(EditDocument(isRaw: true), for: p[0])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.edited(true)])), [])
    }

    func testSmartAlbumsNestAndStopAtCycles() throws {
        let (d, p) = try device(photos: 4)
        let s = d.store
        try s.setRating(4, for: [p[0], p[1]])
        let picks = try s.createAlbum("Picks")
        try s.addPhotos([p[1], p[2]], toAlbum: picks)
        let good = try s.createAlbum("Good", kind: .smart, query: PhotoQuery(all: [.rating(min: 4, max: 5)]))
        // Good photos that are also in Picks.
        let both = try s.createAlbum("Good picks", kind: .smart, query: PhotoQuery(all: [.album(good), .album(picks)]))
        XCTAssertEqual(try s.photos(inAlbum: both).map(\.id), [p[1]])
        // Not in any album.
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.inAnyAlbum(false)])), [p[0], p[3]])

        // A smart album that refers to itself matches nothing instead of looping.
        let loop = try s.createAlbum("Loop", kind: .smart, query: PhotoQuery(all: [.rating(min: 4, max: 5)]))
        try s.setQuery(PhotoQuery(any: [[.album(loop), .album(picks)]]), forSmartAlbum: loop)
        XCTAssertEqual(try s.photos(inAlbum: loop).map(\.id), [p[1], p[2]])
        XCTAssertThrowsError(try s.addPhotos([p[0]], toAlbum: good))
        XCTAssertThrowsError(try s.createAlbum("x", kind: .smart))
    }

    func testSmartAlbumDefinitionsSyncAndEvaluateLocally() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let p = photo(1), q = photo(2)
        try a.store.addPhoto(p); try a.store.addPhoto(q)
        try a.store.addOriginal(.device(id: "a", locator: Data()), for: p.id)
        try b.store.addOriginal(.device(id: "b", locator: Data()), for: q.id)
        // "Originals on this device" means something different on each device.
        let here = try a.store.createAlbum("On this device", kind: .smart, query: PhotoQuery(all: [.originalOnThisDevice(true)]))
        for _ in 0..<2 { try await a.store.sync(with: server); try await b.store.sync(with: server) }
        XCTAssertEqual(try a.store.photos(inAlbum: here).map(\.id), [p.id])
        XCTAssertEqual(try b.store.photos(inAlbum: here).map(\.id), [q.id])
        XCTAssertEqual(try b.store.album(here)?.query, PhotoQuery(all: [.originalOnThisDevice(true)]))
    }

    // MARK: Shoots, stacks, trash

    func testShootNames() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let d = { (s: String) in ISO8601DateFormatter().date(from: s + "T12:00:00Z")! }
        XCTAssertEqual(LightmillStore.defaultShootName(sourceFolder: "/Volumes/Card/2026-06 Iceland", captureDates: [], calendar: cal), "2026-06 Iceland")
        XCTAssertEqual(LightmillStore.defaultShootName(sourceFolder: "/Volumes/X/DCIM/100_FUJI", captureDates: [d("2026-11-22")], calendar: cal), "22 Nov 2026")
        XCTAssertEqual(LightmillStore.defaultShootName(sourceFolder: nil, captureDates: [d("2026-11-22"), d("2026-11-20")], calendar: cal), "20–22 Nov 2026")
        XCTAssertEqual(LightmillStore.defaultShootName(sourceFolder: "Downloads", captureDates: [d("2026-10-30"), d("2026-11-02")], calendar: cal), "30 Oct – 2 Nov 2026")
        XCTAssertEqual(LightmillStore.defaultShootName(sourceFolder: nil, captureDates: [d("2025-12-30"), d("2026-01-02")], calendar: cal), "30 Dec 2025 – 2 Jan 2026")
        XCTAssertEqual(LightmillStore.defaultShootName(sourceFolder: nil, captureDates: [], calendar: cal), "Import")
    }

    /// Capture times are the camera's clock stored as if UTC, so the shoot's name and the
    /// rights year come from that clock, as the library's date headings do, whatever this
    /// device's time zone. Evening photos were named a day late east of UTC (#23).
    func testImportDatesFollowTheCamerasClock() throws {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        NSTimeZone.default = TimeZone(identifier: "Asia/Singapore")!   // UTC+8
        let d = try Device("mac", dir: dir)
        // 31 Dec 2025 at 22:00 on the camera.
        let p = photo(1, at: ISO8601DateFormatter().date(from: "2025-12-31T22:00:00Z")!.timeIntervalSince1970)
        try d.store.addPhoto(p)
        var t = ImportTemplate()
        t.rights = "© {year} Ana Lee"
        try d.store.setImportTemplate(t)
        let shoot = try XCTUnwrap(d.store.finishImport([p.id], sourceFolder: nil))
        XCTAssertEqual(try d.store.shoots().first { $0.id == shoot }?.name, "31 Dec 2025")
        XCTAssertEqual(try d.store.metadata("rights", for: p.id), "© 2025 Ana Lee")
    }

    /// A capture time is shown as the camera's clock had it, whatever this device's time
    /// zone (#24).
    func testCaptureTimesShowTheCamerasClock() {
        let saved = NSTimeZone.default
        defer { NSTimeZone.default = saved }
        NSTimeZone.default = TimeZone(identifier: "Asia/Singapore")!   // UTC+8
        let taken = ISO8601DateFormatter().date(from: "2025-01-15T18:20:00Z")!
        let text = LightmillStore.captureTimeText(taken, locale: Locale(identifier: "en_US"))
        XCTAssertTrue(text.contains("Jan 15, 2025"), text)
        XCTAssertTrue(text.contains("6:20"), text)
    }

    /// The import template fills in creator, rights and keywords on new photos, leaves
    /// what a photo already has, syncs as a setting, and can be switched off.
    func testImportTemplate() throws {
        let d = try Device("mac", dir: dir)
        let s = d.store
        var t = ImportTemplate()
        t.creator = "Ana Lee"
        t.rights = "© {year} Ana Lee"
        t.keywords = ImportTemplate.keywords(fromText: "Places › Spain,  travel , | ")
        XCTAssertEqual(t.keywords, [["Places", "Spain"], ["travel"]])
        XCTAssertEqual(t.keywordsText, "Places › Spain, travel")
        try s.setImportTemplate(t)
        XCTAssertEqual(try s.importTemplate(), t)

        let a = photo(1, at: 1_700_000_000), b = photo(2, at: 1_600_000_000)   // 2023, 2020
        for p in [a, b] { try s.addPhoto(p) }
        try s.setMetadata("creator", "Someone Else", for: b.id)
        try s.finishImport([a.id, b.id], sourceFolder: "/x/Granada")
        XCTAssertEqual(try s.metadata("creator", for: a.id), "Ana Lee")
        XCTAssertEqual(try s.metadata("creator", for: b.id), "Someone Else", "a photo's own creator stays")
        XCTAssertEqual(try s.metadata("rights", for: a.id), "© 2023 Ana Lee")
        XCTAssertEqual(try s.metadata("rights", for: b.id), "© 2020 Ana Lee")
        XCTAssertEqual(Set(try s.keywordPaths(for: a.id)), [["Places", "Spain"], ["travel"]])
        XCTAssertFalse(s.canUndo, "imports aren't undo steps")

        // Off: nothing added.
        t.enabled = false
        try s.setImportTemplate(t)
        let c = photo(3)
        try s.addPhoto(c)
        try s.finishImport([c.id], sourceFolder: nil)
        XCTAssertNil(try s.metadata("creator", for: c.id))
        XCTAssertEqual(try s.keywordPaths(for: c.id), [])
        XCTAssertTrue(ImportTemplate().isEmpty)
    }

    func testImportMakesAShootAndStacksRawJpegPairs() throws {
        let d = try Device("mac", dir: dir)
        let s = d.store
        let raw = photo(1, name: "DSCF0001.RAF", at: 1000), jpg = photo(2, name: "DSCF0001.JPG", at: 1000.5)
        let lone = photo(3, name: "DSCF0002.RAF", at: 1010), late = photo(4, name: "DSCF0002.JPG", at: 1100)
        for p in [raw, jpg, lone, late] { try s.addPhoto(p) }
        let shoot = try XCTUnwrap(s.finishImport([raw, jpg, lone, late].map(\.id), sourceFolder: "/x/Iceland"))
        XCTAssertFalse(s.canUndo, "imports aren't undo steps")
        XCTAssertEqual(try s.shoots().map(\.name), ["Iceland"])
        XCTAssertEqual(try s.shoots().first?.photoCount, 4)
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.shoot(shoot)])).count, 4)

        let stack = try XCTUnwrap(s.stackID(of: raw.id))
        XCTAssertEqual(try s.stackID(of: jpg.id), stack)
        XCTAssertNil(try s.stackID(of: lone.id), "taken 90 s apart: not a pair")
        XCTAssertEqual(try s.stackCover(stack), raw.id)
        let collapsed = try s.photos(matching: PhotoQuery(), collapseStacks: true)
        XCTAssertEqual(collapsed.map(\.id), [raw.id, lone.id, late.id])
        XCTAssertEqual(collapsed.first?.stackSize, 2)

        // Merge shoots.
        let other = try s.createShoot("Other")
        try s.setShoot(other, for: [lone.id])
        try s.mergeShoot(other, into: shoot)
        XCTAssertEqual(try s.shoots().map(\.photoCount), [4])

        // Deleting a shoot moves its photos to the Trash; it then has none to show, and
        // they come back with Put Back (#33).
        XCTAssertEqual(try s.shootPhotos(shoot), [raw, jpg, lone, late].map(\.id).sorted())
        try s.trash(try s.shootPhotos(shoot))
        XCTAssertEqual(try s.shootPhotos(shoot), [])
        XCTAssertEqual(try s.shoots().first { $0.id == shoot }?.photoCount, 0)
        try s.restore([raw.id])
        XCTAssertEqual(try s.shootPhotos(shoot), [raw.id])
    }

    func testStacks() throws {
        let (d, p) = try device(photos: 5)
        let s = d.store
        let st = try s.stack([p[0], p[1], p[2]], cover: p[1])
        XCTAssertEqual(try s.stackMembers(st), [p[0], p[1], p[2]])
        XCTAssertEqual(try s.photos(matching: PhotoQuery(), collapseStacks: true).map(\.id), [p[1], p[3], p[4]])
        // Stacking photos with a stacked one joins that stack.
        XCTAssertEqual(try s.stack([p[3], p[2]]), st)
        XCTAssertEqual(try s.stackMembers(st).count, 4)
        XCTAssertEqual(try s.stackCover(st), p[1])
        // The cover leaving picks another; one photo left dissolves the stack.
        try s.removeFromStack([p[1]])
        XCTAssertEqual(try s.stackCover(st), p[0])
        try s.removeFromStack([p[0], p[2]])
        XCTAssertNil(try s.stackID(of: p[3]))
        XCTAssertThrowsError(try s.stack([p[0]]))
    }

    func testTrash() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        let album = try s.createAlbum("A")
        try s.addPhotos(p, toAlbum: album)
        try s.trash([p[1]])
        XCTAssertEqual(try s.photos().map(\.id), [p[0], p[2]])
        XCTAssertEqual(try s.photoIDs(inAlbum: album), [p[0], p[2]])
        XCTAssertEqual(try s.trashedPhotos().map(\.id), [p[1]])
        XCTAssertNotNil(try s.summary(p[1]))
        try s.restore([p[1]])
        XCTAssertEqual(try s.photos().count, 3)

        try s.trash([p[0]])
        d.advance(29 * 86_400_000)
        XCTAssertEqual(try s.emptyTrash(), [])
        d.advance(2 * 86_400_000)
        XCTAssertEqual(try s.emptyTrash(), [p[0]])
        XCTAssertNil(try s.photo(p[0]))
        XCTAssertEqual(try s.trashedPhotos().count, 0)
    }

    func testDateGrouping() throws {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let (d, _) = try device()
        let t = { (s: String) in ISO8601DateFormatter().date(from: s)!.timeIntervalSince1970 }
        try d.store.addPhoto(photo(1, at: t("2025-12-31T23:00:00Z")))
        try d.store.addPhoto(photo(2, at: t("2026-01-01T08:00:00Z")))
        try d.store.addPhoto(photo(3, at: t("2026-01-01T09:00:00Z")))
        try d.store.addPhoto(PhotoInfo(key: PhotoKey(contentHash: "undated"), filename: "x.raf"))
        let photos = try d.store.photos()
        XCTAssertEqual(DateGrouping.group(photos, by: .year, calendar: cal).map(\.photoIDs.count), [1, 2, 1])
        let days = DateGrouping.group(photos, by: .day, calendar: cal)
        XCTAssertEqual(days.map(\.photoIDs.count), [1, 2, 1])
        XCTAssertNil(days.last?.start)
        XCTAssertEqual(DateGrouping.group(photos, by: .month, calendar: cal).first?.start, ISO8601DateFormatter().date(from: "2025-12-01T00:00:00Z"))
    }

    func testColorLabelNamesSync() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        try a.store.setColorLabelName(0, "  To print ")
        try a.store.setColorLabelName(3, "Client chose")
        try await a.store.sync(with: server); try await b.store.sync(with: server)
        XCTAssertEqual(try b.store.colorLabelNames(), [0: "To print", 3: "Client chose"])
        try b.store.setColorLabelName(3, nil)
        try await b.store.sync(with: server); try await a.store.sync(with: server)
        XCTAssertEqual(try a.store.colorLabelNames(), [0: "To print"])
    }

    // MARK: Undo

    func testUndoAndRedo() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        let album = try s.createAlbum("A")
        try s.addPhotos([p[0], p[1]], toAlbum: album)
        XCTAssertEqual(s.undoActionName, "Add to Album")
        try s.undo()
        XCTAssertEqual(try s.photoIDs(inAlbum: album), [])
        XCTAssertEqual(s.redoActionName, "Add to Album")
        try s.redo()
        XCTAssertEqual(try s.photoIDs(inAlbum: album), [p[0], p[1]])

        // Deleting a keyword, undone, brings back its links.
        let k = try s.addKeyword(path: ["a", "b"], to: [p[2]])
        try s.deleteKeyword(try XCTUnwrap(s.keyword(k)?.parentID))
        XCTAssertEqual(try s.keywordPaths(for: p[2]), [])
        try s.undo()
        XCTAssertEqual(try s.keywordPaths(for: p[2]), [["a", "b"]])

        // Several actions in one step.
        try s.undoable("Tidy") {
            try s.setRating(3, for: [p[0]])
            try s.trash([p[1]])
        }
        XCTAssertEqual(s.undoActionName, "Tidy")
        try s.undo()
        XCTAssertEqual(try s.summary(p[0])?.rating, 0)
        XCTAssertEqual(try s.photos().count, 3)
        // A new action clears redo.
        try s.setRating(1, for: [p[0]])
        XCTAssertFalse(s.canRedo)
    }

    /// What a person does in one go is undone in one go.
    func testOneActionIsOneStep() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        let album = try s.createAlbum("A", with: [p[2], p[0]])
        XCTAssertEqual(try s.photoIDs(inAlbum: album), [p[2], p[0]])
        XCTAssertEqual(s.undoActionName, "New Album")
        try s.undo()
        XCTAssertEqual(try s.albums(), [])
        XCTAssertFalse(s.canUndo)
        try s.redo()
        XCTAssertEqual(try s.photoIDs(inAlbum: album), [p[2], p[0]])

        let smart = try s.createAlbum("Best", kind: .smart, query: PhotoQuery(all: [.rating(min: 4, max: 5)]))
        try s.setQuery(PhotoQuery(all: [.rating(min: 5, max: 5)]), named: "The best", forSmartAlbum: smart)
        XCTAssertEqual(try s.album(smart)?.name, "The best")
        try s.undo()
        XCTAssertEqual(try s.album(smart)?.name, "Best")
        XCTAssertEqual(try s.album(smart)?.query, PhotoQuery(all: [.rating(min: 4, max: 5)]))

        try s.setRating(3, for: [p[1]])
        try s.setRejected(true, for: [p[0]])
        try s.keep(p[0], rejecting: [p[1], p[2]])
        XCTAssertEqual(try p.map { try s.summary($0)!.rejected }, [false, true, true])
        XCTAssertEqual(try p.map { try s.summary($0)!.rating }, [1, 3, 0])
        try s.undo()
        XCTAssertEqual(try p.map { try s.summary($0)!.rejected }, [true, false, false])
        XCTAssertEqual(try s.summary(p[0])?.rating, 0)
    }

    func testUndoLeavesNewerRemoteChangesAlone() async throws {
        let server = InMemorySyncServer()
        let a = try Device("a", dir: dir), b = try Device("b", dir: dir)
        let p = photo(1), q = photo(2)
        try a.store.addPhoto(p); try a.store.addPhoto(q)
        try await a.store.sync(with: server); try await b.store.sync(with: server)
        a.advance()
        try a.store.setRating(2, for: [p.id, q.id])
        try await a.store.sync(with: server); try await b.store.sync(with: server)
        b.advance(100)
        try b.store.setRating(5, for: [q.id])  // someone else changes q afterwards
        try await b.store.sync(with: server); try await a.store.sync(with: server)
        a.advance(200)
        try a.store.undo()  // undoes p's rating, leaves b's newer change to q
        try await a.store.sync(with: server); try await b.store.sync(with: server)
        for s in [a.store, b.store] {
            XCTAssertEqual(try s.summary(p.id)?.rating, 0)
            XCTAssertEqual(try s.summary(q.id)?.rating, 5)
        }
    }

    // MARK: Culling and apply mode

    func testCullSession() throws {
        let (d, p) = try device(photos: 5)
        let s = d.store
        try s.setRating(3, for: [p[4]])
        let cull = try CullSession(store: s)
        XCTAssertEqual(cull.queue, Array(p.prefix(4)), "the default queue is unmarked photos")
        XCTAssertEqual(cull.upcoming(2), [p[1], p[2]])
        try cull.decide(.keep)
        try cull.decide(.reject)
        try cull.decide(.skip)
        XCTAssertEqual(cull.current, p[3])
        XCTAssertEqual(cull.remaining, 1)
        XCTAssertEqual(try s.summary(p[0])?.rating, 1)
        XCTAssertEqual(try s.summary(p[1])?.rejected, true)
        XCTAssertEqual(try s.summary(p[2])?.rating, 0)
        XCTAssertEqual([cull.kept, cull.rejected], [1, 1])

        XCTAssertEqual(try cull.undo(), p[2])
        XCTAssertEqual(try cull.undo(), p[1])
        XCTAssertEqual(try s.summary(p[1])?.rejected, false)
        XCTAssertEqual(cull.current, p[1])
        try cull.decide(.keep)
        try cull.decide(.keep)
        try cull.decide(.keep)
        XCTAssertTrue(cull.isFinished)
        XCTAssertEqual(try ids(s, .unmarked), [])

        // Keeping a starred photo keeps its stars; rejecting keeps them too, and keeping
        // a rejected photo un-rejects it.
        let again = CullSession(store: s, photoIDs: [p[4], p[4]])
        try again.decide(.reject)
        XCTAssertEqual(try s.summary(p[4])?.rating, 3)
        try again.decide(.keep)
        XCTAssertEqual(try s.summary(p[4])?.rating, 3)
        XCTAssertEqual(try s.summary(p[4])?.rejected, false)
    }

    func testCullingWithStars() throws {
        let (d, p) = try device(photos: 2)
        let s = d.store
        try s.setRejected(true, for: [p[1]])
        let cull = CullSession(store: s, photoIDs: p)
        try cull.decide(.rate(4))
        try cull.decide(.rate(9))
        XCTAssertEqual(try s.summary(p[0])?.rating, 4)
        XCTAssertEqual(try s.summary(p[1]).map { [$0.rating, $0.rejected ? 1 : 0] }, [5, 0])
        XCTAssertEqual(cull.kept, 2)
        XCTAssertEqual(cull.lastDecision, .rate(9))
        try cull.undo()
        XCTAssertEqual(try s.summary(p[1]).map { [$0.rating, $0.rejected ? 1 : 0] }, [0, 1])
    }

    /// Going back to a photo (the Mac's filmstrip) and deciding again changes its mark, and
    /// counts it once.
    func testCullingGoesBackToAPhoto() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        let cull = CullSession(store: s, photoIDs: p)
        try cull.decide(.reject)
        try cull.decide(.keep)
        XCTAssertEqual(cull.current, p[2])
        cull.move(to: 0)
        XCTAssertEqual(cull.current, p[0])
        XCTAssertEqual(cull.decision(for: p[0]), .reject)
        try cull.decide(.rate(3))
        XCTAssertEqual(try s.summary(p[0]).map { [$0.rating, $0.rejected ? 1 : 0] }, [3, 0])
        XCTAssertEqual(cull.kept, 2)
        XCTAssertEqual(cull.rejected, 0)
        XCTAssertEqual(cull.current, p[1], "on to the next one")
        try cull.undo()
        XCTAssertEqual(cull.current, p[0])
        XCTAssertEqual(try s.summary(p[0])?.rejected, true, "undo brings the reject back")
        cull.move(to: 99)
        XCTAssertTrue(cull.isFinished)
    }

    func testSearchSuggestionsAndDescriptions() throws {
        let (d, p) = try device(photos: 2)
        let s = d.store
        let k = try s.addKeyword(path: ["Places", "Iceland"], to: [p[0]])
        let album = try s.createAlbum("Iceland picks")
        let shoot = try s.createShoot("Iceland 2026")
        try s.setColorLabelName(2, "Client chose")
        let ice = try s.filterSuggestions(for: "ice")
        XCTAssertEqual(ice, [.keyword(k), .album(album), .shoot(shoot), .text("ice")])
        XCTAssertEqual(ice.map { s.describe($0).title }, ["Places › Iceland", "Iceland picks", "Iceland 2026", "“ice”"])
        XCTAssertEqual(try s.filterSuggestions(for: "3").prefix(2), [.rating(min: 3, max: 5), .rating(min: 3, max: 3)])
        XCTAssertEqual(s.describe(.rating(min: 3, max: 5)).title, "★★★ or more")
        let year = try s.filterSuggestions(for: "2026").first!
        XCTAssertEqual(s.describe(year).title, "2026")
        XCTAssertEqual(s.describe(try s.filterSuggestions(for: "june 2024").first!).title, "June 2024")
        XCTAssertTrue(try s.filterSuggestions(for: "client").contains(.colorLabel(2)))
        XCTAssertTrue(try s.filterSuggestions(for: "gre").contains(.colorLabel(2)), "the colour's own name works too")
        XCTAssertTrue(try s.filterSuggestions(for: "x-t").contains(.camera("X-T5")))
        XCTAssertTrue(try s.filterSuggestions(for: "23mm").contains(.lens("XF23mm")))
        XCTAssertTrue(try s.filterSuggestions(for: "rej").contains(.rejected(true)))
        XCTAssertEqual(try s.filterSuggestions(for: "  "), [])
        // A year token finds that year's photos (capture times are the camera's clock, in UTC).
        XCTAssertEqual(try ids(s, PhotoQuery(all: [LightmillStore.capturedIn(year: 2026)])), p)
        XCTAssertEqual(try s.photoIDs(withKeyword: k), [p[0]])
    }

    func testSearchFiltersOfOneKindAreAlternatives() throws {
        let (d, p) = try device(photos: 5)
        let s = d.store
        try s.setColorLabel(0, true, for: [p[0], p[1]])
        try s.setColorLabel(2, true, for: [p[2]])
        try s.setRating(4, for: [p[1], p[2], p[3]])
        try s.setRejected(true, for: [p[4]])
        let iceland = try s.addKeyword(path: ["Iceland"], to: [p[0]])
        let norway = try s.addKeyword(path: ["Norway"], to: [p[2]])

        // Red or green, and four stars or more.
        let q = PhotoQuery().narrowed(by: [.colorLabel(0), .rating(min: 4, max: 5), .colorLabel(2)])
        XCTAssertEqual(q.all, [.rating(min: 4, max: 5)])
        XCTAssertEqual(q.any, [[.colorLabel(0), .colorLabel(2)]])
        XCTAssertEqual(try ids(s, q), [p[1], p[2]])
        // Stars and flags are one kind: four stars or more, or rejected.
        XCTAssertEqual(try ids(s, PhotoQuery().narrowed(by: [.rating(min: 4, max: 5), .rejected(true)])), [p[1], p[2], p[3], p[4]])
        XCTAssertEqual(try ids(s, PhotoQuery().narrowed(by: [.keyword(iceland), .keyword(norway)])), [p[0], p[2]])
        // Typed words each narrow; a repeated filter counts once.
        XCTAssertEqual(PhotoQuery().narrowed(by: [.text("a"), .text("b")]).all, [.text("a"), .text("b")])
        XCTAssertEqual(PhotoQuery().narrowed(by: [.colorLabel(0), .colorLabel(0)]).all, [.colorLabel(0)])
        // The scope's own rules stay.
        let scoped = PhotoQuery(all: [.rejected(false)]).narrowed(by: [.colorLabel(0)])
        XCTAssertEqual(try ids(s, scoped), [p[0], p[1]])
    }

    func testFilterExpressionReadsLeftToRight() throws {
        let (d, p) = try device(photos: 6)
        let s = d.store
        try s.setColorLabel(0, true, for: [p[0], p[1]])        // red
        try s.setColorLabel(4, true, for: [p[2], p[3]])        // purple
        try s.setRating(4, for: [p[1], p[2], p[5]])
        try s.setRejected(true, for: [p[3]])
        try s.setColorLabel(4, true, for: [p[4]])
        func run(_ terms: [FilterExpression.Term]) throws -> [String] {
            try ids(s, PhotoQuery(expression: FilterExpression(terms)))
        }
        let red = PhotoFilter.colorLabel(0), purple = PhotoFilter.colorLabel(4)
        let four = PhotoFilter.rating(min: 4, max: 5), rejected = PhotoFilter.rejected(true)

        XCTAssertEqual(try run([.init(.and, red), .init(.or, purple)]), [p[0], p[1], p[2], p[3], p[4]])
        // (Red ∪ Purple) ∩ ★★★★+
        XCTAssertEqual(try run([.init(.and, red), .init(.or, purple), .init(.and, four)]), [p[1], p[2]])
        // (★★★★+ ∩ Red) ∪ Purple: left to right, not "and before or".
        XCTAssertEqual(try run([.init(.and, four), .init(.and, red), .init(.or, purple)]), [p[1], p[2], p[3], p[4]])
        // Purple − Rejected
        XCTAssertEqual(try run([.init(.and, purple), .init(.except, rejected)]), [p[2], p[4]])
        // A first "except" is everything but: ¬Purple ∪ ★★★★+
        XCTAssertEqual(try run([.init(.except, purple), .init(.or, four)]), [p[0], p[1], p[2], p[5]])
        // With the scope's own rules, and saved and read back (old queries have none).
        let q = PhotoQuery(all: [.rejected(false)], expression: FilterExpression([.init(.and, purple)]))
        XCTAssertEqual(try ids(s, q), [p[2], p[4]])
        let back = try JSONDecoder().decode(PhotoQuery.self, from: JSONEncoder().encode(q))
        XCTAssertEqual(back, q)
        let old = try JSONDecoder().decode(PhotoQuery.self, from: Data(#"{"all":[],"any":[],"sort":"captureTime","descending":false}"#.utf8))
        XCTAssertEqual(old, PhotoQuery())
        // Inside a smart album, too.
        let smart = try s.createAlbum("Purple keepers", kind: .smart,
                                      query: PhotoQuery(expression: FilterExpression([.init(.and, purple), .init(.except, rejected)])))
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.album(smart)])), [p[2], p[4]])
    }

    func testOldQueriesFoldIntoOneSentence() throws {
        let (d, p) = try device(photos: 5)
        let s = d.store
        try s.setColorLabel(0, true, for: [p[0], p[1]])
        try s.setColorLabel(2, true, for: [p[2]])
        try s.setRating(4, for: [p[1], p[2], p[3]])
        try s.setRejected(true, for: [p[1]])
        let queries = [
            PhotoQuery(all: [.rating(min: 4, max: 5), .rejected(false)], any: [[.colorLabel(0), .colorLabel(2)]]),
            PhotoQuery(all: [.rejected(false)], expression: FilterExpression([.init(.and, .colorLabel(0)), .init(.or, .colorLabel(2))])),
            PhotoQuery(all: [.colorLabel(0)]),
            PhotoQuery(any: [[], [.colorLabel(2)]]),
        ]
        for q in queries {
            let f = try XCTUnwrap(q.folded())
            XCTAssertTrue(f.all.isEmpty && f.any.isEmpty)
            XCTAssertEqual(try ids(s, f), try ids(s, q))
        }
        XCTAssertEqual(queries[0].folded()?.expression.terms.map(\.op), [.and, .or, .and, .and])
        XCTAssertNil(PhotoQuery(any: [[.colorLabel(0)], [.colorLabel(2)]]).folded(), "two groups can't be one sentence")
    }

    func testFilterExpressionAsText() throws {
        let (d, _) = try device(photos: 1)
        let s = d.store
        let red = PhotoFilter.colorLabel(0), purple = PhotoFilter.colorLabel(4)
        let one = PhotoFilter.rating(min: 1, max: 5), rejected = PhotoFilter.rejected(true)
        XCTAssertEqual(s.describe(FilterExpression([.init(.and, one), .init(.except, red)])), "★ or more but not Red")
        XCTAssertEqual(s.describe(FilterExpression([.init(.and, red), .init(.or, purple), .init(.and, one), .init(.except, rejected)])),
                       "Red or Purple, and ★ or more but not Rejected")
        XCTAssertEqual(s.describe(FilterExpression([.init(.and, red), .init(.or, purple), .init(.and, one), .init(.or, .unmarked)])),
                       "Red or Purple, and ★ or more, or Unmarked")
        XCTAssertEqual(s.describe(FilterExpression([.init(.except, rejected)])), "not Rejected")
        XCTAssertEqual(s.describe(FilterExpression()), "")
    }

    func testApplyDragSetsAllAtOnce() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        try s.setColorLabel(0, true, for: [p[1]])
        try s.set(.colorLabel(0), true, on: [p[0], p[2]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.colorLabel(0)])), p)
        try s.undo()
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.colorLabel(0)])), [p[1]], "one step to undo")
        let photo = try XCTUnwrap(s.summary(p[1]))
        XCTAssertEqual(photo.applying(.colorLabel(0), false).colorLabels, [])
        XCTAssertEqual(photo.applying(.rating(3), true).rating, 3)
        XCTAssertEqual(photo.applying(.rating(3), true).applying(.rating(2), false).rating, 3, "takes off only its own rating")
        XCTAssertTrue(photo.applying(.reject, true).rejected)
    }

    func testFilterExpressionEditing() {
        let red = PhotoFilter.colorLabel(0), purple = PhotoFilter.colorLabel(4)
        let four = PhotoFilter.rating(min: 4, max: 5), three = PhotoFilter.rating(min: 3, max: 5)
        let rejected = PhotoFilter.rejected(true)
        var e = FilterExpression()
        e.add(red)
        e.add(four)
        // A second label joins the first as an alternative, before the stars.
        e.add(purple)
        XCTAssertEqual(e.terms, [.init(.and, red), .init(.or, purple), .init(.and, four)])
        e.add(purple)
        XCTAssertEqual(e.terms.count, 3, "already there")
        e.add(rejected, op: .except)
        XCTAssertEqual(e.terms.last, .init(.except, rejected))
        // Rejected is a star/flag choice, but an excluded one isn't an alternative to join.
        e.add(.unmarked)
        XCTAssertEqual(e.terms[3], .init(.or, .unmarked))
        e.remove(.unmarked)
        // A star minimum replaces the other in place.
        e.replace(where: { if case .rating = $0 { return true }; return false }, with: three)
        XCTAssertEqual(e.terms, [.init(.and, red), .init(.or, purple), .init(.and, three), .init(.except, rejected)])
        // Removing the first: the next becomes first, without a dangling "or".
        e.remove(red)
        XCTAssertEqual(e.terms.first, .init(.and, purple))
        e.setOp(.or, at: 0)
        XCTAssertEqual(e.terms.first?.op, .and)

        // Brackets go where reading left to right matters.
        typealias S = FilterExpression.Shape
        let a = FilterExpression([.init(.and, red), .init(.or, purple), .init(.and, four), .init(.except, rejected)])
        XCTAssertEqual(a.shape, S.group([.group([.term(0), .term(1)]), .term(2), .term(3)]))
        let b = FilterExpression([.init(.and, four), .init(.and, red), .init(.or, purple)])
        XCTAssertEqual(b.shape, S.group([.group([.term(0), .term(1)]), .term(2)]))
        let c = FilterExpression([.init(.and, red), .init(.or, purple), .init(.and, four), .init(.or, .unmarked)])
        XCTAssertEqual(c.shape, S.group([.group([.group([.term(0), .term(1)]), .term(2)]), .term(3)]))
        XCTAssertEqual(FilterExpression([.init(.and, red)]).shape, S.group([.term(0)]))
    }

    func testTypingALabelsNameFindsItsPhotos() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        try s.setColorLabel(0, true, for: [p[0]])
        try s.setColorLabel(3, true, for: [p[1]])
        try s.setColorLabelName(3, "Client chose")
        try s.addKeyword(path: ["red kite"], to: [p[2]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("Red")])), [p[0], p[2]], "the label, and words containing it")
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("client chose")])), [p[1]])
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("blue")])), [p[1]], "the colour's own name works too")
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.text("re")])), [p[2]], "only a whole name picks a label")
        XCTAssertEqual(try s.cameraModels(), ["X-T5"])
        XCTAssertEqual(try s.lensNames(), ["XF23mm"])
    }

    func testApplyMode() throws {
        let (d, p) = try device(photos: 3)
        let s = d.store
        let k = try s.ensureKeyword(path: ["Birds"])
        let album = try s.createAlbum("A")
        // Tap toggles on one photo.
        XCTAssertTrue(try s.toggle(.keyword(k), on: [p[0]]))
        XCTAssertFalse(try s.toggle(.keyword(k), on: [p[0]]))
        XCTAssertTrue(try s.toggle(.rating(4), on: [p[0]]))
        XCTAssertEqual(try s.summary(p[0])?.rating, 4)
        XCTAssertFalse(try s.toggle(.rating(4), on: [p[0]]))
        XCTAssertEqual(try s.summary(p[0])?.rating, 0)
        // A selection: added to all unless all have it.
        try s.toggle(.colorLabel(1), on: [p[0]])
        XCTAssertTrue(try s.toggle(.colorLabel(1), on: [p[0], p[1]]))
        XCTAssertEqual(try ids(s, PhotoQuery(all: [.colorLabel(1)])), [p[0], p[1]])
        XCTAssertFalse(try s.toggle(.colorLabel(1), on: [p[0], p[1]]))
        XCTAssertTrue(try s.toggle(.album(album), on: p))
        XCTAssertEqual(try s.photoIDs(inAlbum: album), p)
        XCTAssertTrue(try s.toggle(.reject, on: [p[2]]))
        XCTAssertEqual(s.undoActionName, "Reject")
    }

    func testDarktableFilmRollsBecomeShootsAndGroupsBecomeStacks() throws {
        let raws = dir.appendingPathComponent("raws")
        try FileManager.default.createDirectory(at: raws, withIntermediateDirectories: true)
        for (i, name) in ["A.RAF", "B.RAF", "C.RAF"].enumerated() {
            try Data((0..<4000).map { UInt8(($0 + i * 7) % 251) }).write(to: raws.appendingPathComponent(name))
        }
        let db = try makeDarktableLibrary(at: dir.appendingPathComponent("library.db"))
        try db.query("INSERT INTO film_rolls (id, access_timestamp, folder) VALUES (2, 0, '/photos/DCIM/100_FUJI')")
        try db.query("""
            INSERT INTO images (id, group_id, film_id, filename, version, flags, width, height, maker_id, model_id, history_end, orientation, datetime_taken)
            VALUES (1, 2, 1, 'A.RAF', 0, 0, 10, 10, 1, 1, 0, 0, 0), (2, 2, 1, 'B.RAF', 0, 0, 10, 10, 1, 1, 0, 0, 0),
                   (3, 3, 2, 'C.RAF', 0, 0, 10, 10, 1, 1, 0, 0, 0)
            """)
        let store = try LightmillStore(path: dir.appendingPathComponent("lightmill.db").path, device: "mac")
        let lib = try DarktableLibrary(path: dir.appendingPathComponent("library.db").path, readOnly: true)
        let result = try DarktableTransfer.importLibrary(lib, into: store) { raws.appendingPathComponent($0.filename) }
        XCTAssertEqual(result.added.count, 3)
        XCTAssertFalse(store.canUndo)
        XCTAssertEqual(Set(try store.shoots().map(\.name)), ["iceland", "Import"])
        let (a, b, c) = (result.added[0], result.added[1], result.added[2])
        XCTAssertEqual(try store.summary(a)?.shootID, try store.summary(b)?.shootID)
        XCTAssertNotEqual(try store.summary(a)?.shootID, try store.summary(c)?.shootID)
        let stack = try XCTUnwrap(store.stackID(of: a))
        XCTAssertEqual(try store.stackCover(stack), b, "darktable's group leader (image 2) is the cover")
        XCTAssertNil(try store.stackID(of: c))
    }

    // MARK: Schema changes

    func testVersion1TagsBecomeKeywords() throws {
        let path = dir.appendingPathComponent("old.db").path
        let p = photo(1)
        do {
            let s = try LightmillStore(path: path, device: "mac")
            try s.addPhoto(p)
            try s.db.execute("""
                DROP TABLE keywords; DROP TABLE photo_keywords;
                CREATE TABLE photo_tags (photo_id, tag, clock TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0,
                  PRIMARY KEY (photo_id, tag));
                INSERT INTO photo_tags VALUES ('\(p.id)', 'places|iceland', '1', 0), ('\(p.id)', 'gone', '1', 1);
                PRAGMA user_version = 1;
                """)
        }
        let s = try LightmillStore(path: path, device: "mac")
        XCTAssertEqual(try s.keywordPaths(for: p.id), [["places", "iceland"]])
        XCTAssertFalse(try s.db.tableExists("photo_tags"))
        XCTAssertFalse(s.canUndo)
    }

    func testChangesFromANewerVersionAreKeptAside() throws {
        let path = dir.appendingPathComponent("s.db").path
        let s = try LightmillStore(path: path, device: "mac")
        let p = photo(1)
        let future = SyncChange(table: "future_table", key: ["id": .text("x")], values: ["v": .int(1)], clock: "000000000000000002.000000.z")
        let futureColumn = SyncChange(table: "photos", key: ["id": .text(p.id)], values: ["future_column": .int(1)],
                                      clock: "000000000000000002.000001.z")
        let normal = SyncChange(table: "settings", key: ["key": .text("a")], values: ["value": .text("b")], clock: "000000000000000002.000002.z")
        XCTAssertEqual(try s.apply([future, futureColumn, normal]), 1)
        XCTAssertEqual(s.deferredChangeCount, 2)
        XCTAssertEqual(try s.setting("a"), "b")
        // After an upgrade they're tried again (here they still don't fit, so they stay).
        try s.db.execute("PRAGMA user_version = 1")
        let reopened = try LightmillStore(path: path, device: "mac")
        XCTAssertEqual(reopened.deferredChangeCount, 2)
    }

    func testNestedTransactionsRollBackOnlyTheInnerPart() throws {
        let (d, _) = try device()
        let s = d.store
        try s.db.transaction {
            try s.setSetting("outer", "1")
            _ = try? s.db.transaction {
                try s.setSetting("inner", "1")
                throw StoreError.notFound("x")
            }
        }
        XCTAssertEqual(try s.setting("outer"), "1")
        XCTAssertNil(try s.setting("inner"))
    }

    /// Importing a photo again: new ones are added, ones in the trash come back out of it
    /// (importing says it's wanted), ones in the library stay as they are.
    func testImportStatusTellsNewTrashedAndPresentApart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LightmillStore(path: dir.appendingPathComponent("lightmill.db").path, device: "phone")
        let info = photo(1, name: "IMG_1.HEIC")
        XCTAssertEqual(try store.importStatus(info.id), .new)
        try store.addPhoto(info)
        XCTAssertEqual(try store.importStatus(info.id), .inLibrary)
        try store.trash([info.id])
        XCTAssertEqual(try store.importStatus(info.id), .inTrash)
        try store.restore([info.id])
        XCTAssertEqual(try store.importStatus(info.id), .inLibrary)
        // Rated, edited, keyworded, in an album, then trashed and deleted for good…
        try store.setRating(4, for: info.id)
        try store.save(EditDocument(isRaw: info.isRaw), for: info.id)
        try store.edit(info.id) { $0.connect("orientation", "tone_equalizer") }
        try store.edit(info.id) { $0.update(TestGraphs.bright) }
        let keyword = try store.addKeyword(path: ["places", "iceland"], to: [info.id])
        let album = try store.createAlbum("Trip")
        try store.addPhotos([info.id], toAlbum: album)
        try store.trash([info.id])
        try store.emptyTrash(olderThan: 0)
        XCTAssertEqual(try store.importStatus(info.id), .new, "deleted for good: importing adds it again")
        // …and imported again: it starts afresh, not back in the trash with its old marks.
        try store.addPhoto(info)
        XCTAssertEqual(try store.importStatus(info.id), .inLibrary)
        XCTAssertEqual(try store.summary(info.id)?.rating, 0)
        XCTAssertFalse(try store.hasEdit(info.id))
        XCTAssertFalse(try store.document(for: info.id).canUndo)
        try store.save(EditDocument(isRaw: info.isRaw), for: info.id)
        XCTAssertEqual(try store.graph(for: info.id), .defaults(isRaw: info.isRaw))
        XCTAssertEqual(try store.photos(matching: PhotoQuery(all: [.keyword(keyword)])).count, 0)
        XCTAssertEqual(try store.photos(matching: PhotoQuery(all: [.album(album)])).count, 0)
        try store.removePhoto(info.id)
        // expiredTrash lists exactly what emptyTrash then removes.
        try store.addPhoto(info); try store.addPhoto(photo(2))
        try store.trash([info.id])
        XCTAssertEqual(try store.expiredTrash(olderThan: 0), [info.id])
        XCTAssertEqual(try store.emptyTrash(olderThan: 0), [info.id])
        XCTAssertEqual(try store.expiredTrash(olderThan: 0), [])
    }
}
