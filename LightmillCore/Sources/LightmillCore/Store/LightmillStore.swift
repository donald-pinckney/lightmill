import Foundation

// MARK: - Records

/// What Lightmill knows about a photo file. Immutable once imported.
public struct PhotoInfo: Equatable, Sendable {
    public var key: PhotoKey
    public var filename: String
    public var captureTime: Date?
    public var maker: String?
    public var model: String?
    public var lens: String?
    public var width: Int
    public var height: Int
    /// Camera exposure compensation, EV.
    public var exposureBias: Double?
    /// darktable orientation bits of the file.
    public var orientation: Int32

    public init(key: PhotoKey, filename: String, captureTime: Date? = nil, maker: String? = nil, model: String? = nil,
                lens: String? = nil, width: Int = 0, height: Int = 0, exposureBias: Double? = nil, orientation: Int32 = 0) {
        self.key = key; self.filename = filename; self.captureTime = captureTime
        self.maker = maker; self.model = model; self.lens = lens
        self.width = width; self.height = height; self.exposureBias = exposureBias; self.orientation = orientation
    }

    /// The photo's id: derived from its content, so every device importing the same file
    /// agrees on it without talking to each other.
    public var id: String { key.description }

    /// The camera's name to show: "Canon EOS R100", not "Canon Canon EOS R100". Many
    /// cameras repeat the make in the model, sometimes spelled differently ("NIKON
    /// CORPORATION", "NIKON Z fc"; "OM Digital Solutions", "OM-1"), so the model stands
    /// alone when it starts with the make's first word.
    public var camera: String? { Self.camera(maker: maker, model: model) }

    public static func camera(maker: String?, model: String?) -> String? {
        let maker = maker?.trimmingCharacters(in: .whitespaces), model = model?.trimmingCharacters(in: .whitespaces)
        guard let model, !model.isEmpty else { return maker?.isEmpty == false ? maker : nil }
        guard let maker, !maker.isEmpty, let first = maker.split(separator: " ").first else { return model }
        return model.lowercased().hasPrefix(first.lowercased()) ? model : maker + " " + model
    }

    /// Whether the file is a camera raw (by its extension), so its develop starts from
    /// the scene-referred defaults rather than from the photo as it is.
    public var isRaw: Bool { Self.isRaw(filename: filename) }

    public static func isRaw(filename: String) -> Bool {
        let ext = (filename as NSString).pathExtension.lowercased()
        return rawExtensions.contains(ext)
    }

    /// Camera raw extensions, including DNG (and so Apple ProRAW).
    public static let rawExtensions: Set<String> = [
        "3fr", "ari", "arw", "bay", "cap", "cr2", "cr3", "crw", "dcr", "dcs", "dng", "drf", "eip", "erf",
        "fff", "gpr", "iiq", "k25", "kdc", "mdc", "mef", "mos", "mrw", "nef", "nrw", "orf", "pef", "ptx",
        "pxn", "raf", "raw", "rwl", "rw2", "rwz", "sr2", "srf", "srw", "x3f",
    ]
}

/// A photo with its current ratings and labels, for library views.
public struct PhotoSummary: Equatable, Sendable, Identifiable {
    public var info: PhotoInfo
    public var rating: Int
    public var rejected: Bool
    public var colorLabels: Set<Int>
    public var addedTime: Date
    /// The shoot (import batch) the photo belongs to.
    public var shootID: String? = nil
    /// The stack the photo is in, if any.
    public var stackID: String? = nil
    /// When a query collapses stacks: how many of the results this entry stands for.
    public var stackSize: Int = 1
    public var id: String { info.id }
}

/// Where a photo's original raw file can be found.
public enum OriginalLocation: Equatable, Hashable, Sendable {
    /// Stored by Lightmill (paid tier). `storageKey` is the object's key in Lightmill's storage.
    case cloud(storageKey: String)
    /// In a linked storage provider, e.g. ("dropbox", "/Photos/2026/DSCF0001.RAF").
    case provider(name: String, path: String)
    /// On one device's disk. `locator` is device-specific (a path or a bookmark) and only
    /// meaningful on that device.
    case device(id: String, locator: Data)

    /// Stored and synced, so these don't change (StoredNamesTests).
    var kind: String {
        switch self { case .cloud: "cloud"; case .provider: "provider"; case .device: "device" }
    }

    /// Stable id for this location of this photo.
    var locationID: String {
        switch self {
        case .cloud(let k): return "cloud:\(k)"
        case .provider(let n, let p): return "provider:\(n):\(p)"
        case .device(let id, _): return "device:\(id)"
        }
    }
}

/// A reduced-size, scene-referred copy of the raw stage output.
public struct ProxyInfo: Equatable, Sendable {
    public var kind: String          // e.g. "proxy512"
    public var format: String        // e.g. "jxl-f16"
    public var width: Int
    public var height: Int
    public var storageKey: String
    public var contentHash: String

