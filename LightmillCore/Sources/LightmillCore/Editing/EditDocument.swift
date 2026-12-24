import Foundation

/// A photo's edit as the apps hold it: the graph, and the changes Undo takes back.
///
/// Undo takes back this device's own changes. A node that has changed since on another
/// device is left as it is, and the rest of the step goes back: the rule the library's undo
/// follows too (`Undo.swift`).
public struct EditDocument: Sendable {
    /// Whether the photo is a raw, which decides where its develop starts.
    public let isRaw: Bool
    public private(set) var graph: EditGraph
    /// The edit as the library had it when this was last read from it or saved to it. What
    /// `graph` has different isn't saved yet.
    var saved: EditGraph
    /// This device's changes, oldest first. Those from `done` on have been undone.
    private(set) var steps: [Step] = []
    private(set) var done = 0
    /// The node whose further changes belong to the last step.
    private var joining: NodeID?

    public init(_ graph: EditGraph, isRaw: Bool) {
        self.isRaw = isRaw
        self.graph = graph
        saved = graph
    }

    /// The edit of a photo that has none yet.
    public init(isRaw: Bool) { self.init(.defaults(isRaw: isRaw), isRaw: isRaw) }

    /// An edit from darktable, which Undo takes back through its past steps: each item of
    /// `history` is one. If it begins as a photo's develop does, that's where Undo stops.
    ///
    /// - Parameter graph: the edit, if it isn't just what `history` comes to.
    public init(darktable history: EditHistory, isRaw: Bool, graph: EditGraph? = nil) {
        func past(_ end: Int) -> EditHistory { EditHistory(items: history.items, end: end, order: history.order) }
        func edit(_ end: Int) -> EditGraph { EditGraph(darktable: past(end), isRaw: isRaw) }
        self.init(graph ?? edit(history.end), isRaw: isRaw)
        let start = EditHistory.defaults(isRaw: isRaw).byInstance
        let first = history.end >= start.count && past(start.count).byInstance == start ? start.count : 0
        var last = edit(first)
        for end in (first..<history.items.count).map({ $0 + 1 }) {
            let next = edit(end)
            // An item that comes to nothing here isn't a step.
            if let step = Step(from: last, to: next) {
                steps.append(step)
                if end <= history.end { done += 1 }
            }
            last = next
        }
    }

    /// Where the photo's develop started, and what Reset goes back to.
    public var start: EditGraph { .defaults(isRaw: isRaw) }

    /// What the before view shows: where the photo's develop started, turned as the photo
    /// is now.
    public var before: EditGraph {
        var before = start
        before.update(graph.settings(FlipModule.self))
        before.setEnabled(graph.isEnabled(NodeID(.orientation)), NodeID(.orientation))
        return before
    }

    // MARK: Changing it

    /// Makes a change, as one step for Undo.
    ///
    /// - Parameter node: the tool that's changing, if it's only one. Consecutive changes to it
    ///   are one step, so that dragging a slider is. `endStep` comes in between two drags.
    public mutating func change(_ node: NodeID? = nil, _ change: (inout EditGraph) -> Void) {
        // One from a newer Lightmill can hold what this one would lose.
        guard !graph.isNewer else { return }
        var new = graph
        change(&new)
        guard let step = Step(from: graph, to: new) else { return }
        steps.removeSubrange(done...)
        if let node, node == joining, let last = steps.popLast() {
            // Nothing is left of it if a slider was dragged back to where it was.
            if let joined = last.joined(with: step) { steps.append(joined) } else { joining = nil }
        } else {
            steps.append(step)
            joining = node
        }
        done = steps.count
        graph = new
    }

    /// The next change is a step of its own, even to the same tool: a drag has begun, or ended.
    public mutating func endStep() { joining = nil }

    /// Takes back the step that's under way, and forgets it: Escape in the middle of a drag.
    public mutating func cancelStep() {
        guard joining != nil, let last = steps.popLast() else { return }
        graph = last.reversed.applied(to: graph)
        done = steps.count
        joining = nil
    }

    /// Puts tools back where the photo's develop started.
    public mutating func reset(_ nodes: [NodeID]) {
        let start = start
        change(nodes.count == 1 ? nodes[0] : nil) { graph in for id in nodes { graph.reset(id, to: start) } }
    }

    /// Back to where the photo's develop started.
    public mutating func resetAll() {
        let start = start
        // The base an edit was made with stays, so its links go back, not the base.
        change { ($0.nodes, $0.links, $0.imported) = (start.nodes, start.links, nil) }
    }

    /// Pastes another photo's edit over this one (`EditGraph.paste`).
    public mutating func paste(_ source: EditGraph) { change { $0.paste(source) } }

