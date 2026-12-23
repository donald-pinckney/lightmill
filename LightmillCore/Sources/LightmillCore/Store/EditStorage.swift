import Foundation

// An edit is stored as its graph: a row for the edit, one for each node that was ever
// touched, and one for each link that isn't as its base has it. Settings are readable JSON.
// This device's undo steps are in `local_edits`, which never leaves it.

extension LightmillStore {
    /// A photo's edit, with this device's undo steps. What other devices changed since is in
    /// the edit, and isn't a step.
    public func document(for photoID: String) throws -> EditDocument {
        let undo = try db.query("SELECT undo FROM local_edits WHERE photo_id = ?", [.text(photoID)]).first?["undo"]?.data
        return EditDocument(try graph(for: photoID), isRaw: try photo(photoID)?.isRaw ?? true,
                            history: undo.flatMap { try? decoder.decode(EditDocument.History.self, from: $0) } ?? .init())
    }

    /// Only the edit, for showing the photo.
    public func graph(for photoID: String) throws -> EditGraph { try storedEdit(photoID).graph }

    /// Whether the photo has an edit, if only the one it started from.
    public func hasEdit(_ photoID: String) throws -> Bool {
        try !live("edits", where: "photo_id = ?", [.text(photoID)]).isEmpty || !live("edit_nodes", where: "photo_id = ?", [.text(photoID)]).isEmpty
    }

    /// Takes in what has changed in the library since the document was opened or last saved.
    /// Its own unsaved changes stay (`EditDocument.merge`).
    public func refresh(_ document: inout EditDocument, for photoID: String) throws {
        let stored = try storedEdit(photoID)
        document.merge(stored.graph, stored.clocks)
    }

    /// Saves what was changed in a document since it was opened or last saved, with its undo
    /// steps, and takes in what has changed in the library since. For an edit that's open:
    /// another device's changes can arrive at any time.
    public func save(merging document: inout EditDocument, for photoID: String) throws {
        var merged = document
        try db.transaction {
            try refresh(&merged, for: photoID)
            try save(merged, for: photoID)
        }
        merged.saved = merged.graph
        document = merged
    }

    /// Makes this the photo's edit, whatever the library has, and saves its undo steps. Only
    /// the nodes and links that changed are written (and synced), so concurrent edits to
    /// different ones on different devices all survive. Throws a `NewerEditError` for an
    /// edit from a newer Lightmill.
    public func save(_ document: EditDocument, for photoID: String) throws {
        try db.transaction {
            let stored = try storedEdit(photoID), graph = document.graph
            for edit in [stored.graph, graph] where edit.isNewer { throw NewerEditError(found: edit.version, supported: EditGraph.currentVersion) }
            if !stored.exists || graph != stored.graph {
                try write(graph, over: stored, for: photoID)
                // "Edited" means different from where this photo's develop starts (raw or
                // not): saving the start at import doesn't count, and resetting clears it.
                if graph != document.start {
                    try setField(photoID, "edit_time", .double(currentDate.timeIntervalSince1970))
                } else if try editTime(for: photoID) != nil {
                    try setField(photoID, "edit_time", .null)
                }
            }
            try db.query("INSERT OR REPLACE INTO local_edits (photo_id, undo) VALUES (?, ?)", [.text(photoID), .blob(encoder.encode(document.history))])
        }
    }

    /// When the photo's edit last changed away from the start, or nil if it's unedited.
    public func editTime(for photoID: String) throws -> Date? {
        try field(photoID, "edit_time").flatMap { SQLiteDatabase.Value($0).double }.map(Date.init(timeIntervalSince1970:))
    }

    // MARK: Rows

    /// What's stored for a photo.
    private struct StoredEdit {
        /// With one link into each input, however two devices' changes came together
        /// (`EditGraph.resolved`). That's saved with the next change, not by reading.
        var graph = EditGraph()
        /// Whether there's a row for the edit itself.
        var exists = false
        /// The links that have a row, and whether they're there.
        var links: [Link: Bool] = [:]
        /// When each of those changed.
        var clocks = GraphClocks()
    }

