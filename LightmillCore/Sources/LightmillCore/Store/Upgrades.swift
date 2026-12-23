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
        Upgrade(version: 3) { store in
            try store.createVersion3Tables()
            try store.convertModulesToGraphs()
        },
    ]

    /// Runs the steps this library hasn't had, oldest first. Each is one transaction with
    /// its version number, so a step that fails, or an app that quits half way, leaves the
    /// library at the version before it.
    func upgrade(with upgrades: [Upgrade], at path: String) throws {
        let from = try db.userVersion()
        guard let newest = upgrades.last?.version, from < newest else { return }
        if from > 0 { try failing(from: from) { try keepCopy(of: path, version: from) } }
        for step in upgrades where step.version > from {
            try failing(from: step.version - 1) {
                try db.transaction {
                    try step.run(self)
                    if step.version == newest { try applyDeferred() }
                    try db.execute("PRAGMA user_version = \(step.version)")
                }
            }
        }
    }

    private func failing(from version: Int, _ body: () throws -> Void) throws {
        do { try body() } catch {
            if (error as? SQLiteDatabase.Failure)?.isDiskFull == true { throw StoreError.noRoomToUpgrade }
            throw StoreError.upgradeFailed(from: version, reason: String(describing: error))
        }
    }

    /// Where the library's copy from before an upgrade is: "lightmill-version-2.db", beside it.
    static func copyPath(of path: String, version: Int) -> String {
        let url = URL(fileURLWithPath: path)
        return url.deletingPathExtension().path + "-version-\(version)." + url.pathExtension
    }

    /// Copies the library before it's upgraded. The copy stays until the next upgrade's
    /// takes its place.
    private func keepCopy(of path: String, version: Int) throws {
        let files = FileManager.default, copy = Self.copyPath(of: path, version: version), unfinished = copy + ".unfinished"
        defer { try? files.removeItem(atPath: unfinished) }
        try? files.removeItem(atPath: unfinished)
        try db.query("VACUUM INTO ?", [.text(unfinished)])
        for old in 1...version { try? files.removeItem(atPath: Self.copyPath(of: path, version: old)) }
        try files.moveItem(atPath: unfinished, toPath: copy)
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

    // MARK: Version 3

    /// The old tables stay, unchanged: an app that knows only version 2 opens this library
    /// read-only, and shows each edit as it was at the upgrade.
    func createVersion3Tables() throws {
        let row = "clock TEXT NOT NULL, deleted INTEGER NOT NULL DEFAULT 0, PRIMARY KEY"
        try db.execute("""
            CREATE TABLE IF NOT EXISTS edits (photo_id, graph_version, base, imported, \(row) (photo_id));
            CREATE TABLE IF NOT EXISTS edit_nodes (photo_id, node_id, tool, priority, settings, opacity, enabled, removed, name, imported,
                \(row) (photo_id, node_id));
            CREATE TABLE IF NOT EXISTS edit_links (photo_id, from_node, to_node, input, \(row) (photo_id, from_node, to_node, input));
            CREATE TABLE IF NOT EXISTS local_edits (photo_id TEXT PRIMARY KEY, undo BLOB NOT NULL);
            """)
    }

    /// Version 2 kept edits as darktable's modules. They're converted as an import from
    /// darktable is. A row keeps the clock of the one it comes from, so that two devices
    /// upgrading the same edit get the same rows.
    ///
    /// The conversion isn't a copy of its own (as a step should have): the rows that the
    /// tests' saved libraries become are pinned (`SavedLibraryTests`), and whoever changes
    /// what import gives has to copy the old code here.
    func convertModulesToGraphs() throws {
        let edits = Table(name: "edits", keys: ["photo_id"], values: ["graph_version", "base", "imported"])
        let nodes = Table(name: "edit_nodes", keys: ["photo_id", "node_id"],
                          values: ["tool", "priority", "settings", "opacity", "enabled", "removed", "name", "imported"])
        func add(_ key: [String: SyncValue], _ values: [String: SyncValue], to table: Table, clock: String, deleted: Bool) throws {
            let change = SyncChange(table: table.name, key: key, values: values, clock: clock, deleted: deleted)
            try upsert(change, into: table)
            try queueForUpload(change)
        }
        for r in try db.query("SELECT photo_id FROM module_instances UNION SELECT photo_id FROM photo_pipe ORDER BY photo_id") {
            guard let photoID = r["photo_id"]?.string, let old = try version2Edit(photoID) else { continue }
            let graph = old.isDeleted ? EditGraph() : EditGraph(darktable: old.edit, isRaw: old.isRaw), instances = graph.darktableInstances(graph.path())
            clock.observe(HLC(encoded: old.newest) ?? HLC(millis: 0, device: ""))
            try add(["photo_id": .text(photoID)], [
                "graph_version": .int(1), "base": .text(try json(graph.base)), "imported": try graph.imported.map { .text(try json($0)) } ?? .null,
            ], to: edits, clock: old.newest, deleted: old.isDeleted)
            for (id, node) in graph.nodes.sorted(by: { $0.key < $1.key }) {
                // What import works out from several modules is as new as the newest of them.
                let own = node.imported?.converted == nil ? instances[id].flatMap { old.clocks[$0] } : nil
                try add(["photo_id": .text(photoID), "node_id": .text(id.rawValue)], [
                    "tool": .text(node.tool.rawValue), "priority": .double(node.priority), "settings": .text(try json(node.settings)),
                    "opacity": .double(Double("\(node.opacity)") ?? 1), "enabled": .int(node.enabled ? 1 : 0), "removed": .int(0),
                    "name": node.name.map(SyncValue.text) ?? .null, "imported": try node.imported.map { .text(try json($0)) } ?? .null,
                ], to: nodes, clock: own ?? old.newest, deleted: false)
            }
            // A module that was taken out, for a device that still has it.
            for (instance, clock) in old.removed.sorted(by: { $0.value < $1.value }) {
                let id = NodeID(importing: instance)
                if graph.nodes[id] == nil { try add(["photo_id": .text(photoID), "node_id": .text(id.rawValue)], [:], to: nodes, clock: clock, deleted: true) }
            }
            if let steps = try db.query("SELECT history FROM local_history WHERE photo_id = ?", [.text(photoID)]).first?["history"]?.data
                .flatMap({ try? decoder.decode(EditHistory.self, from: $0) }) {
                let undo = EditDocument(darktable: steps, isRaw: old.isRaw, graph: graph).history
                try db.query("INSERT OR REPLACE INTO local_edits (photo_id, undo) VALUES (?, ?)", [.text(photoID), .blob(encoder.encode(undo))])
            }
        }
    }

    /// An edit in version 2's tables, and the clocks of its rows.
    struct Version2Edit {
        var edit: EditHistory
        var isRaw: Bool
        /// Each module's, and those of modules that were taken out.
        var clocks: [ModuleInstanceID: String] = [:], removed: [ModuleInstanceID: String] = [:]
        var newest = ""
        /// Whether the photo was deleted for good.
        var isDeleted = false
    }

    func version2Edit(_ photoID: String) throws -> Version2Edit? {
        let modules = try db.query("SELECT * FROM module_instances WHERE photo_id = ? ORDER BY clock", [.text(photoID)])
        let pipe = try db.query("SELECT * FROM photo_pipe WHERE photo_id = ?", [.text(photoID)]).first
        guard !modules.isEmpty || pipe != nil else { return nil }
        let filename = try db.query("SELECT filename FROM photos WHERE id = ?", [.text(photoID)]).first?["filename"]?.string
        var old = Version2Edit(edit: EditHistory(), isRaw: filename.map(PhotoInfo.isRaw(filename:)) ?? true), items: [HistoryItem] = []
        for r in modules {
            let clock = r["clock"]?.string ?? ""
            let item = HistoryItem(operation: r["operation"]?.string ?? "", moduleVersion: Int32(clamping: r["module_version"]?.int ?? 0),
                                   enabled: r["enabled"]?.int != 0, params: r["params"]?.data ?? Data(),
                                   blendVersion: Int32(clamping: r["blend_version"]?.int ?? 0), blendParams: r["blend_params"]?.data ?? Data(),
                                   multiPriority: Int32(clamping: r["multi_priority"]?.int ?? 0), multiName: r["multi_name"]?.string ?? "",
                                   multiNameHandEdited: r["multi_name_hand_edited"]?.int == 1)
            if r["deleted"]?.int == 0 { items.append(item); old.clocks[item.instance] = clock } else { old.removed[item.instance] = clock }
            old.newest = max(old.newest, clock)
        }
        if let pipe {
            old.newest = max(old.newest, pipe["clock"]?.string ?? "")
            old.isDeleted = pipe["deleted"]?.int == 1
        }
        let order = old.isDeleted ? nil : pipe.map { ModuleOrder(version: Int32(clamping: $0["order_version"]?.int ?? 4), iopList: $0["iop_list"]?.string) }
        old.edit = EditHistory(items: items, order: order ?? .v50)
        return old
    }
}