    public init(kind: String, format: String, width: Int, height: Int, storageKey: String, contentHash: String) {
        self.kind = kind; self.format = format; self.width = width; self.height = height
        self.storageKey = storageKey; self.contentHash = contentHash
    }
}

public struct ExportJob: Equatable, Sendable, Identifiable {
    public enum Status: String, Sendable { case requested, claimed, done, failed, cancelled }
    public var id: String
    public var photoID: String
    /// Export settings, encoded by the app (format, size, colour space…).
    public var settings: Data
    public var requestedBy: String
    public var requestedTime: Date
    public var status: Status
    public var claimedBy: String?
    /// Where the result went (a storage key or a description), once done.
    public var result: String?
}

// MARK: - Store

/// Lightmill's own database: one SQLite file per device, the source of truth for that
/// device, synced with the service through `SyncTransport`.
///
/// Every synced table carries a `clock` (an encoded HLC) and a `deleted` tombstone, and
/// every change, local or remote, goes through one rule: a row is replaced only by a
/// change with a newer clock. The server applies the same rule (`InMemorySyncServer` is
/// the reference), so all devices converge on the same state.
///
/// Granularity is chosen so independent edits don't collide:
/// - ratings, labels, metadata, shoot, stack and trash state are one row per field;
/// - each module instance of an edit is its own row;
/// - keywords, albums, shoots and stacks are rows of their own, and each keyword or album
///   membership is its own row, so concurrent adds from two devices both survive.
///
/// Changes from a newer version of Lightmill (a table or column this version doesn't know)
/// are kept aside and applied once this device's schema catches up.
public final class LightmillStore {
    public let db: SQLiteDatabase
    public let clock: HLCClock
    public var deviceID: String { clock.device }
    /// Wall-clock milliseconds, injectable for tests.
    let now: () -> Int64
    var currentDate: Date { Date(timeIntervalSince1970: Double(now()) / 1000) }

    /// Library undo (see `undoable`): steps recorded in this session.
    var undoStack: [UndoStep] = []
    var redoStack: [UndoStep] = []
    var recording: UndoRecorder?
    var undoSuppressed = false

    public struct Table: Sendable {
        public let name: String
        public let keys: [String]
        public let values: [String]
    }

    /// Synced tables and their columns. Changes from the network are checked against this
    /// list before any SQL is built from them.
    public static let tables: [String: Table] = Dictionary(uniqueKeysWithValues: [
        Table(name: "photos", keys: ["id"], values: ["content_hash", "version", "filename", "capture_time", "maker",
                                                      "model", "lens", "width", "height", "exposure_bias",
                                                      "orientation", "added_time"]),
        Table(name: "photo_fields", keys: ["photo_id", "field"], values: ["value"]),
        Table(name: "keywords", keys: ["id"], values: ["name", "parent_id"]),
        Table(name: "photo_keywords", keys: ["photo_id", "keyword_id"], values: []),
        Table(name: "albums", keys: ["id"], values: ["kind", "name", "parent_id", "cover_photo_id", "query",
                                                      "position", "created_time"]),
        Table(name: "album_photos", keys: ["album_id", "photo_id"], values: ["position"]),
        Table(name: "shoots", keys: ["id"], values: ["name", "source", "created_time"]),
        Table(name: "stacks", keys: ["id"], values: ["cover_photo_id"]),
        Table(name: "settings", keys: ["key"], values: ["value"]),
        Table(name: "module_instances", keys: ["photo_id", "operation", "multi_priority"],
              values: ["module_version", "enabled", "params", "blend_version", "blend_params", "multi_name",
                       "multi_name_hand_edited"]),
        Table(name: "photo_pipe", keys: ["photo_id"], values: ["order_version", "iop_list"]),
        Table(name: "originals", keys: ["photo_id", "location_id"], values: ["kind", "device_id", "provider", "locator"]),
        Table(name: "proxies", keys: ["photo_id", "kind"], values: ["format", "width", "height", "storage_key", "content_hash"]),
        Table(name: "export_jobs", keys: ["id"], values: ["photo_id", "settings", "requested_by", "requested_time",
                                                          "status", "claimed_by", "result"]),
        Table(name: "devices", keys: ["id"], values: ["name", "platform", "last_seen"]),
    ].map { ($0.name, $0) })

    /// The version of a library this Lightmill writes, in the database's `user_version`.
    /// Each version has a step in `upgrades` (Upgrades.swift) that makes it from the one
    /// before.
    /// 1: first version. 2: keywords as objects (replacing `photo_tags`), albums, shoots,
    /// stacks, settings.
    public static let schemaVersion = 2

    /// The library was last used by a newer Lightmill (its version is above
    /// `schemaVersion`). It can be read, but every write throws `StoreError.newerLibrary`:
    /// this version may not understand what the newer one stores.
    public var isReadOnly: Bool { db.writeRefusal != nil }

