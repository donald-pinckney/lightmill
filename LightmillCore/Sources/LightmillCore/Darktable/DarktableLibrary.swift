import Foundation

/// An image as darktable's library knows it.
public struct LibraryImage: Equatable, Sendable, Identifiable {
    public var id: Int64
    public var filmRollID: Int64
    /// darktable's grouping: images sharing a group id are grouped behind the image whose
    /// id it is.
    public var groupID: Int64
    public var folder: String
    public var filename: String
    public var version: Int64
    /// 0–5 stars.
    public var rating: Int
    public var rejected: Bool
    /// darktable colour labels: 0 red, 1 yellow, 2 green, 3 blue, 4 purple.
    public var colorLabels: Set<Int>
    public var dateTaken: Date?
    public var width: Int
    public var height: Int
    public var maker: String?
    public var model: String?
    public var lens: String?
    public var exposureTime: Double?
    public var aperture: Double?
    public var iso: Double?
    public var focalLength: Double?
    public var exposureBias: Double?
    public var historyEnd: Int
    /// Raw file orientation, as darktable orientation bits.
    public var orientation: Int32

    public var path: String { (folder as NSString).appendingPathComponent(filename) }

    /// darktable's sidecar name: "IMG_0001.CR3.xmp", or "IMG_0001_01.CR3.xmp" for duplicates.
    public var sidecarPath: String {
        guard version > 0 else { return path + ".xmp" }
        let ext = (filename as NSString).pathExtension
        let stem = (filename as NSString).deletingPathExtension
        return (folder as NSString).appendingPathComponent(String(format: "%@_%02lld.%@.xmp", stem, version, ext))
    }
}

public struct FilmRoll: Equatable, Sendable, Identifiable {
    public var id: Int64
    public var folder: String
    public var lastAccess: Date?
}

/// Reads and writes darktable's `library.db`.
///
/// Lightmill edits the history (`history`, `images.history_end`, `module_order`), ratings,
/// rejects and colour labels. It never changes the schema and leaves everything else
/// alone. Masks (`masks_history`) are kept as they are.
public final class DarktableLibrary {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notADarktableLibrary
        case newerSchema(found: Int, known: Int)
        case readOnly
        case imageNotFound(Int64)