    /// Takes in what the library has now, which another device may have changed. This
    /// device's changes that aren't saved yet stay, and so do its steps.
    mutating func merge(_ library: EditGraph, _ clocks: GraphClocks) {
        let merged = library.merging(changesFrom: saved, to: graph, clocks)
        // If another device changed the tool that's being changed here, what follows is a
        // step of its own, which goes back to the other's.
        if let node = joining, merged.nodes[node] != graph.nodes[node] { joining = nil }
        (graph, saved) = (merged, library)
    }

    // MARK: Undo

    public var canUndo: Bool { steps[..<done].reversed().contains { $0.reversed.applied(to: graph) != graph } }
    public var canRedo: Bool { steps[done...].contains { $0.applied(to: graph) != graph } }

    /// Takes back the last step. One that another device has changed all of since is passed
    /// over, so that Undo always does something.
    public mutating func undo() {
        let now = graph
        while done > 0, graph == now {
            done -= 1
            graph = steps[done].reversed.applied(to: graph)
        }
        joining = nil
    }

    public mutating func redo() {
        let now = graph
        while done < steps.count, graph == now {
            graph = steps[done].applied(to: graph)
            done += 1
        }
        joining = nil
    }

    // MARK: Storing it

    /// The steps, as this device keeps them beside the edit.
    struct History: Codable, Equatable {
        var steps: [Step] = []
        var done = 0
    }

    var history: History { History(steps: steps, done: done) }

    init(_ graph: EditGraph, isRaw: Bool, history: History) {
        self.init(graph, isRaw: isRaw)
        (steps, done) = (history.steps, min(history.done, history.steps.count))
    }
}

extension EditDocument {
    /// What one change did: the nodes it changed, before and after. A node that wasn't there
    /// is nil. The links, and what darktable's edit had that isn't a tool, are only here if
    /// they changed.
    struct Step: Codable, Equatable, Sendable {
        struct Change<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
            var before: Value, after: Value

            /// Nil if they're the same.
            init?(_ before: Value, _ after: Value) {
                guard before != after else { return nil }
                (self.before, self.after) = (before, after)
            }

            var reversed: Change { Change(after, before)! }
        }

        var nodes: [NodeID: Change<Node?>]
        /// All of them. An edit whose links have changed since on another device keeps its
        /// links whole: taking back only some could leave a tool with two inputs, or none.
        var links: Change<Set<Link>>?
        var imported: Change<DarktableEdit?>?

        private init?(nodes: [NodeID: Change<Node?>], links: Change<Set<Link>>?, imported: Change<DarktableEdit?>?) {
            guard !nodes.isEmpty || links != nil || imported != nil else { return nil }
            (self.nodes, self.links, self.imported) = (nodes, links, imported)
        }

        /// Nil if nothing changed.
        init?(from old: EditGraph, to new: EditGraph) {
            var nodes: [NodeID: Change<Node?>] = [:]
            for id in Set(old.nodes.keys).union(new.nodes.keys) { nodes[id] = Change(old.nodes[id], new.nodes[id]) }
            self.init(nodes: nodes, links: Change(old.links, new.links), imported: Change(old.imported, new.imported))
        }

        var reversed: Step { Step(nodes: nodes.mapValues(\.reversed), links: links?.reversed, imported: imported?.reversed)! }

        /// This step and the one after it, as one. Nil if together they change nothing.
        func joined(with next: Step) -> Step? {
            func join<V>(_ a: Change<V>?, _ b: Change<V>?) -> Change<V>? {
                guard let a, let b else { return a ?? b }
                return Change(a.before, b.after)
            }
            var nodes: [NodeID: Change<Node?>] = [:]
            for id in Set(self.nodes.keys).union(next.nodes.keys) { nodes[id] = join(self.nodes[id], next.nodes[id]) }
            return Step(nodes: nodes, links: join(links, next.links), imported: join(imported, next.imported))
        }

        /// `graph` with the change made to all that's still as it was before it.
        func applied(to graph: EditGraph) -> EditGraph {
            var graph = graph
            if let imported, graph.imported == imported.before { graph.imported = imported.after }
            let isRelinked = links.map { graph.links == $0.before } ?? false
            if isRelinked { graph.links = links!.after }
            // Its place is what the links just said, or else where its priority says. Some have
            // none without their links; a mask and its own tools do, by their ids (`insert`).
            var after = graph
            if let links { after.links = links.after }
            let unplaced = after.needingTheirLinks.filter { $0.mask == nil && nodes[$0]?.after?.isMask != true }
            for (id, node) in nodes where graph.nodes[id] == node.before {
                if let after = node.after, !isRelinked, !unplaced.contains(id) { graph.insert(after, as: id) } else { graph.nodes[id] = node.after }
            }
            return graph
        }
    }
}