    /// Opens a device's library, making it if there isn't one and upgrading an older one.
    /// Throws `StoreError.upgradeFailed` if a step of the upgrade fails; the library is
    /// then as it was before that step. A newer library opens read-only (`isReadOnly`).
    public convenience init(path: String, device: String,
                            now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) throws {
        try self.init(path: path, device: device, now: now, upgrades: Self.upgrades)
    }

    /// With other upgrade steps than this version's, for tests.
    init(path: String, device: String, now: @escaping () -> Int64, upgrades: [Upgrade]) throws {
        clock = HLCClock(device: device, now: now)
        self.now = now
        let newest = upgrades.last?.version ?? 0
        db = try Self.openDatabase(path: path, newest: newest)
        if try db.userVersion() > newest {
            try db.refuseWrites(throwing: StoreError.newerLibrary)
            return
        }
        // Never hand out a clock older than what's already stored. (Before upgrading:
        // steps write rows too, and an old library doesn't have every table yet.)
        for name in Self.tables.keys where try db.tableExists(name) {
            if let max = try db.query("SELECT MAX(clock) AS c FROM \(name)").first?["c"]?.string, let hlc = HLC(encoded: max) {
                clock.observe(hlc)
            }
        }
        try upgrade(with: upgrades)
    }

    /// A library newer than `newest` is opened so that this process can't write its file at
    /// all, not even the housekeeping SQLite does by itself (moving a write-ahead log's
    /// contents into the file on closing). So its version is read that way first.
    private static func openDatabase(path: String, newest: Int) throws -> SQLiteDatabase {
        func openIfNewer() -> SQLiteDatabase? {
            guard let db = try? SQLiteDatabase(path: path, readOnly: true), let version = try? db.userVersion(),
                  version > newest else { return nil }
            return db
        }
        if let newer = openIfNewer() { return newer }
        let db = try SQLiteDatabase(path: path, create: true)
        // An app that crashed while writing leaves a journal, and nothing can read the file
        // until SQLite has put back what the unfinished change replaced. Reading the
        // version here did that, so a newer library can be opened as above now.
        if try db.userVersion() > newest, let newer = openIfNewer() { return newer }
        return db
    }

    /// Changes kept aside for a newer schema.
    public var deferredChangeCount: Int {
        Int((try? db.query("SELECT COUNT(*) AS n FROM sync_deferred").first?["n"]?.int) ?? 0)
    }

    // MARK: Generic row writes

    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    /// Applies a change if it's newer than the stored row. Returns whether it took effect.
    @discardableResult
    func upsert(_ c: SyncChange) throws -> Bool {
        guard let t = Self.tables[c.table] else { throw StoreError.unknownTable(c.table) }
        return try upsert(c, into: t)
    }

    /// The same for a table with the columns given: an upgrade step's own, which may not be
    /// today's.
    @discardableResult
    func upsert(_ c: SyncChange, into t: Table) throws -> Bool {
        guard Set(c.key.keys) == Set(t.keys) else { throw StoreError.badKey(c.table) }
        let unknown = Set(c.values.keys).subtracting(t.values)
        guard unknown.isEmpty else { throw StoreError.unknownColumns(c.table, unknown.sorted()) }

        let cols = t.keys + t.values + ["clock", "deleted"]
        let params: [SQLiteDatabase.Value] = t.keys.map { c.key[$0]!.sqlite } + t.values.map { (c.values[$0] ?? .null).sqlite }
            + [.text(c.clock), .int(c.deleted ? 1 : 0)]
        let updates = (t.values + ["clock", "deleted"]).map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
        let before = try db.query("SELECT total_changes() AS n").first?["n"]?.int ?? 0
        try db.query("""
            INSERT INTO \(t.name) (\(cols.joined(separator: ", "))) VALUES (\(cols.map { _ in "?" }.joined(separator: ", ")))
            ON CONFLICT (\(t.keys.joined(separator: ", "))) DO UPDATE SET \(updates) WHERE excluded.clock > \(t.name).clock
            """, params)
        let after = try db.query("SELECT total_changes() AS n").first?["n"]?.int ?? 0
        return after > before
    }

    /// Writes a local change: stamps it with a new clock, applies it, and queues it for upload.
    func write(_ table: String, key: [String: SyncValue], values: [String: SyncValue] = [:], deleted: Bool = false) throws {
        if let recording { try recording.noteBefore(table: table, key: key, store: self) }
        let change = SyncChange(table: table, key: key, values: values, clock: clock.tick().encoded, deleted: deleted)
        try upsert(change)
        try queueForUpload(change)
    }

    func queueForUpload(_ change: SyncChange) throws {
        try db.query("INSERT INTO sync_outbox (change) VALUES (?)", [.blob(try encoder.encode(change))])
    }

    func live(_ table: String, where clause: String, _ params: [SQLiteDatabase.Value]) throws -> [[String: SQLiteDatabase.Value]] {
        try db.query("SELECT * FROM \(table) WHERE deleted = 0 AND \(clause)", params)
    }

    // MARK: Photos

