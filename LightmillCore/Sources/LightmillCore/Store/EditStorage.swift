import Foundation

// Edits as graphs, in rows that hold darktable's modules until the library's format changes
// (#133). This device's undo steps are in `local_history`, which never leaves it.

extension LightmillStore {
    /// A photo's edit, with this device's undo steps. What other devices changed since is in
    /// the edit, and isn't a step.
    public func document(for photoID: String) throws -> EditDocument {
        let isRaw = try photo(photoID)?.isRaw ?? true
        let graph = EditGraph(darktable: try syncedEdit(photoID), isRaw: isRaw)
        guard let data = try localHistory(photoID), let stored = try? decoder.decode(StoredHistory.self, from: data) else {
            return EditDocument(graph, isRaw: isRaw)
        }
        let (states, current) = stored.states(start: .defaults(isRaw: isRaw))
        return EditDocument(graph, isRaw: isRaw, states: states.map { (EditGraph(darktable: $0.edit, isRaw: isRaw), $0.isStep) }, current: current)
    }

    /// Only the edit, for showing the photo.
    public func graph(for photoID: String) throws -> EditGraph {
        EditGraph(darktable: try syncedEdit(photoID), isRaw: try photo(photoID)?.isRaw ?? true)
    }

    /// Whether the photo has an edit, if only the one it started from.
    public func hasEdit(_ photoID: String) throws -> Bool { try !syncedInstances(photoID).isEmpty || localHistory(photoID) != nil }

    /// Saves an edit and its undo steps. Only the modules that changed are written (and
    /// synced), so concurrent edits to different ones on different devices both survive.
    public func save(_ document: EditDocument, for photoID: String) throws {
        try save(EditHistory(document.graph), local: encoder.encode(StoredHistory(document)), for: photoID)
    }

    private func syncedEdit(_ photoID: String) throws -> EditHistory {
        EditHistory(items: try syncedInstances(photoID), order: try pipeOrder(photoID) ?? .v50)
    }
}

/// What's in `local_history`: an `EditHistory`, which is all that versions up to alpha 4 read
/// and write, where each item is a step; and which of its items are one step.
struct StoredHistory: Codable {
    /// What each step wrote, in order.
    var items: [HistoryItem]
    /// How many of the items are in use.
    var end: Int
    var order: ModuleOrder
    /// The edit through its history (`EditDocument.states`). Nil if it was written by one of
    /// those versions, or imported from darktable.
    var states: [State]?
    /// Which of the states is in use.
    var current: Int?

    struct State: Codable {
        /// How many of the items there are by then.
        var end: Int
        /// Nil if a step made it.
        var isStep: Bool?
        /// The modules that it took out, though they have items before.
        var removed: [ModuleInstanceID]?
        /// Its own, if it isn't the one in use.
        var order: ModuleOrder?
    }

    init(_ document: EditDocument) {
        let edits = document.states
        let steps = edits.indices.filter { edits[$0].isStep }
        let current = document.done == 0 ? 0 : steps[document.done - 1]
        order = EditHistory(edits[current].edit).order
        items = []
        var states: [State] = [], last: [ModuleInstanceID: HistoryItem] = [:]
        for (edit, isStep) in edits {
            let edit = EditHistory(edit), now = edit.byInstance
            items += edit.items.filter { last[$0.instance] != $0 }
            let removed = last.keys.filter { now[$0] == nil }.sorted { "\($0)" < "\($1)" }
            states.append(State(end: items.count, isStep: isStep ? nil : false, removed: removed.isEmpty ? nil : removed,
                                order: edit.order == order ? nil : edit.order))
            last = now
        }
        end = states[current].end
        (self.states, self.current) = (states, current)
    }

    /// The edit through its history, and which state of it is in use.
    ///
    /// - Parameter start: the photo's. Undo stops there, and doesn't take it apart.
    func states(start: EditHistory) -> (edits: [(edit: EditHistory, isStep: Bool)], current: Int) {
        guard let states, let current else {
            let startsThere = end >= start.items.count
                && EditHistory(items: items, end: start.items.count, order: order).byInstance == start.byInstance
            let first = startsThere ? start.items.count : 0
            return ((first...items.count).map { (EditHistory(items: items, end: $0, order: order), $0 > first) }, min(end, items.count) - first)
        }
        var edits: [(EditHistory, Bool)] = [], now: [ModuleInstanceID: HistoryItem] = [:], from = 0
        for state in states {
            for id in state.removed ?? [] { now[id] = nil }
            for item in items[from..<state.end] { now[item.instance] = item }
            from = state.end
            edits.append((EditHistory(items: Array(now.values), order: state.order ?? order), state.isStep ?? true))
        }
        return (edits, current)
    }
}

extension EditHistory {
    var byInstance: [ModuleInstanceID: HistoryItem] { Dictionary(uniqueKeysWithValues: resolved.map { ($0.instance, $0) }) }
}