    private func storedEdit(_ photoID: String) throws -> StoredEdit {
        var stored = StoredEdit()
        if let row = try live("edits", where: "photo_id = ?", [.text(photoID)]).first {
            stored.exists = true
            stored.graph = EditGraph(row: row)
        }
        for row in try live("edit_nodes", where: "photo_id = ?", [.text(photoID)]) {
            // One that can't be read passes its picture through, and its row stays as it is.
            if let id = row["node_id"]?.string, let node = try? Node(row: row) { stored.graph.nodes[NodeID(id)] = node }
        }
        for row in try db.query("SELECT * FROM edit_links WHERE photo_id = ?", [.text(photoID)]) {
            guard let from = row["from_node"]?.string, let to = row["to_node"]?.string, let input = row["input"]?.string else { continue }
            let link = Link(from: NodeID(from), to: NodeID(to), input: input)
            stored.links[link] = row["deleted"]?.int == 0
            stored.clocks.links[link] = row["clock"]?.string.flatMap(HLC.init(encoded:))
        }
        if !stored.links.isEmpty {
            var links = stored.graph.links
            for (link, isThere) in stored.links { if isThere { links.insert(link) } else { links.remove(link) } }
            stored.graph.links = links
            stored.graph = stored.graph.resolved(stored.clocks).graph
        }
        return stored
    }

    /// Writes what's different. The base an edit was made with stays, and what differs from
    /// it is links.
    private func write(_ graph: EditGraph, over stored: StoredEdit, for photoID: String) throws {
        let base = stored.exists ? stored.graph.base : graph.base
        if !stored.exists || graph.imported != stored.graph.imported {
            try write("edits", key: ["photo_id": .text(photoID)], values: [
                "graph_version": .int(Int64(graph.version)), "base": .text(try json(base)), "imported": try graph.imported.map { .text(try json($0)) } ?? .null,
            ])
        }
        for id in Set(graph.nodes.keys).union(stored.graph.nodes.keys).sorted() where graph.nodes[id] != stored.graph.nodes[id] {
            let node = graph.nodes[id]
            try write("edit_nodes", key: ["photo_id": .text(photoID), "node_id": .text(id.rawValue)], values: node?.row() ?? [:], deleted: node == nil)
        }
        let links = graph.links, standing = base.links
        for link in links.union(standing).union(stored.links.keys).sorted() where links.contains(link) != stored.links[link] ?? standing.contains(link) {
            try write("edit_links", key: ["photo_id": .text(photoID), "from_node": .text(link.from.rawValue), "to_node": .text(link.to.rawValue),
                                          "input": .text(link.input)], deleted: !links.contains(link))
        }
    }
}

/// JSON that's the same on every device.
func json(_ value: some Encodable) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

private func value<T: Decodable>(_ type: T.Type = T.self, json column: SQLiteDatabase.Value?) throws -> T? {
    try column?.string.map { try JSONDecoder().decode(T.self, from: Data($0.utf8)) }
}

extension Node {
    func row() throws -> [String: SyncValue] {
        ["tool": .text(tool.rawValue), "priority": .double(priority), "settings": .text(try json(settings)),
         // As its shortest number, as in the settings: 0.3.
         "opacity": .double(Double("\(opacity)") ?? Double(opacity)), "enabled": .int(enabled ? 1 : 0), "removed": .int(deleted ? 1 : 0),
         "name": name.map(SyncValue.text) ?? .null, "imported": try imported.map { .text(try json($0)) } ?? .null]
    }

    init(row: [String: SQLiteDatabase.Value]) throws {
        guard let tool = row["tool"]?.string, let priority = row["priority"]?.double, let settings = try value(ToolSettings.self, json: row["settings"]) else {
            throw StoreError.unreadable("edit_nodes")
        }
        self.init(tool: ToolID(rawValue: tool), priority: priority, settings: settings, opacity: row["opacity"]?.double.map { Float($0) } ?? 1,
                  enabled: row["enabled"]?.int != 0, name: row["name"]?.string, imported: try value(json: row["imported"]))
        deleted = row["removed"]?.int == 1
    }
}

private extension EditGraph {
    /// The edit of a row in `edits`, without its nodes and links. If this version can't read
    /// its base, it's from a newer one, whatever version it says.
    init(row: [String: SQLiteDatabase.Value]) {
        let base = try? value(Base.self, json: row["base"])
        self.init(base: base ?? .standard(Base.currentStandard), imported: (try? value(json: row["imported"])) ?? nil)
        version = max(Int(row["graph_version"]?.int ?? 1), base == nil ? Self.currentVersion + 1 : 1)
    }
}