    /// Adds a photo, or does nothing if it's already in the library.
    public func addPhoto(_ p: PhotoInfo, addedTime: Date = Date()) throws {
        if try photo(p.id) != nil { return }
        try write("photos", key: ["id": .text(p.id)], values: [
            "content_hash": .text(p.key.contentHash), "version": .int(Int64(p.key.version)), "filename": .text(p.filename),
            "capture_time": p.captureTime.map { .double($0.timeIntervalSince1970) } ?? .null,
            "maker": p.maker.map(SyncValue.text) ?? .null, "model": p.model.map(SyncValue.text) ?? .null,
            "lens": p.lens.map(SyncValue.text) ?? .null, "width": .int(Int64(p.width)), "height": .int(Int64(p.height)),
            "exposure_bias": p.exposureBias.map(SyncValue.double) ?? .null, "orientation": .int(Int64(p.orientation)),
            "added_time": .double(addedTime.timeIntervalSince1970),
        ])
    }

    /// Deletes a photo for good, with everything that belongs to it: its marks and other
    /// fields, edit, keywords, album memberships, original locations and proxy records.
    /// (Left behind, they came back if the same photo was imported again: still in the
    /// trash, with its old marks.) Deletions sync like any change.
    public func removePhoto(_ id: String) throws {
        guard let row = try live("photos", where: "id = ?", [.text(id)]).first else { return }
        for table in Self.tables.values where table.keys.contains("photo_id") {
            for r in try live(table.name, where: "photo_id = ?", [.text(id)]) {
                var key: [String: SyncValue] = [:], cols: [String: SyncValue] = [:]
                for k in table.keys { key[k] = SyncValue(r[k]) }
                for v in table.values { cols[v] = SyncValue(r[v]) }
                try write(table.name, key: key, values: cols, deleted: true)
            }
        }
        _ = try db.query("DELETE FROM local_history WHERE photo_id = ?", [.text(id)])   // this device's edit history
        var values: [String: SyncValue] = [:]
        for col in Self.tables["photos"]!.values { values[col] = SyncValue(row[col]) }
        try write("photos", key: ["id": .text(id)], values: values, deleted: true)
    }

    func info(from r: [String: SQLiteDatabase.Value]) -> PhotoInfo {
        PhotoInfo(key: PhotoKey(contentHash: r["content_hash"]?.string ?? "", version: Int(r["version"]?.int ?? 0)),
                  filename: r["filename"]?.string ?? "",
                  captureTime: r["capture_time"]?.double.map(Date.init(timeIntervalSince1970:)),
                  maker: r["maker"]?.string, model: r["model"]?.string, lens: r["lens"]?.string,
                  width: Int(r["width"]?.int ?? 0), height: Int(r["height"]?.int ?? 0),
                  exposureBias: r["exposure_bias"]?.double, orientation: Int32(r["orientation"]?.int ?? 0))
    }

    public func photo(_ id: String) throws -> PhotoInfo? {
        try live("photos", where: "id = ?", [.text(id)]).first.map(info(from:))
    }

    /// The library (not counting the trash), in capture order, with ratings and labels.
    public func photos(minimumRating: Int = 0, includeRejected: Bool = true) throws -> [PhotoSummary] {
        var q = PhotoQuery()
        if minimumRating > 0 { q.all.append(.rating(min: minimumRating, max: 5)) }
        if !includeRejected { q.all.append(.rejected(false)) }
        return try photos(matching: q)
    }

    /// One photo's summary, whether or not it's in the trash.
    public func summary(_ id: String) throws -> PhotoSummary? {
        try summaries(where: "p.id = ?", [.text(id)], order: "p.id").first
    }

    /// The columns every summary needs, for `photos p`.
    static let summaryColumns = """
        p.*,
          (SELECT value FROM photo_fields f WHERE f.photo_id = p.id AND f.field = 'rating' AND f.deleted = 0) AS f_rating,
          (SELECT value FROM photo_fields f WHERE f.photo_id = p.id AND f.field = 'rejected' AND f.deleted = 0) AS f_rejected,
          (SELECT value FROM photo_fields f WHERE f.photo_id = p.id AND f.field = 'color_labels' AND f.deleted = 0) AS f_labels,
          (SELECT value FROM photo_fields f WHERE f.photo_id = p.id AND f.field = 'shoot' AND f.deleted = 0) AS f_shoot,
          (SELECT value FROM photo_fields f WHERE f.photo_id = p.id AND f.field = 'stack' AND f.deleted = 0) AS f_stack
        """

    func summaries(where clause: String, _ params: [SQLiteDatabase.Value], order: String) throws -> [PhotoSummary] {
        try db.query("SELECT \(Self.summaryColumns) FROM photos p WHERE p.deleted = 0 AND (\(clause)) ORDER BY \(order)", params)
            .map(summary(from:))
    }

