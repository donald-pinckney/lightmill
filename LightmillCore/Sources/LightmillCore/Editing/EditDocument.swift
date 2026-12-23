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
    /// This device's changes, oldest first. Those from `done` on have been undone.
    private(set) var steps: [Step] = []
    private(set) var done = 0
    /// The node whose further changes belong to the last step.
    private var joining: NodeID?

    public init(_ graph: EditGraph, isRaw: Bool) {
        self.isRaw = isRaw
        self.graph = Self.storable(graph, isRaw: isRaw)
    }

    /// The edit of a photo that has none yet.
    public init(isRaw: Bool) { self.init(.defaults(isRaw: isRaw), isRaw: isRaw) }

    /// Where the photo's develop started, and what Reset goes back to.
    public var start: EditGraph { .defaults(isRaw: isRaw) }

    /// The edit as the library gives it back. Its rows are darktable's modules until #133, so
    /// an edit is kept to what those can hold: what's on screen is what's saved, and undoing
    /// after opening it again compares the same nodes. Then this goes.
    private static func storable(_ graph: EditGraph, isRaw: Bool) -> EditGraph {
        EditGraph(darktable: EditHistory(graph), isRaw: isRaw)
    }

    // MARK: Changing it

    /// Makes a change, as one step for Undo.
    ///
    /// - Parameter node: the tool that's changing, if it's only one. Consecutive changes to it
    ///   are one step, so that dragging a slider is.
    public mutating func change(_ node: NodeID? = nil, _ change: (inout EditGraph) -> Void) {
        var new = graph
        change(&new)
        new = Self.storable(new, isRaw: isRaw)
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

    /// Puts tools back where the photo's develop started.
    public mutating func reset(_ nodes: [NodeID]) {
        let start = start
        change(nodes.count == 1 ? nodes[0] : nil) { graph in for id in nodes { graph.reset(id, to: start) } }
    }

    /// Back to where the photo's develop started.
    public mutating func resetAll() {
        let start = start
        change { $0 = start }
    }

    /// Pastes another photo's edit over this one (`EditGraph.paste`).
    public mutating func paste(_ source: EditGraph) { change { $0.paste(source) } }

    // MARK: Undo

    public var canUndo: Bool { steps[..<done].reversed().contains { $0.reversed.applied(to: graph) != graph } }
    public var canRedo: Bool { steps[done...].contains { $0.applied(to: graph) != graph } }

    /// Takes back the last step. One that another device has changed all of since is passed
    /// over, so that Undo always does something.
    public mutating func undo() {
        let now = graph
        while done > 0, graph == now {
            done -= 1
            graph = Self.storable(steps[done].reversed.applied(to: graph), isRaw: isRaw)
        }
        joining = nil
    }

    public mutating func redo() {
        let now = graph
        while done < steps.count, graph == now {
            graph = Self.storable(steps[done].applied(to: graph), isRaw: isRaw)
            done += 1
        }
        joining = nil
    }

    /// The edit through its history, as this device had it: before the first step, and after
    /// each one. Where another device changed something between two steps that change it too,
    /// the edit before the second is here as well.
    var states: [(edit: EditGraph, isStep: Bool)] {
        var edit = steps.reversed().reduce(graph) { $1.reversed.applied(to: $0, always: true) }
        var states = [(edit: edit, isStep: false)]
        for step in steps {
            let before = step.reversed.applied(to: edit, always: true)
            if before != edit { states.append((before, false)) }
            edit = step.applied(to: before, always: true)
            states.append((edit, true))
        }
        return states
    }

    /// An edit, and this device's steps as `states` gives them, `current` being the last one
    /// that isn't undone. One that comes to nothing in a graph isn't a step.
    init(_ graph: EditGraph, isRaw: Bool, states: [(edit: EditGraph, isStep: Bool)], current: Int) {
        self.init(graph, isRaw: isRaw)
        for i in states.indices.dropFirst() where states[i].isStep {
            guard let step = Step(from: states[i - 1].edit, to: states[i].edit) else { continue }
            steps.append(step)
            if i <= current { done += 1 }
        }
    }
}

extension EditDocument {
    /// What one change did: the nodes it changed, before and after. A node that wasn't there
    /// is nil. The links, and what darktable's edit had that isn't a tool, are only here if
    /// they changed.
    struct Step: Equatable, Sendable {
        struct Change<Value: Equatable & Sendable>: Equatable, Sendable {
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

        /// `graph` with the change made to all that's still as it was before it, or to
        /// everything (`always`).
        func applied(to graph: EditGraph, always: Bool = false) -> EditGraph {
            var graph = graph
            if let links, always || graph.links == links.before { graph.links = links.after }
            if let imported, always || graph.imported == imported.before { graph.imported = imported.after }
            for (id, node) in nodes where always || graph.nodes[id] == node.before {
                // Inserting does nothing to the links of a node that's in its place already.
                if let after = node.after { graph.insert(after, as: id) } else { graph.nodes[id] = nil }
            }
            return graph
        }
    }
}
