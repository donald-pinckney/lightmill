import Foundation
import XCTest
@testable import LightmillCore

func XCTAssertClose(_ a: Float, _ b: Float, tolerance: Float = 1e-4, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssert(abs(a - b) <= tolerance, "\(a) ≠ \(b) (±\(tolerance)) \(message)", file: file, line: line)
}

func XCTAssertClose(_ a: SIMD3<Float>, _ b: SIMD3<Float>, tolerance: Float = 1e-4, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    let diff = a - b
    let d = max(abs(diff.x), abs(diff.y), abs(diff.z))
    XCTAssert(d <= tolerance, "\(a) ≠ \(b) (max diff \(d), ±\(tolerance)) \(message)", file: file, line: line)
}

/// A temporary directory removed when the test ends.
func temporaryDirectory(_ test: XCTestCase) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

extension LightmillStore {
    /// Opens a photo's edit, makes one change to it and saves it, as the apps do.
    func edit(_ photoID: String, _ change: (inout EditGraph) -> Void) throws {
        var document = try document(for: photoID)
        document.change(nil, change)
        try save(document, for: photoID)
    }
}

/// Compares with a file in Fixtures that says what has to stay the same. When it's meant to
/// change (a new standard tool, say),
///
///     LIGHTMILL_WRITE_FIXTURES=1 swift test --filter <the test>
///
/// writes what it is now; the diff shows what changed.
func XCTAssertPinned(_ now: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
    if ProcessInfo.processInfo.environment["LIGHTMILL_WRITE_FIXTURES"] != nil {
        try Data(now.utf8).write(to: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/" + name))
        return
    }
    let pinned = try String(contentsOf: XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent(name), encoding: .utf8)
    guard now != pinned else { return }
    let (now, then) = (now.split(separator: "\n"), pinned.split(separator: "\n"))
    let changed = zip(now, then).first { $0 != $1 }
    XCTFail("\(name) differs: \(now.count) lines, not \(then.count). First: \(changed.map { "\($0)\nnot: \($1)" } ?? "")", file: file, line: line)
}

/// A small image with varied content: gradients, saturated colours, very dark and very
/// bright pixels. Deterministic.
func sampleImage(width: Int = 64, height: Int = 48) -> ImageBuffer {
    var img = ImageBuffer(width: width, height: height)
    for y in 0..<height {
        for x in 0..<width {
            let fx = Float(x) / Float(width - 1), fy = Float(y) / Float(height - 1)
            let ev = fx * 14 - 9  // −9 … +5 EV around middle grey
            let base = 0.1845 * exp2f(ev)
            let hue = fy * 6.283
            let tint = SIMD3<Float>(1 + 0.6 * cosf(hue), 1 + 0.6 * cosf(hue - 2.09), 1 + 0.6 * cosf(hue + 2.09))
            img.setRGB(x, y, tint * base)
        }
    }
    return img
}

/// A darktable library with the tables and columns Lightmill uses (schema v57 subset).
func makeDarktableLibrary(at url: URL, schemaVersion: Int = 57) throws -> SQLiteDatabase {
    let db = try SQLiteDatabase(path: url.path, create: true)
    try db.execute("""
    CREATE TABLE db_info (key VARCHAR PRIMARY KEY, value VARCHAR);
    INSERT INTO db_info VALUES ('version', '\(schemaVersion)');
    CREATE TABLE film_rolls (id INTEGER PRIMARY KEY, access_timestamp INTEGER, folder VARCHAR(1024) NOT NULL);
    CREATE TABLE makers (id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR);
    CREATE TABLE models (id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR);
    CREATE TABLE lens (id INTEGER PRIMARY KEY AUTOINCREMENT, name VARCHAR);
    CREATE TABLE images (id INTEGER PRIMARY KEY AUTOINCREMENT, group_id INTEGER, film_id INTEGER,
      width INTEGER, height INTEGER, filename VARCHAR, maker_id INTEGER, model_id INTEGER, lens_id INTEGER,
      camera_id INTEGER, exposure REAL, aperture REAL, iso REAL, focal_length REAL, focus_distance REAL,
      datetime_taken INTEGER, flags INTEGER, output_width INTEGER, output_height INTEGER, crop REAL,
      raw_parameters INTEGER, raw_black INTEGER, raw_maximum INTEGER, orientation INTEGER, longitude REAL,
      latitude REAL, altitude REAL, color_matrix BLOB, colorspace INTEGER, version INTEGER, max_version INTEGER,
      write_timestamp INTEGER, history_end INTEGER, position INTEGER, aspect_ratio REAL, exposure_bias REAL,
      import_timestamp INTEGER DEFAULT -1, change_timestamp INTEGER DEFAULT -1, export_timestamp INTEGER DEFAULT -1,
      print_timestamp INTEGER DEFAULT -1, thumb_timestamp INTEGER DEFAULT -1, thumb_maxmip INTEGER DEFAULT 0);
    CREATE TABLE history (imgid INTEGER, num INTEGER, module INTEGER, operation VARCHAR(256), op_params BLOB,
      enabled INTEGER, blendop_params BLOB, blendop_version INTEGER, multi_priority INTEGER,
      multi_name VARCHAR(256), multi_name_hand_edited INTEGER);
    CREATE TABLE masks_history (imgid INTEGER, num INTEGER, formid INTEGER, form INTEGER, name VARCHAR(256),
      version INTEGER, points BLOB, points_count INTEGER, source BLOB);
    CREATE TABLE color_labels (imgid INTEGER, color INTEGER);
    CREATE TABLE module_order (imgid INTEGER PRIMARY KEY, version INTEGER, iop_list VARCHAR);
    CREATE TABLE history_hash (imgid INTEGER PRIMARY KEY, basic_hash BLOB, auto_hash BLOB, current_hash BLOB, mipmap_hash BLOB);
    INSERT INTO film_rolls (id, access_timestamp, folder) VALUES (1, 1700000000, '/photos/2026/iceland');
    INSERT INTO makers (id, name) VALUES (1, 'Fujifilm');
    INSERT INTO models (id, name) VALUES (1, 'X-T5');
    INSERT INTO lens (id, name) VALUES (1, 'XF16-55mmF2.8 R LM WR');
    """)
    return db
}