    func summary(from r: [String: SQLiteDatabase.Value]) -> PhotoSummary {
        PhotoSummary(info: info(from: r), rating: Int(r["f_rating"]?.int ?? 0), rejected: (r["f_rejected"]?.int ?? 0) != 0,
                     colorLabels: Self.decodeLabels(r["f_labels"]?.string),
                     addedTime: Date(timeIntervalSince1970: r["added_time"]?.double ?? 0),
                     shootID: r["f_shoot"]?.string, stackID: r["f_stack"]?.string)
    }

    // MARK: Per-field metadata

    func setField(_ photoID: String, _ field: String, _ value: SyncValue) throws {
        try write("photo_fields", key: ["photo_id": .text(photoID), "field": .text(field)], values: ["value": value])
    }

    func field(_ photoID: String, _ field: String) throws -> SyncValue? {
        try live("photo_fields", where: "photo_id = ? AND field = ?", [.text(photoID), .text(field)]).first.map { SyncValue($0["value"]) }
    }

    public func setRating(_ stars: Int, for photoID: String) throws { try setField(photoID, "rating", .int(Int64(clamp(stars, 0, 5)))) }
    public func setRejected(_ rejected: Bool, for photoID: String) throws { try setField(photoID, "rejected", .int(rejected ? 1 : 0)) }
    public func setColorLabels(_ labels: Set<Int>, for photoID: String) throws {
        try setField(photoID, "color_labels", .text(labels.sorted().map(String.init).joined(separator: ",")))
    }

    /// Free-text metadata: "title", "description", "creator", "rights", "notes"…
    public func setMetadata(_ key: String, _ value: String?, for photoID: String) throws {
        try setField(photoID, "meta." + key, value.map(SyncValue.text) ?? .null)
    }

    public func metadata(_ key: String, for photoID: String) throws -> String? {
        try field(photoID, "meta." + key)?.string
    }

    static func decodeLabels(_ s: String?) -> Set<Int> {
        Set((s ?? "").split(separator: ",").compactMap { Int($0) })
    }

    // MARK: Edits (as darktable's; the apps' are in EditStorage.swift)

    /// The current edit of a photo. Includes this device's undo history when it's still
    /// consistent with the synced state; changes that arrived from other devices are
    /// appended to it as new steps, so they can be undone like local ones.
    public func edit(for photoID: String) throws -> EditHistory {
        let synced = try syncedInstances(photoID)
        let order = try pipeOrder(photoID)
        if let data = try localHistory(photoID), var local = try? decoder.decode(EditHistory.self, from: data) {
            let current = Dictionary(local.resolved.map { ($0.instance, $0) }, uniquingKeysWith: { $1 })
            let remote = Dictionary(synced.map { ($0.instance, $0) }, uniquingKeysWith: { $1 })
            if current == remote {
                local.order = order ?? local.order
                return local
            }
            // Rebase: bring the local history up to the synced state.
            for item in synced where current[item.instance] != item { local.append(item) }
            for (id, item) in current where remote[id] == nil && item.enabled {
                var off = item
                off.enabled = false
                local.append(off)
            }
            local.order = order ?? local.order
            return local
        }
        return EditHistory(items: synced, order: order ?? .v50)
    }

    /// Saves an edit. Only module instances that changed are written (and synced), so
    /// concurrent edits to different modules on different devices both survive.
    public func saveEdit(_ history: EditHistory, for photoID: String) throws {
        try save(history, local: encoder.encode(history), for: photoID)
    }

    func localHistory(_ photoID: String) throws -> Data? {
        try db.query("SELECT history FROM local_history WHERE photo_id = ?", [.text(photoID)]).first?["history"]?.data
    }

    /// `local`: this device's undo steps, for `local_history`.
    func save(_ history: EditHistory, local: Data, for photoID: String) throws {
        try db.transaction {
            let existing = Dictionary(try syncedInstances(photoID).map { ($0.instance, $0) }, uniquingKeysWith: { $1 })
            let resolved = history.resolved
            for item in resolved where existing[item.instance] != item {
                try write("module_instances", key: instanceKey(photoID, item.instance), values: [
                    "module_version": .int(Int64(item.moduleVersion)), "enabled": .int(item.enabled ? 1 : 0),
                    "params": .blob(item.params), "blend_version": .int(Int64(item.blendVersion)),
                    "blend_params": .blob(item.blendParams), "multi_name": .text(item.multiName),
                    "multi_name_hand_edited": .int(item.multiNameHandEdited ? 1 : 0),
                ])
            }
            var changed = resolved.contains { existing[$0.instance] != $0 }
            let kept = Set(resolved.map(\.instance))
            for (id, _) in existing where !kept.contains(id) {
                try write("module_instances", key: instanceKey(photoID, id), deleted: true)
                changed = true
            }
            if try pipeOrder(photoID) != history.order {
                try write("photo_pipe", key: ["photo_id": .text(photoID)], values: [
                    "order_version": .int(Int64(history.order.version)),
                    "iop_list": history.order.iopList.map(SyncValue.text) ?? .null,
                ])
                changed = true
            }
            // "Edited" means different from where this photo's develop starts (raw or
            // not): saving the defaults at import doesn't count, and resetting clears it.
            if changed {
                let defaults = try defaultEdit(for: photoID).resolved
                let isDefault = Dictionary(resolved.map { ($0.instance, $0) }, uniquingKeysWith: { $1 })
                    == Dictionary(defaults.map { ($0.instance, $0) }, uniquingKeysWith: { $1 })
                if !isDefault {
                    try setField(photoID, "edit_time", .double(currentDate.timeIntervalSince1970))
                } else if try field(photoID, "edit_time").map({ $0 != .null }) ?? false {
                    try setField(photoID, "edit_time", .null)
                }
            }
            try db.query("INSERT OR REPLACE INTO local_history (photo_id, history) VALUES (?, ?)",
                         [.text(photoID), .blob(local)])
        }
    }

