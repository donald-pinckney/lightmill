import Foundation

/// Library undo: organising actions (albums, keywords, marks, stacks, trash…) can be
/// undone and redone, on any device, without each action writing its own inverse.
///
/// While an action runs inside `undoable`, every row it writes is noted with the state it
/// had before. Undo writes those states back as new changes (with new clocks, so they sync
/// like any other change), and redo writes the after-states again.
///
/// A row that has changed since the action — for example on another device — is left
/// alone by undo and redo, so undoing never overwrites someone else's newer change.
///
/// The stacks live for the session (they aren't stored). Edits have their own undo in
/// `EditDocument`.
struct UndoStep {
    let name: String
    let rows: [UndoRecorder.RowRef]
    let before: [UndoRecorder.RowRef: UndoRecorder.RowState]
    let after: [UndoRecorder.RowRef: UndoRecorder.RowState]
}

final class UndoRecorder {
    struct RowRef: Hashable {
        let table: String
        let key: [String: SyncValue]
    }

    /// A row's content, ignoring its clock. `nil` in a map means the row didn't exist.
    struct RowState: Equatable {
        var values: [String: SyncValue]
        var deleted: Bool
    }

    var order: [RowRef] = []
    var before: [RowRef: RowState?] = [:]

    func noteBefore(table: String, key: [String: SyncValue], store: LightmillStore) throws {
        let ref = RowRef(table: table, key: key)
        guard before[ref] == nil else { return }  // only the first write's "before" counts
        before[ref] = .some(try store.rowState(ref))
        order.append(ref)
    }
}

extension LightmillStore {
    static let maxUndoSteps = 100

    func rowState(_ ref: UndoRecorder.RowRef) throws -> UndoRecorder.RowState? {
        guard let t = Self.tables[ref.table] else { throw StoreError.unknownTable(ref.table) }
        let keys = t.keys
        let row = try db.query("SELECT * FROM \(t.name) WHERE \(keys.map { "\($0) = ?" }.joined(separator: " AND "))",
                               keys.map { ref.key[$0]?.sqlite ?? .null }).first
        guard let row else { return nil }
        var values: [String: SyncValue] = [:]
        for v in t.values { values[v] = SyncValue(row[v]) }
        return .init(values: values, deleted: (row["deleted"]?.int ?? 0) != 0)
    }

    /// Runs an organising action as one undoable step called `name` (shown as "Undo
    /// \(name)"). Actions nest: an action inside another becomes part of the outer step.
    /// The whole action is one transaction.
    @discardableResult
    public func undoable<T>(_ name: String, _ body: () throws -> T) throws -> T {
        if recording != nil { return try body() }
        if undoSuppressed { return try db.transaction { try body() } }
        let recorder = UndoRecorder()
        recording = recorder
        defer { recording = nil }
        let result = try db.transaction { try body() }
        var before: [UndoRecorder.RowRef: UndoRecorder.RowState] = [:]
        var after: [UndoRecorder.RowRef: UndoRecorder.RowState] = [:]
        var rows: [UndoRecorder.RowRef] = []
        for ref in recorder.order {
            let b = recorder.before[ref] ?? nil
            let a = try rowState(ref)
            guard b != a else { continue }  // written but unchanged
            rows.append(ref)
            before[ref] = b ?? .init(values: [:], deleted: true)
            after[ref] = a ?? .init(values: [:], deleted: true)
        }
        if !rows.isEmpty {
            undoStack.append(UndoStep(name: name, rows: rows, before: before, after: after))
            if undoStack.count > Self.maxUndoSteps { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        return result
    }

    /// Runs work that shouldn't appear in the undo history (imports, migrations), as one
    /// transaction.
    @discardableResult
    public func withoutUndo<T>(_ body: () throws -> T) throws -> T {
        let was = undoSuppressed
        undoSuppressed = true
        defer { undoSuppressed = was }
        return try db.transaction { try body() }
    }

    /// The name of the action Undo would undo, if any.
    public var undoActionName: String? { undoStack.last?.name }
    public var redoActionName: String? { redoStack.last?.name }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// Undoes the last action. Returns its name, or nil if there was nothing to undo.
    @discardableResult
    public func undo() throws -> String? {
        guard let step = undoStack.popLast() else { return nil }
        try restore(step, from: step.after, to: step.before)
        redoStack.append(step)
        return step.name
    }

    @discardableResult
    public func redo() throws -> String? {
        guard let step = redoStack.popLast() else { return nil }
        try restore(step, from: step.before, to: step.after)
        undoStack.append(step)
        return step.name
    }

    /// Writes `to` for every row still in its `from` state.
    func restore(_ step: UndoStep, from: [UndoRecorder.RowRef: UndoRecorder.RowState],
                 to: [UndoRecorder.RowRef: UndoRecorder.RowState]) throws {
        try db.transaction {
            for ref in step.rows {
                let current = try rowState(ref) ?? .init(values: [:], deleted: true)
                guard Self.sameState(current, from[ref]!), let target = to[ref] else { continue }
                var values = target.values
                if target.deleted && values.isEmpty, let t = Self.tables[ref.table] {
                    for v in t.values { values[v] = .null }
                }
                try write(ref.table, key: ref.key, values: values, deleted: target.deleted)
            }
        }
    }

    /// Deleted rows are equal whatever their values.
    static func sameState(_ a: UndoRecorder.RowState, _ b: UndoRecorder.RowState) -> Bool {
        if a.deleted && b.deleted { return true }
        if a.deleted != b.deleted { return false }
        return a.values.filter { $0.value != .null } == b.values.filter { $0.value != .null }
    }
}
