import XCTest
@testable import LightmillCore

final class DarktableInteropTests: XCTestCase {
    // MARK: XMP blobs

    func testBlobHexRoundTrip() {
        let d = Data([0x00, 0x0f, 0xa0, 0xff, 0x33])
        XCTAssertEqual(XMPSidecar.encodeBlob(d), "000fa0ff33")
        XCTAssertEqual(XMPSidecar.decodeBlob("000fa0ff33"), d)
        XCTAssertEqual(XMPSidecar.decodeBlob("000FA0FF33"), d)
        XCTAssertNil(XMPSidecar.decodeBlob("abc"))
    }

    func testLargeBlobsAreGzippedLikeDarktable() {
        let d = ColorCalibrationModule().darktableBlob()
        let s = XMPSidecar.encodeBlob(d)
        XCTAssertTrue(s.hasPrefix("gz"))
        XCTAssertNotNil(Int(String(Array(s)[2...3])))
        XCTAssertEqual(XMPSidecar.decodeBlob(s), d)
    }

    func testDecodesGzBlobEvenWhenTheStoredFactorIsTooSmall() {
        let d = Data(repeating: 7, count: 5000)
        let compressed = Zlib.compress(d)
        XCTAssertEqual(XMPSidecar.decodeBlob("gz01" + compressed.base64EncodedString()), d)
    }

    // MARK: XMP files

    /// Shaped like a sidecar darktable 5 writes, with other tools' metadata mixed in.
    static let darktableSidecar = """
    <?xml version="1.0" encoding="UTF-8"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="XMP Core 4.4.0-Exiv2">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:exif="http://ns.adobe.com/exif/1.0/"
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:dc="http://purl.org/dc/elements/1.1/"
        xmlns:darktable="http://darktable.sf.net/"
        exif:DateTimeOriginal="2026:06:01 21:14:03"
        xmp:Rating="3"
        darktable:import_timestamp="63851321234000000"
        darktable:xmp_version="5"
        darktable:history_end="2"
        darktable:iop_order_version="4">
       <dc:subject>
        <rdf:Bag>
         <rdf:li>iceland</rdf:li>
         <rdf:li>waterfall &amp; mist</rdf:li>
        </rdf:Bag>
       </dc:subject>
       <darktable:masks_history>
        <rdf:Seq/>
       </darktable:masks_history>
       <darktable:history>
        <rdf:Seq>
         <rdf:li
          darktable:num="0"
          darktable:operation="exposure"
          darktable:enabled="1"
          darktable:modversion="7"
          darktable:params="0000000000000000cdcc4c3f00004842000080c00100000001000000"
          darktable:multi_name=""
          darktable:multi_name_hand_edited="0"
          darktable:multi_priority="0"
          darktable:blendop_version="14"
          darktable:blendop_params="gz20eJxjZIAACQYYOOHEMAoGFQAAy2kBJA=="/>
         <rdf:li>
          <rdf:Description darktable:operation="diffuse" darktable:modversion="2" darktable:enabled="0"
           darktable:params="00112233" darktable:multi_priority="0" darktable:multi_name=""/>
         </rdf:li>
         <rdf:li darktable:num="2" darktable:operation="sigmoid" darktable:enabled="1" darktable:modversion="4"
          darktable:params="0000c03f000000000000c8426c09793c000000000000c842000000000000000000000000000000000000000000000000000000000000000001000000"
          darktable:multi_name="" darktable:multi_priority="0"/>
        </rdf:Seq>
       </darktable:history>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    """

    func testReadsADarktableSidecar() throws {
        let sidecar = try XMPSidecar(data: Data(Self.darktableSidecar.utf8))
        let h = sidecar.history
        XCTAssertEqual(h.end, 2)
        XCTAssertEqual(h.order.version, 4)
        XCTAssertEqual(sidecar.rating, 3)
        let exposure = try XCTUnwrap(h.settings(ExposureModule.self))
        XCTAssertEqual(exposure.exposure, 0.8, accuracy: 1e-6)
        XCTAssertTrue(exposure.compensateExposureBias)
        XCTAssertEqual(h.items.first?.blendVersion, 14)
        XCTAssertFalse(h.items.first!.blendParams.isEmpty)
    }