    /// Where this photo's develop starts, and what Reset goes back to: the scene-referred
    /// defaults for a raw, the photo as it is for a JPEG or HEIC.
    public func defaultEdit(for photoID: String) throws -> EditHistory {
        .defaults(isRaw: try photo(photoID)?.isRaw ?? true)
    }

    /// When the photo's edit last changed away from the defaults, or nil if it's unedited.
    public func editTime(for photoID: String) throws -> Date? {
        try field(photoID, "edit_time").flatMap { SQLiteDatabase.Value($0).double }.map(Date.init(timeIntervalSince1970:))
    }

    func instanceKey(_ photoID: String, _ id: ModuleInstanceID) -> [String: SyncValue] {
        ["photo_id": .text(photoID), "operation": .text(id.operation), "multi_priority": .int(Int64(id.multiPriority))]
    }

    func syncedInstances(_ photoID: String) throws -> [HistoryItem] {
        try live("module_instances", where: "photo_id = ? ORDER BY clock", [.text(photoID)]).map { r in
            HistoryItem(operation: r["operation"]?.string ?? "", moduleVersion: Int32(r["module_version"]?.int ?? 0),
                        enabled: (r["enabled"]?.int ?? 1) != 0, params: r["params"]?.data ?? Data(),
                        blendVersion: Int32(r["blend_version"]?.int ?? 0), blendParams: r["blend_params"]?.data ?? Data(),
                        multiPriority: Int32(r["multi_priority"]?.int ?? 0), multiName: r["multi_name"]?.string ?? "",
                        multiNameHandEdited: (r["multi_name_hand_edited"]?.int ?? 0) != 0)
        }
    }

    func pipeOrder(_ photoID: String) throws -> ModuleOrder? {
        try live("photo_pipe", where: "photo_id = ?", [.text(photoID)]).first.map {
            ModuleOrder(version: Int32($0["order_version"]?.int ?? 4), iopList: $0["iop_list"]?.string)
        }
    }

    // MARK: Originals

    public func addOriginal(_ location: OriginalLocation, for photoID: String) throws {
        var values: [String: SyncValue] = ["kind": .text(location.kind), "device_id": .null, "provider": .null, "locator": .null]
        switch location {
        case .cloud(let k): values["locator"] = .text(k)
        case .provider(let n, let p): values["provider"] = .text(n); values["locator"] = .text(p)
        case .device(let id, let loc): values["device_id"] = .text(id); values["locator"] = .blob(loc)
        }
        try write("originals", key: ["photo_id": .text(photoID), "location_id": .text(location.locationID)], values: values)
    }

    public func removeOriginal(_ location: OriginalLocation, for photoID: String) throws {
        try write("originals", key: ["photo_id": .text(photoID), "location_id": .text(location.locationID)], deleted: true)
    }

    public func originals(for photoID: String) throws -> [OriginalLocation] {
        try live("originals", where: "photo_id = ? ORDER BY location_id", [.text(photoID)]).compactMap { r in
            switch r["kind"]?.string {
            case "cloud": return r["locator"]?.string.map { .cloud(storageKey: $0) }
            case "provider":
                guard let n = r["provider"]?.string, let p = r["locator"]?.string else { return nil }
                return .provider(name: n, path: p)
            case "device":
                guard let id = r["device_id"]?.string else { return nil }
                return .device(id: id, locator: r["locator"]?.data ?? Data())
            default: return nil
            }
        }
    }

    // MARK: Proxies

    public func setProxy(_ proxy: ProxyInfo, for photoID: String) throws {
        try write("proxies", key: ["photo_id": .text(photoID), "kind": .text(proxy.kind)], values: [
            "format": .text(proxy.format), "width": .int(Int64(proxy.width)), "height": .int(Int64(proxy.height)),
            "storage_key": .text(proxy.storageKey), "content_hash": .text(proxy.contentHash),
        ])
    }