        public var description: String {
            switch self {
            case .notADarktableLibrary: return localized("This isn't a darktable library.")
            case let .newerSchema(found, known):
                return localized("This library is from a newer darktable (schema \(found); Lightmill knows up to \(known)). It's open read-only.")
            case .readOnly: return localized("The library is open read-only.")
            case .imageNotFound(let id): return localized("Image \(id) isn't in the library.")
            }
        }
    }

    /// The newest schema Lightmill has been checked against (darktable 5.x).
    public static let knownSchemaVersion = 57
    /// The oldest schema with the tables and columns Lightmill uses.
    public static let oldestSchemaVersion = 40

    public let db: SQLiteDatabase
    /// The library.db file.
    public let path: String
    public let schemaVersion: Int
    public let writable: Bool
    let imageColumns: Set<String>

    /// Opens a library. Libraries from a newer darktable open read-only.
    public init(path: String, readOnly: Bool = false) throws {
        self.path = path
        let probe = try SQLiteDatabase(path: path, readOnly: true)
        guard try probe.tableExists("images"), try probe.tableExists("history"), try probe.tableExists("film_rolls") else {
            throw Failure.notADarktableLibrary
        }
        var version = 0
        if try probe.tableExists("db_info"),
           let v = try probe.query("SELECT value FROM db_info WHERE key = 'version'").first?["value"]?.int {
            version = Int(v)
        }
        schemaVersion = version
        writable = !readOnly && version <= Self.knownSchemaVersion && version >= Self.oldestSchemaVersion
        db = writable ? try SQLiteDatabase(path: path) : probe
        imageColumns = try db.columns(of: "images")
    }

    // MARK: - Reading

    public func filmRolls() throws -> [FilmRoll] {
        try db.query("SELECT id, folder, access_timestamp FROM film_rolls ORDER BY folder").map {
            FilmRoll(id: $0["id"]?.int ?? 0, folder: $0["folder"]?.string ?? "",
                     lastAccess: $0["access_timestamp"]?.int.flatMap(DarktableTime.date(fromSeconds:)))
        }
    }

    /// Images, optionally limited to one film roll, in capture order.
    public func images(filmRoll: Int64? = nil) throws -> [LibraryImage] {
        let joins = (try? db.tableExists("makers")) == true && imageColumns.contains("maker_id")
        let lensJoin = (try? db.tableExists("lens")) == true && imageColumns.contains("lens_id")
        var sql = """
        SELECT i.id, \(imageColumns.contains("group_id") ? "i.group_id" : "i.id AS group_id"), i.film_id, f.folder, i.filename, i.version, i.flags, i.datetime_taken, i.width, i.height,
               i.exposure, i.aperture, i.iso, i.focal_length, i.history_end, i.orientation
               \(imageColumns.contains("exposure_bias") ? ", i.exposure_bias" : "")
               \(joins ? ", mk.name AS maker, md.name AS model" : "")
               \(lensJoin ? ", ln.name AS lens" : "")
        FROM images i JOIN film_rolls f ON f.id = i.film_id
        \(joins ? "LEFT JOIN makers mk ON mk.id = i.maker_id LEFT JOIN models md ON md.id = i.model_id" : "")
        \(lensJoin ? "LEFT JOIN lens ln ON ln.id = i.lens_id" : "")
        """
        var params: [SQLiteDatabase.Value] = []
        if let filmRoll { sql += " WHERE i.film_id = ?"; params.append(.int(filmRoll)) }
        sql += " ORDER BY i.datetime_taken, i.filename, i.version"
        let rows = try db.query(sql, params)

        var labels: [Int64: Set<Int>] = [:]
        for row in try db.query("SELECT imgid, color FROM color_labels") {
            if let id = row["imgid"]?.int, let c = row["color"]?.int { labels[id, default: []].insert(Int(c)) }
        }

        return rows.map { r in
            let flags = r["flags"]?.int ?? 0
            let id = r["id"]?.int ?? 0
            return LibraryImage(
                id: id, filmRollID: r["film_id"]?.int ?? 0, groupID: r["group_id"]?.int ?? id, folder: r["folder"]?.string ?? "",
                filename: r["filename"]?.string ?? "", version: r["version"]?.int ?? 0,
                rating: Int(flags & 0x7) == 6 ? 0 : min(5, Int(flags & 0x7)), rejected: flags & 0x8 != 0,
                colorLabels: labels[id] ?? [],
                dateTaken: r["datetime_taken"]?.int.flatMap(DarktableTime.date(fromGTimeSpan:)),
                width: Int(r["width"]?.int ?? 0), height: Int(r["height"]?.int ?? 0),
                maker: r["maker"]?.string, model: r["model"]?.string, lens: r["lens"]?.string,
                exposureTime: r["exposure"]?.double, aperture: r["aperture"]?.double, iso: r["iso"]?.double,
                focalLength: r["focal_length"]?.double, exposureBias: r["exposure_bias"]?.double,
                historyEnd: Int(r["history_end"]?.int ?? 0), orientation: Int32(clamping: r["orientation"]?.int ?? 0))
        }
    }

    /// darktable's data.db beside the library, which names the tags and metadata keys.
    var dataDatabase: SQLiteDatabase? {
        let data = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent("data.db")
        guard FileManager.default.fileExists(atPath: data) else { return nil }
        return try? SQLiteDatabase(path: data, readOnly: true)
    }

    /// Each image's tags, as darktable writes them ("places|Spain|Granada"), from the
    /// library (`tagged_images`) and the tag names in data.db. darktable's own
    /// "darktable|…" tags are included; callers skip them.
    public func tags() throws -> [Int64: [String]] {
        guard try db.tableExists("tagged_images"), let data = dataDatabase, try data.tableExists("tags") else { return [:] }
        var names: [Int64: String] = [:]
        for r in try data.query("SELECT id, name FROM tags") {
            if let id = r["id"]?.int, let n = r["name"]?.string { names[id] = n }
        }
        var out: [Int64: [String]] = [:]
        for r in try db.query("SELECT imgid, tagid FROM tagged_images ORDER BY imgid, position") {
            if let img = r["imgid"]?.int, let tag = r["tagid"]?.int, let n = names[tag] { out[img, default: []].append(n) }
        }
        return out
    }

    /// darktable's metadata keys (`dt_metadata_t`) and Lightmill's names for them. Internal
    /// ones (darktable's image id, the preserved file name) aren't carried over.
    public static let metadataKeys: [Int64: String] = [
        0: "creator", 1: "publisher", 2: "title", 3: "description", 4: "rights", 5: "notes", 6: "version_name",
    ]

    /// Each image's free-text metadata, by Lightmill's field names.
    public func metadata() throws -> [Int64: [String: String]] {
        guard try db.tableExists("meta_data") else { return [:] }
        var out: [Int64: [String: String]] = [:]
        for r in try db.query("SELECT id, key, value FROM meta_data") {
            guard let img = r["id"]?.int, let key = r["key"]?.int, let name = Self.metadataKeys[key],
                  let value = r["value"]?.string, !value.isEmpty else { continue }
            out[img, default: [:]][name] = value
        }
        return out
    }

    /// Where each geotagged image was taken: latitude and longitude in degrees, altitude
    /// in metres if known.
    public func locations() throws -> [Int64: (latitude: Double, longitude: Double, altitude: Double?)] {
        guard imageColumns.contains("latitude"), imageColumns.contains("longitude") else { return [:] }
        let alt = imageColumns.contains("altitude") ? ", altitude" : ""
        var out: [Int64: (Double, Double, Double?)] = [:]
        for r in try db.query("SELECT id, latitude, longitude\(alt) FROM images WHERE latitude IS NOT NULL AND longitude IS NOT NULL") {
            if let id = r["id"]?.int, let lat = r["latitude"]?.double, let lon = r["longitude"]?.double {
                out[id] = (lat, lon, r["altitude"]?.double)
            }
        }
        return out
    }

    public func image(id: Int64) throws -> LibraryImage {
        guard let image = try images().first(where: { $0.id == id }) else { throw Failure.imageNotFound(id) }
        return image
    }

    public func history(imageID: Int64) throws -> EditHistory {
        let rows = try db.query("""
            SELECT num, operation, op_params, module, enabled, blendop_params, blendop_version,
                   multi_priority, multi_name, multi_name_hand_edited
            FROM history WHERE imgid = ? ORDER BY num
            """, [.int(imageID)])
        let items = rows.map { r in
            HistoryItem(operation: r["operation"]?.string ?? "", moduleVersion: Int32(clamping: r["module"]?.int ?? 0),
                        enabled: (r["enabled"]?.int ?? 1) != 0, params: r["op_params"]?.data ?? Data(),
                        blendVersion: Int32(clamping: r["blendop_version"]?.int ?? 0), blendParams: r["blendop_params"]?.data ?? Data(),
                        multiPriority: Int32(clamping: r["multi_priority"]?.int ?? 0), multiName: r["multi_name"]?.string ?? "",
                        multiNameHandEdited: (r["multi_name_hand_edited"]?.int ?? 0) != 0)
        }
        let end = try db.query("SELECT history_end FROM images WHERE id = ?", [.int(imageID)]).first?["history_end"]?.int
        var order = ModuleOrder.v50
        if try db.tableExists("module_order"),
           let row = try db.query("SELECT version, iop_list FROM module_order WHERE imgid = ?", [.int(imageID)]).first {
            order = ModuleOrder(version: Int32(clamping: row["version"]?.int ?? 4), iopList: row["iop_list"]?.string)
        }
        return EditHistory(items: items, end: end.map(Int.init) ?? items.count, order: order)
    }

    // MARK: - Writing

    /// Replaces an image's history. Rows for unchanged history items are rewritten
    /// identically; `masks_history` rows past the new end of the history are removed,
    /// since darktable ties them to history numbers.
    public func saveHistory(_ history: EditHistory, imageID: Int64) throws {
        guard writable else { throw Failure.readOnly }
        try db.transaction {
            try db.query("DELETE FROM history WHERE imgid = ?", [.int(imageID)])
            for (num, item) in history.items.enumerated() {
                try db.query("""
                    INSERT INTO history (imgid, num, module, operation, op_params, enabled, blendop_params,
                                         blendop_version, multi_priority, multi_name, multi_name_hand_edited)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [.int(imageID), .int(Int64(num)), .int(Int64(item.moduleVersion)), .text(item.operation),
                          .blob(item.params), .int(item.enabled ? 1 : 0),
                          item.blendParams.isEmpty ? .null : .blob(item.blendParams), .int(Int64(item.blendVersion)),
                          .int(Int64(item.multiPriority)), .text(item.multiName), .int(item.multiNameHandEdited ? 1 : 0)])
            }
            if try db.tableExists("masks_history") {
                try db.query("DELETE FROM masks_history WHERE imgid = ? AND num >= ?",
                             [.int(imageID), .int(Int64(history.items.count))])
            }
            var set = "history_end = ?"
            var params: [SQLiteDatabase.Value] = [.int(Int64(history.end))]
            if imageColumns.contains("change_timestamp") {
                set += ", change_timestamp = ?"
                params.append(.int(DarktableTime.gTimeSpan(from: Date())))
            }
            params.append(.int(imageID))
            try db.query("UPDATE images SET \(set) WHERE id = ?", params)
            if try db.tableExists("module_order") {
                try db.query("INSERT OR REPLACE INTO module_order (imgid, version, iop_list) VALUES (?, ?, ?)",
                             [.int(imageID), .int(Int64(history.order.version)),
                              history.order.iopList.map { .text($0) } ?? .null])
            }
            // Make darktable regenerate its thumbnail for this image.
            if try db.tableExists("history_hash") {
                try db.query("UPDATE history_hash SET mipmap_hash = NULL WHERE imgid = ?", [.int(imageID)])
            }
        }
    }

    public func setRating(_ rating: Int, rejected: Bool, imageID: Int64) throws {
        guard writable else { throw Failure.readOnly }
        let stars = Int64(clamp(rating, 0, 5))
        try db.query("UPDATE images SET flags = (flags & ~15) | ? WHERE id = ?",
                     [.int(stars | (rejected ? 8 : 0)), .int(imageID)])
    }

    public func setColorLabels(_ labels: Set<Int>, imageID: Int64) throws {
        guard writable else { throw Failure.readOnly }
        try db.transaction {
            try db.query("DELETE FROM color_labels WHERE imgid = ?", [.int(imageID)])
            for c in labels.sorted() {
                try db.query("INSERT INTO color_labels (imgid, color) VALUES (?, ?)", [.int(imageID), .int(Int64(c))])
            }
        }
    }
}

/// darktable's timestamps.
public enum DarktableTime {
    /// Seconds from 0001-01-01T00:00:00 to the Unix epoch.
    static let originToUnix: Int64 = 62_135_596_800

    /// `datetime_taken` and the other image timestamps: microseconds since
    /// 0001-01-01 00:00:00 (darktable's GTimeSpan). Taken times are naive local time;
    /// they're returned as if UTC, which keeps the wall-clock reading intact.
    public static func date(fromGTimeSpan v: Int64) -> Date? {
        guard v > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(v) / 1_000_000 - Double(originToUnix))
    }

    public static func gTimeSpan(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 + Double(originToUnix)) * 1_000_000)
    }

    /// `film_rolls.access_timestamp`: seconds since the Unix epoch.
    public static func date(fromSeconds v: Int64) -> Date? { v > 0 ? Date(timeIntervalSince1970: Double(v)) : nil }
}
