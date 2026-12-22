import Foundation

/// One step of upgrading a library: takes it from version `version - 1` to `version`.
struct Upgrade {
    let version: Int
    let run: (LightmillStore) throws -> Void
}

/// How a library made by an older Lightmill becomes one this version writes.
///
/// **A step that has shipped is never changed, only followed by another:** libraries out
/// there were made by it. So a step says its tables and columns itself, and doesn't use
/// `LightmillStore.tables` or `write`, which describe the newest version.
///
/// To change what's stored: add a step at the end, raise `LightmillStore.schemaVersion`,
/// and make `LightmillStore.tables` match. Then, once that version is released, save a
/// library written by it for the tests (`tools/save-library.sh`).
extension LightmillStore {
    static let upgrades: [Upgrade] = [
        // Version 1 was never released: a new library starts here too.
        Upgrade(version: 2) { store in
            try store.createVersion2Tables()
            try store.convertTagsToKeywords()
        },
    ]

    /// Runs the steps this library hasn't had, oldest first. Each is one transaction with
    /// its version number, so a step that fails, or an app that quits half way, leaves the
    /// library at the version before it.
    func upgrade(with upgrades: [Upgrade]) throws {
        let from = try db.userVersion()
        for step in upgrades where step.version > from {
            do {
                try db.transaction {
                    try step.run(self)
                    if step.version == upgrades.last?.version { try applyDeferred() }
                    try db.execute("PRAGMA user_version = \(step.version)")
                }
            } catch {
                throw StoreError.upgradeFailed(from: step.version - 1, reason: String(describing: error))
            }
        }
    }

    /// Re-applies changes kept aside because this version didn't know their table or
    /// columns. Those that still don't fit stay aside.
    func applyDeferred() throws {
        let rows = try db.query("SELECT seq, change FROM sync_deferred ORDER BY seq")
        guard !rows.isEmpty else { return }
        try db.execute("DELETE FROM sync_deferred")
        let changes = rows.compactMap { try? decoder.decode(SyncChange.self, from: $0["change"]?.data ?? Data()) }
        try apply(changes)
    }

    // MARK: Version 2

    func createVersion2Tables() throws {
        let row = "clock TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, PRIMARY KEY"
        try db.execute("""
            CREATE TABLE IF NOT EXISTS photos (id, content_hash, version, filename, capture_time, maker, model, lens,
                width, height, exposure_bias, orientation, added_time, \(row) (id));
            CREATE TABLE IF NOT EXISTS photo_fields (photo_id, field, value, \(row) (photo_id, field));
            CREATE TABLE IF NOT EXISTS keywords (id, name, parent_id, \(row) (id));
            CREATE TABLE IF NOT EXISTS photo_keywords (photo_id, keyword_id, \(row) (photo_id, keyword_id));
            CREATE TABLE IF NOT EXISTS albums (id, kind, name, parent_id, cover_photo_id, query, position, created_time,
                \(row) (id));
            CREATE TABLE IF NOT EXISTS album_photos (album_id, photo_id, position, \(row) (album_id, photo_id));
            CREATE TABLE IF NOT EXISTS shoots (id, name, source, created_time, \(row) (id));
            CREATE TABLE IF NOT EXISTS stacks (id, cover_photo_id, \(row) (id));
            CREATE TABLE IF NOT EXISTS settings (key, value, \(row) (key));
            CREATE TABLE IF NOT EXISTS module_instances (photo_id, operation, multi_priority, module_version, enabled,
                params, blend_version, blend_params, multi_name, multi_name_hand_edited,
                \(row) (photo_id, operation, multi_priority));
            CREATE TABLE IF NOT EXISTS photo_pipe (photo_id, order_version, iop_list, \(row) (photo_id));
            CREATE TABLE IF NOT EXISTS originals (photo_id, location_id, kind, device_id, provider, locator,
                \(row) (photo_id, location_id));
            CREATE TABLE IF NOT EXISTS proxies (photo_id, kind, format, width, height, storage_key, content_hash,
                \(row) (photo_id, kind));
            CREATE TABLE IF NOT EXISTS export_jobs (id, photo_id, settings, requested_by, requested_time, status,
                claimed_by, result, \(row) (id));
            CREATE TABLE IF NOT EXISTS devices (id, name, platform, last_seen, \(row) (id));

            CREATE INDEX IF NOT EXISTS photo_fields_value ON photo_fields (field, value);
            CREATE INDEX IF NOT EXISTS photos_capture ON photos (capture_time);
            CREATE INDEX IF NOT EXISTS photo_keywords_keyword ON photo_keywords (keyword_id);
            CREATE INDEX IF NOT EXISTS album_photos_photo ON album_photos (photo_id);
            CREATE INDEX IF NOT EXISTS keywords_parent ON keywords (parent_id);
            CREATE INDEX IF NOT EXISTS albums_parent ON albums (parent_id);
            CREATE INDEX IF NOT EXISTS export_jobs_status ON export_jobs (status);

            CREATE TABLE IF NOT EXISTS sync_outbox (seq INTEGER PRIMARY KEY AUTOINCREMENT, change BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS sync_state (key TEXT PRIMARY KEY, value);
            CREATE TABLE IF NOT EXISTS local_history (photo_id TEXT PRIMARY KEY, history BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS sync_deferred (seq INTEGER PRIMARY KEY AUTOINCREMENT, change BLOB NOT NULL);
            """)
    }

    /// Version 1 kept tags as "a|b|c" strings per photo. They become keyword objects;
    /// the old table is dropped.
    func convertTagsToKeywords() throws {
        guard try db.tableExists("photo_tags") else { return }
        let keywords = Table(name: "keywords", keys: ["id"], values: ["name", "parent_id"])
        let photoKeywords = Table(name: "photo_keywords", keys: ["photo_id", "keyword_id"], values: [])
        func add(_ key: [String: SyncValue], _ values: [String: SyncValue] = [:], to table: Table) throws {
            let change = SyncChange(table: table.name, key: key, values: values, clock: clock.tick().encoded)
            try upsert(change, into: table)
            try queueForUpload(change)
        }
        var made: Set<String> = []
        for r in try db.query("SELECT photo_id, tag FROM photo_tags WHERE deleted = 0") {
            guard let photo = r["photo_id"]?.string, let tag = r["tag"]?.string else { continue }
            var parent: String?
            for name in Self.keywordPath(fromDarktableTag: tag) {
                let id = Self.keywordID(name: name, parentID: parent)
                if made.insert(id).inserted {
                    try add(["id": .text(id)], ["name": .text(name), "parent_id": parent.map(SyncValue.text) ?? .null], to: keywords)
                }
                parent = id
            }
            if let parent { try add(["photo_id": .text(photo), "keyword_id": .text(parent)], to: photoKeywords) }
        }
        try db.execute("DROP TABLE photo_tags")
    }
}