    func testRewritingKeepsOtherMetadata() throws {
        var sidecar = try XMPSidecar(data: Data(Self.darktableSidecar.utf8))
        var h = sidecar.history
        var e = h.settings(ExposureModule.self)!
        e.exposure = 1.5
        h.update(e)
        sidecar.setHistory(h)
        sidecar.setRating(5, rejected: false)
        sidecar.setColorLabels([0, 2])
        let text = String(decoding: sidecar.data(), as: UTF8.self)

        let reread = try XMPSidecar(data: Data(text.utf8))
        XCTAssertEqual(reread.history, h)
        XCTAssertEqual(reread.rating, 5)
        XCTAssertEqual(reread.colorLabels, [0, 2])
        XCTAssertTrue(text.contains("exif:DateTimeOriginal=\"2026:06:01 21:14:03\""))
        XCTAssertTrue(text.contains("<rdf:li>waterfall &amp; mist</rdf:li>"))
        XCTAssertTrue(text.contains("darktable:import_timestamp"))
        XCTAssertTrue(text.contains("<darktable:masks_history>"))
        XCTAssertEqual(text.components(separatedBy: "<darktable:history>").count, 2, "exactly one history")
    }

    func testRejectedIsMinusOne() throws {
        var s = XMPSidecar()
        s.setRating(4, rejected: true)
        XCTAssertEqual(try XMPSidecar(data: s.data()).rating, -1)
    }

    func testNewSidecarRoundTrip() throws {
        var s = XMPSidecar()
        let h = EditHistory.defaults(isRaw: true)
        s.setHistory(h)
        XCTAssertEqual(try XMPSidecar(data: s.data()).history, h)
    }

    // MARK: library.db

    func testReadsImagesAndHistory() throws {
        let dir = try temporaryDirectory(self)
        let url = dir.appendingPathComponent("library.db")
        let db = try makeDarktableLibrary(at: url)
        let taken = DarktableTime.gTimeSpan(from: Date(timeIntervalSince1970: 1_780_000_000))
        try db.query("""
            INSERT INTO images (id, film_id, filename, version, flags, datetime_taken, width, height, maker_id, model_id,
                                lens_id, exposure, aperture, iso, focal_length, history_end, orientation, exposure_bias)
            VALUES (1, 1, 'DSCF0001.RAF', 0, 3, ?, 7728, 5152, 1, 1, 1, 0.004, 8, 125, 23, 1, 0, -0.7),
                   (2, 1, 'DSCF0001.RAF', 1, 8, ?, 7728, 5152, 1, 1, 1, 0.004, 8, 125, 23, 0, 0, 0)
            """, [.int(taken), .int(taken)])
        var e = ExposureModule(); e.exposure = 0.5
        try db.query("INSERT INTO history (imgid, num, module, operation, op_params, enabled, blendop_version, multi_priority, multi_name, multi_name_hand_edited) VALUES (1, 0, 7, 'exposure', ?, 1, 15, 0, '', 0)",
                     [.blob(e.darktableBlob())])
        try db.query("INSERT INTO color_labels VALUES (1, 0), (1, 3)")

        let lib = try DarktableLibrary(path: url.path)
        XCTAssertTrue(lib.writable)
        let images = try lib.images()
        XCTAssertEqual(images.count, 2)
        let first = images[0]
        XCTAssertEqual(first.path, "/photos/2026/iceland/DSCF0001.RAF")
        XCTAssertEqual(first.sidecarPath, "/photos/2026/iceland/DSCF0001.RAF.xmp")
        XCTAssertEqual(images[1].sidecarPath, "/photos/2026/iceland/DSCF0001_01.RAF.xmp")
        XCTAssertEqual(first.rating, 3)
        XCTAssertFalse(first.rejected)
        XCTAssertTrue(images[1].rejected)
        XCTAssertEqual(first.colorLabels, [0, 3])
        XCTAssertEqual(first.maker, "Fujifilm")
        XCTAssertEqual(first.lens, "XF16-55mmF2.8 R LM WR")
        XCTAssertEqual(first.exposureBias ?? 0, -0.7, accuracy: 1e-9)
        XCTAssertEqual(first.dateTaken?.timeIntervalSince1970 ?? 0, 1_780_000_000, accuracy: 0.001)
        XCTAssertEqual(try lib.history(imageID: 1).settings(ExposureModule.self)?.exposure, 0.5)
    }

