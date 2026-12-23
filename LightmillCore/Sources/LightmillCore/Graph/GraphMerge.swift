import Foundation

// Two devices' changes to one edit are merged node by node and link by link, the newest
// change to each winning. That alone can leave an input with two links, or a cycle:
// `resolved` settles those, the same way on every device.

/// When each node and link last changed, from the library's rows. A link that was removed
/// has a clock too. A base link nobody touched has none: it's older than any change.
public struct GraphClocks: Equatable, Sendable {
    public var nodes: [NodeID: HLC]
    public var links: [Link: HLC]

    public init(nodes: [NodeID: HLC] = [:], links: [Link: HLC] = [:]) {
        self.nodes = nodes
        self.links = links
    }
}

/// A link that `resolved` had to drop, for telling the person.
public struct DroppedLink: Equatable, Sendable {
    public var link: Link
    /// What the input takes in its place. Nil: nothing, for a mask or a branch that was part of
    /// a cycle.
    public var instead: NodeID?
}

extension EditGraph {
    /// The edit with one link into each input and no cycles, and what had to be dropped for
    /// it. It depends only on the edit and its links' clocks, so every device gets the
    /// same. No node is removed: one that loses its place stays, unconnected.
    ///
    /// 1. **Paths into the same input** are followed back to the nearest node they share,
    ///    and put in one line: the lowest priority among the paths' next nodes goes first,
    ///    again and again. For nodes that were inserted, that's the line one device would
    ///    have made. The photo is a node like any other here: two tools inserted at the
    ///    very start share only that.
    /// 2. **Paths that can't be put in one line**, because they share nothing (two masks
    ///    made from scratch) or a node on them also leads to another output, which would
    ///    change: the newest link wins.
    /// 3. **In a cycle**, the newest link goes. A picture input left with nothing takes the
    ///    photo, if its node still leads anywhere.
    ///
    /// Links into an input that this version doesn't know are left as they are, however many:
    /// how they go together is for a version that knows it to say.
    public func resolved(_ clocks: GraphClocks = GraphClocks()) -> (graph: EditGraph, dropped: [DroppedLink]) {
        var links = links
        var dropped: [DroppedLink] = []
        func age(_ link: Link) -> (HLC, Link) { (clocks.links[link] ?? HLC(millis: 0, device: ""), link) }
        func isOlder(_ a: Link, _ b: Link) -> Bool { age(a) < age(b) }

        while true {
            let into = Dictionary(grouping: links, by: Input.init)
            let conflicts = into.filter { $0.value.count > 1 && Link.inputs.contains($0.key.name) }
            if conflicts.isEmpty { break }
            // Those furthest upstream first, so that the paths into the next are settled.
            let ready = conflicts.compactMap { input, links -> (input: Input, paths: [[Link]])? in
                let paths = links.compactMap { Self.path(back: $0, into) }
                return paths.count == links.count ? (input, paths) : nil
            }.min { $0.input < $1.input }
            if let ready, let (old, new) = line(ready.paths, into: ready.input, among: links) {
                links = links.subtracting(old).union(new)
                continue
            }
            // If none is ready, they wait for each other in a cycle: the newest link of them
            // all is settled first.
            let candidates = ready.map { conflicts[$0.input]! } ?? Array(conflicts.values.joined())
            let winner = candidates.max(by: isOlder)!
            for link in conflicts[Input(winner)]!.sorted() where link != winner {
                links.remove(link)
                dropped.append(DroppedLink(link: link, instead: winner.from))
            }
        }

        let unknown = links.filter { !Link.inputs.contains($0.input) }
        links.subtract(unknown)
        while let link = links.filter({ Self.upstream(of: $0.from, in: links).contains($0.to) || $0.from == $0.to }).max(by: isOlder) {
            links.remove(link)
            dropped.append(DroppedLink(link: link, instead: link.input == Link.image ? .photo : nil))
        }
        links.formUnion(unknown)
        // A node that leads nowhere needs none: one that Reset All took out, say.
        let fed = Set(links.map(Input.init)), leading = Set(links.map(\.from))
        for link in base.links.union(dropped.map(\.link)) where link.input == Link.image && !fed.contains(Input(link))
            && (leading.contains(link.to) || nodes[link.to] == nil && !base.nodes.contains(link.to)) {
            links.insert(Link(from: .photo, to: link.to))
        }

        var graph = self
        graph.links = links
        return (graph, dropped)
    }