    public func proxy(_ kind: String, for photoID: String) throws -> ProxyInfo? {
        try live("proxies", where: "photo_id = ? AND kind = ?", [.text(photoID), .text(kind)]).first.map {
            ProxyInfo(kind: kind, format: $0["format"]?.string ?? "", width: Int($0["width"]?.int ?? 0),
                      height: Int($0["height"]?.int ?? 0), storageKey: $0["storage_key"]?.string ?? "",
                      contentHash: $0["content_hash"]?.string ?? "")
        }
    }

    // MARK: Export jobs

    /// Queues an export. Any device that has the original can pick it up.
    @discardableResult
    public func requestExport(of photoID: String, settings: Data, id: String = UUID().uuidString.lowercased(),
                              at time: Date = Date()) throws -> String {
        try write("export_jobs", key: ["id": .text(id)], values: [
            "photo_id": .text(photoID), "settings": .blob(settings), "requested_by": .text(deviceID),
            "requested_time": .double(time.timeIntervalSince1970), "status": .text(ExportJob.Status.requested.rawValue),
            "claimed_by": .null, "result": .null,
        ])
        return id
    }

    public func exportJobs(status: ExportJob.Status? = nil) throws -> [ExportJob] {
        let rows = try status.map { try live("export_jobs", where: "status = ? ORDER BY requested_time", [.text($0.rawValue)]) }
            ?? live("export_jobs", where: "1 ORDER BY requested_time", [])
        return rows.map { r in
            ExportJob(id: r["id"]?.string ?? "", photoID: r["photo_id"]?.string ?? "", settings: r["settings"]?.data ?? Data(),
                      requestedBy: r["requested_by"]?.string ?? "",
                      requestedTime: Date(timeIntervalSince1970: r["requested_time"]?.double ?? 0),
                      status: ExportJob.Status(rawValue: r["status"]?.string ?? "") ?? .requested,
                      claimedBy: r["claimed_by"]?.string, result: r["result"]?.string)
        }
    }

    /// Requested exports this device can do: those whose photo has an original here.
    public func exportJobsRunnableHere() throws -> [ExportJob] {
        try exportJobs(status: .requested).filter { job in
            try originals(for: job.photoID).contains { if case .device(let id, _) = $0 { return id == deviceID }; return false }
        }
    }

    func updateJob(_ job: ExportJob, status: ExportJob.Status, claimedBy: String?, result: String?) throws {
        try write("export_jobs", key: ["id": .text(job.id)], values: [
            "photo_id": .text(job.photoID), "settings": .blob(job.settings), "requested_by": .text(job.requestedBy),
            "requested_time": .double(job.requestedTime.timeIntervalSince1970), "status": .text(status.rawValue),
            "claimed_by": claimedBy.map(SyncValue.text) ?? .null, "result": result.map(SyncValue.text) ?? .null,
        ])
    }

    /// Marks a job as taken by this device. If two devices claim the same job before
    /// syncing, the later claim wins and the other device sees it on its next sync; at
    /// worst a photo is exported twice, never lost.
    public func claim(_ job: ExportJob) throws { try updateJob(job, status: .claimed, claimedBy: deviceID, result: nil) }
    public func complete(_ job: ExportJob, result: String) throws { try updateJob(job, status: .done, claimedBy: deviceID, result: result) }
    public func fail(_ job: ExportJob, reason: String) throws { try updateJob(job, status: .failed, claimedBy: deviceID, result: reason) }

    // MARK: Devices

    public func registerDevice(name: String, platform: String, at time: Date = Date()) throws {
        try write("devices", key: ["id": .text(deviceID)], values: [
            "name": .text(name), "platform": .text(platform), "last_seen": .double(time.timeIntervalSince1970),
        ])
    }

    public func deviceName(_ id: String) throws -> String? {
        try live("devices", where: "id = ?", [.text(id)]).first?["name"]?.string
    }

    // MARK: Sync

    public var pendingChangeCount: Int {
        Int((try? db.query("SELECT COUNT(*) AS n FROM sync_outbox").first?["n"]?.int) ?? 0)
    }

    public struct SyncReport: Equatable, Sendable {
        public var pushed: Int
        public var pulled: Int
        public var applied: Int
        /// Changes the server turned away (new photos beyond the account's photo limit).
        /// They stay queued and go again on the next sync.
        public var rejected: Int = 0
    }

    /// Photos on this device the service hasn't accepted because of the account's photo
    /// limit (they're kept and sent again on each sync).
    public var photosWaitingForRoom: Int {
        let rows = (try? db.query("SELECT change FROM sync_outbox")) ?? []
        return rows.compactMap { try? decoder.decode(SyncChange.self, from: $0["change"]?.data ?? Data()) }
            .filter { $0.table == "photos" && !$0.deleted }.count
    }