    /// Whole numbers in a damaged library can be fractions, or any size (#142).
    func testNumbersThatDontFit() throws {
        let url = try temporaryDirectory(self).appendingPathComponent("library.db")
        let db = try makeDarktableLibrary(at: url)
        try db.query("INSERT INTO images (id, film_id, filename, version, flags, width, orientation, history_end) VALUES (1, 1, 'a.raf', 0, 0, 1e300, 8589934592, -3)")
        try db.query("INSERT INTO history (imgid, num, operation, module, enabled, op_params, multi_priority) VALUES (1, 0, 'exposure', 8589934592, 1, X'00', -1e300)")
        let lib = try DarktableLibrary(path: url.path), image = try XCTUnwrap(lib.images().first), history = try lib.history(imageID: 1)
        XCTAssertEqual([image.width, Int(image.orientation)], [0, Int(Int32.max)])
        XCTAssertEqual(history.items.map(\.moduleVersion), [.max])
        XCTAssertEqual(history.items.map(\.multiPriority), [0])
        XCTAssertEqual(history.end, 0)
        XCTAssertEqual(history.resolved, [])
        var sidecar = XMPSidecar()
        sidecar.setHistory(history)
        let text = String(decoding: sidecar.data(), as: UTF8.self).replacingOccurrences(of: "history_end=\"0\"", with: "history_end=\"-3\"")
        XCTAssert(text.contains("\"-3\""))
        XCTAssertEqual(try XMPSidecar(data: Data(text.utf8)).history.resolved, [])
    }

    func testSavingHistoryWritesWhatDarktableReads() throws {
        let dir = try temporaryDirectory(self)
        let url = dir.appendingPathComponent("library.db")
        let db = try makeDarktableLibrary(at: url)
        try db.query("INSERT INTO images (id, film_id, filename, version, flags, history_end) VALUES (1, 1, 'a.raf', 0, 0, 3)")
        try db.query("INSERT INTO history_hash (imgid, current_hash, mipmap_hash) VALUES (1, X'01', X'01')")
        for n in 0..<4 {
            try db.query("INSERT INTO masks_history (imgid, num, formid) VALUES (1, ?, 99)", [.int(Int64(n))])
        }
        let lib = try DarktableLibrary(path: url.path)
        var h = EditHistory.defaults(isRaw: true)
        h.update(ToneEqualizerModule())
        try lib.saveHistory(h, imageID: 1)

        let rows = try db.query("SELECT num, operation, module, enabled FROM history WHERE imgid = 1 ORDER BY num")
        XCTAssertEqual(rows.map { $0["operation"]?.string }, ["denoiseprofile", "flip", "exposure", "channelmixerrgb", "sharpen", "sigmoid", "toneequal"])
        XCTAssertEqual(rows.map { $0["num"]?.int }, [0, 1, 2, 3, 4, 5, 6])
        XCTAssertEqual(try db.query("SELECT history_end FROM images WHERE id = 1").first?["history_end"]?.int, 7)
        XCTAssertEqual(try db.query("SELECT version FROM module_order WHERE imgid = 1").first?["version"]?.int, 4)
        XCTAssertEqual(try db.query("SELECT mipmap_hash FROM history_hash WHERE imgid = 1").first?["mipmap_hash"], .null)
        XCTAssertEqual(try lib.history(imageID: 1), h)
        // Masks tied to history numbers we kept stay.
        XCTAssertEqual(try db.query("SELECT COUNT(*) AS n FROM masks_history").first?["n"]?.int, 4)

        // Shrinking the history drops masks past the new end.
        var shorter = h
        shorter.items = Array(h.items.prefix(2)); shorter.end = 2
        try lib.saveHistory(shorter, imageID: 1)
        XCTAssertEqual(try db.query("SELECT COUNT(*) AS n FROM masks_history").first?["n"]?.int, 2)
    }

    /// Sidecars are written for the latest darktable release: modules Lightmill follows at
    /// darktable's development version go out at the release's version; unknown modules
    /// and items already at an older version keep their bytes.
    func testSidecarsUseVersionsTheLatestReleaseReads() throws {
        var history = EditHistory.defaults(isRaw: true)
        let unknown = HistoryItem(operation: "hazeremoval", moduleVersion: 3, params: Data([1, 2, 3, 4, 5, 6, 7, 8]))
        var oldExposure = ExposureModule().historyItem()
        oldExposure.moduleVersion = 6
        oldExposure.params = ExposureModule().darktableBlob().dropLast(4)
        history.items += [unknown, oldExposure]
        history.end = history.items.count
        let release = history.forDarktableRelease()
        XCTAssertEqual(release.items.count, history.items.count)
        for (before, after) in zip(history.items, release.items) {
            guard let type = ModuleRegistry.type(for: before.operation) else {
                XCTAssertEqual(after, before, "unknown modules are untouched")
                continue
            }
            XCTAssertEqual(after.moduleVersion, min(before.moduleVersion, type.sidecarVersion), before.operation)
            if before.moduleVersion <= type.sidecarVersion { XCTAssertEqual(after, before, before.operation) }
            // Reads back as the same edit (fields the older version lacks aside).
            let a = try XCTUnwrap(try ModuleRegistry.decode(after)), b = try XCTUnwrap(try ModuleRegistry.decode(before))
            XCTAssertEqual(a.darktableBlob(version: after.moduleVersion), b.darktableBlob(version: after.moduleVersion), before.operation)
        }
        XCTAssertEqual(release.items.first { $0.operation == "sigmoid" }?.moduleVersion, 3)
        XCTAssertEqual(release.items.first { $0.operation == "channelmixerrgb" }?.moduleVersion, 3)
        // Through an actual sidecar file.
        var sidecar = XMPSidecar()
        sidecar.setHistory(release)
        XCTAssertEqual(try XMPSidecar(data: sidecar.data()).history, release)
    }