    /// This edit, as the library has it, with changes made to an earlier one that aren't saved
    /// yet: what sync would come to if they were saved now. So where both changed a node or
    /// a link, the unsaved change stays: it's the newest.
    func merging(changesFrom old: EditGraph, to new: EditGraph, _ clocks: GraphClocks) -> EditGraph {
        // One from a newer Lightmill isn't changed.
        if new == old || isNewer { return self }
        if self == old { return new }
        var merged = self, clocks = clocks
        for id in Set(old.nodes.keys).union(new.nodes.keys) where old.nodes[id] != new.nodes[id] { merged.nodes[id] = new.nodes[id] }
        if new.imported != old.imported { merged.imported = new.imported }
        let added = new.links.subtracting(old.links)
        merged.links = links.subtracting(old.links.subtracting(new.links)).union(added)
        for link in added { clocks.links[link] = HLC(millis: .max, device: "") }
        return merged.resolved(clocks).graph
    }

    /// Where a link goes.
    private struct Input: Hashable, Comparable {
        let node: NodeID, name: String
        init(node: NodeID, name: String) { self.node = node; self.name = name }
        init(_ link: Link) { self.init(node: link.to, name: link.input) }
        static func < (a: Input, b: Input) -> Bool { (a.node, a.name) < (b.node, b.name) }
    }

    /// What a path into such an input is made of.
    private static func onPath(_ input: String) -> String { input == Link.mask ? Link.mask : Link.image }

    /// The links from this one back to where its picture, or its mask, starts. A picture's
    /// path follows pictures, also from a Mix's branch, and a mask's follows masks. Nil if
    /// there's a conflict on the way, or a cycle.
    private static func path(back link: Link, _ into: [Input: [Link]]) -> [Link]? {
        var path = [link], seen: Set<NodeID> = [link.from]
        while let next = into[Input(node: path.last!.from, name: onPath(link.input))] {
            guard next.count == 1, seen.insert(next[0].from).inserted else { return nil }
            path.append(next[0])
        }
        return path
    }

    /// The outputs a node leads to, through any inputs. One that leads nowhere isn't an output.
    private func outputs(of id: NodeID, in links: Set<Link>) -> Set<NodeID> {
        let from = Dictionary(grouping: links, by: \.from)
        var found: Set<NodeID> = [id], next = [id]
        while let at = next.popLast() {
            for link in from[at] ?? [] where found.insert(link.to).inserted { next.append(link.to) }
        }
        return found.filter { from[$0] == nil && nodes[$0] == nil && !base.nodes.contains($0) }
    }

    /// Paths into one input (each from its last link back), put in one line: the links that
    /// go and the ones that come. Nil if they can't be.
    private func line(_ paths: [[Link]], into input: Input, among links: Set<Link>) -> (old: Set<Link>, new: Set<Link>)? {
        guard let shared = paths[0].first(where: { link in paths.allSatisfy { $0.contains { $0.from == link.from } } })?.from else { return nil }
        // Each path from the shared node on, without it.
        let parts = paths.map { $0.prefix(through: $0.firstIndex { $0.from == shared }!) }
        let old = Set(parts.joined())
        var next = parts.map { $0.dropLast().map(\.from) }
        var line = [shared]
        while let first = next.compactMap(\.last).min(by: { place($0) < place($1) }) {
            line.append(first)
            // Two of the paths can share a node that the others don't have.
            for i in next.indices where next[i].last == first { next[i].removeLast() }
        }
        let outputs = outputs(of: input.node, in: links)
        guard line.dropFirst().allSatisfy({ self.outputs(of: $0, in: links).isSubset(of: outputs) }) else { return nil }
        let new = Set(zip(line, line.dropFirst()).map { Link(from: $0, to: $1, input: Self.onPath(input.name)) })
        return (old, new.union([Link(from: line.last!, to: input.node, input: input.name)]))
    }
}