    /// Pushes local changes, then pulls and applies everything new from the server, page
    /// by page. Safe to call any time and to interrupt: pushes are idempotent, and the
    /// cursor only advances after a page has been applied.
    @discardableResult
    public func sync(with transport: SyncTransport) async throws -> SyncReport {
        // Before anything is pushed: the outbox may hold changes this version misreads.
        if let refusal = db.writeRefusal { throw refusal }
        let outbox = try db.query("SELECT seq, change FROM sync_outbox ORDER BY seq")
        let changes = try outbox.map { try decoder.decode(SyncChange.self, from: $0["change"]?.data ?? Data()) }
        var rejectedCount = 0
        if !changes.isEmpty {
            let rejected = try await transport.push(changes)
            rejectedCount = rejected.count
            let refused = Set(rejected.map { "\($0.table)|\($0.key)" })
            // Everything pushed leaves the outbox except what was turned away.
            for (row, change) in zip(outbox, changes) where !refused.contains("\(change.table)|\(change.key)") {
                try db.query("DELETE FROM sync_outbox WHERE seq = ?", [.int(row["seq"]?.int ?? 0)])
            }
        }
        var report = SyncReport(pushed: changes.count - rejectedCount, pulled: 0, applied: 0, rejected: rejectedCount)
        var cursor = try db.query("SELECT value FROM sync_state WHERE key = ?", [.text(transport.cursorKey)]).first?["value"]?.int ?? 0
        while true {
            let (incoming, next) = try await transport.pull(after: cursor, excludingDevice: deviceID)
            guard next > cursor else { break }
            report.pulled += incoming.count
            report.applied += try apply(incoming)
            cursor = next
            try db.query("INSERT OR REPLACE INTO sync_state (key, value) VALUES (?, ?)", [.text(transport.cursorKey), .int(cursor)])
        }
        return report
    }

    /// Queues every row (including deletions) for upload. Used when this device starts
    /// syncing with an account that hasn't seen its data, e.g. after signing in to a
    /// different account: the outbox only holds changes not yet pushed anywhere.
    public func enqueueEverythingForUpload() throws {
        try db.transaction {
            try db.execute("DELETE FROM sync_outbox")
            for (name, t) in Self.tables.sorted(by: { $0.key < $1.key }) {
                for r in try db.query("SELECT * FROM \(name)") {
                    var key: [String: SyncValue] = [:], values: [String: SyncValue] = [:]
                    for k in t.keys { key[k] = SyncValue(r[k]) }
                    for v in t.values { values[v] = SyncValue(r[v]) }
                    let change = SyncChange(table: name, key: key, values: values, clock: r["clock"]?.string ?? "",
                                            deleted: (r["deleted"]?.int ?? 0) != 0)
                    try queueForUpload(change)
                }
            }
        }
    }

    /// A value kept on this device only (not synced), e.g. which account it last synced with.
    public func localSetting(_ key: String) throws -> String? {
        try db.query("SELECT value FROM sync_state WHERE key = ?", [.text("setting:" + key)]).first?["value"]?.string
    }

    public func setLocalSetting(_ key: String, _ value: String?) throws {
        if let value {
            try db.query("INSERT OR REPLACE INTO sync_state (key, value) VALUES (?, ?)", [.text("setting:" + key), .text(value)])
        } else {
            try db.query("DELETE FROM sync_state WHERE key = ?", [.text("setting:" + key)])
        }
    }

    /// Applies changes from elsewhere. Returns how many took effect. Changes for tables or
    /// columns this version doesn't know (from a newer Lightmill) are kept aside, not lost.
    @discardableResult
    public func apply(_ changes: [SyncChange]) throws -> Int {
        try db.transaction {
            var applied = 0
            for c in changes {
                do {
                    if try upsert(c) { applied += 1 }
                } catch StoreError.unknownTable, StoreError.unknownColumns {
                    try db.query("INSERT INTO sync_deferred (change) VALUES (?)", [.blob(try encoder.encode(c))])
                }
                if let hlc = HLC(encoded: c.clock) { clock.observe(hlc) }
            }
            return applied
        }
    }
}

public enum StoreError: Error, Equatable, CustomStringConvertible {
    case unknownTable(String)
    case badKey(String)
    case unknownColumns(String, [String])
    case notFound(String)
    case duplicateName(String)
    case wouldCreateCycle
    case wrongKind(String)
    /// The library was last used by a newer Lightmill, so this one doesn't change it.
    case newerLibrary
    /// The step from this version of the library to the next failed, and was undone.
    case upgradeFailed(from: Int, reason: String)

    public var description: String {
        switch self {
        case .unknownTable(let t): return "unknown table \(t)"
        case .badKey(let t): return "wrong key columns for \(t)"
        case let .unknownColumns(t, cols): return "unknown columns for \(t): \(cols.joined(separator: ", "))"
        case .notFound(let what): return localized("\(what) not found")
        case .duplicateName(let name): return localized("there's already one called \(name) there")
        case .wouldCreateCycle: return localized("can't move something inside itself")
        case .wrongKind(let what): return what
        case .newerLibrary: return localized("this library was last used by a newer version of Lightmill")
        case let .upgradeFailed(from, reason): return "upgrading the library from version \(from): \(reason)"
        }
    }
}