    func testUnknownModulesSurviveARoundTripByteForByte() throws {
        let dir = try temporaryDirectory(self)
        let url = dir.appendingPathComponent("library.db")
        let db = try makeDarktableLibrary(at: url)
        try db.query("INSERT INTO images (id, film_id, filename, version, flags, history_end) VALUES (1, 1, 'a.raf', 0, 0, 1)")
        let opaque = Data((0..<333).map { UInt8($0 % 251) })
        let blend = Data((0..<420).map { UInt8($0 % 13) })
        try db.query("INSERT INTO history VALUES (1, 0, 99, 'futuremodule', ?, 1, ?, 15, 2, 'my look', 1)",
                     [.blob(opaque), .blob(blend)])
        let lib = try DarktableLibrary(path: url.path)
        var h = try lib.history(imageID: 1)
        h.update(SigmoidModule())
        try lib.saveHistory(h, imageID: 1)
        let row = try XCTUnwrap(db.query("SELECT * FROM history WHERE operation = 'futuremodule'").first)
        XCTAssertEqual(row["op_params"], .blob(opaque))
        XCTAssertEqual(row["blendop_params"], .blob(blend))
        XCTAssertEqual(row["module"]?.int, 99)
        XCTAssertEqual(row["multi_priority"]?.int, 2)
        XCTAssertEqual(row["multi_name"]?.string, "my look")
    }

    func testRatingsAndLabels() throws {
        let dir = try temporaryDirectory(self)
        let url = dir.appendingPathComponent("library.db")
        let db = try makeDarktableLibrary(at: url)
        try db.query("INSERT INTO images (id, film_id, filename, version, flags, history_end) VALUES (1, 1, 'a.raf', 0, ?, 0)",
                     [.int(Int64(0x10000 | 2))])  // an unrelated flag bit plus 2 stars
        let lib = try DarktableLibrary(path: url.path)
        try lib.setRating(5, rejected: false, imageID: 1)
        XCTAssertEqual(try db.query("SELECT flags FROM images").first?["flags"]?.int, 0x10000 | 5)
        try lib.setRating(5, rejected: true, imageID: 1)
        XCTAssertEqual(try lib.images().first?.rejected, true)
        try lib.setColorLabels([1, 4], imageID: 1)
        XCTAssertEqual(try lib.images().first?.colorLabels, [1, 4])
    }

    func testNewerLibrariesOpenReadOnly() throws {
        let dir = try temporaryDirectory(self)
        let url = dir.appendingPathComponent("library.db")
        _ = try makeDarktableLibrary(at: url, schemaVersion: 99)
        let lib = try DarktableLibrary(path: url.path)
        XCTAssertFalse(lib.writable)
        XCTAssertThrowsError(try lib.saveHistory(EditHistory(), imageID: 1)) {
            XCTAssertEqual($0 as? DarktableLibrary.Failure, .readOnly)
        }
    }

    func testRejectsNonDarktableDatabases() throws {
        let dir = try temporaryDirectory(self)
        let url = dir.appendingPathComponent("other.db")
        let db = try SQLiteDatabase(path: url.path, create: true)
        try db.execute("CREATE TABLE notes (id INTEGER)")
        XCTAssertThrowsError(try DarktableLibrary(path: url.path)) {
            XCTAssertEqual($0 as? DarktableLibrary.Failure, .notADarktableLibrary)
        }
    }

    func testGTimeSpanRoundTrip() {
        let d = Date(timeIntervalSince1970: 1_234_567_890.5)
        XCTAssertEqual(DarktableTime.date(fromGTimeSpan: DarktableTime.gTimeSpan(from: d))!.timeIntervalSince1970,
                       d.timeIntervalSince1970, accuracy: 1e-5)
        XCTAssertNil(DarktableTime.date(fromGTimeSpan: -1))
    }
}
