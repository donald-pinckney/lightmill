@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// A device with one photo's edit: what its library would hold.
private struct Device {
    var graph: EditGraph
    var clocks = GraphClocks()
    let name: String
    var time: Int64 = 0

    /// The edit as the app shows it.
    var shown: EditGraph { graph.resolved(clocks).graph }

    /// A change to the edit as shown, saved: what differs from the stored rows gets a new
    /// clock, also what `resolved` had settled.
    mutating func change(_ edit: (inout EditGraph) -> Void) {
        var new = shown
        edit(&new)
        time += 1
        let now = HLC(millis: time, device: name)
        for link in new.links.symmetricDifference(graph.links) { clocks.links[link] = now }
        for id in Set(new.nodes.keys).union(graph.nodes.keys) where new.nodes[id] != graph.nodes[id] { clocks.nodes[id] = now }
        graph = new
    }

    mutating func receive(_ other: Device) {
        (graph, clocks) = graph.merged(clocks, with: other.graph, other.clocks)
        time = max(time, other.time)
    }

    func hasTheSame(as other: Device) -> Bool { graph == other.graph && clocks == other.clocks }
}

private extension EditGraph {
    /// This edit with another device's changes, as the library's rows merge: of each node and each link, the one that
    /// changed last. Merging is the same in any order, and however often it's done.
    /// Both must be the same photo's edit, so with the same base.
    func merged(_ clocks: GraphClocks, with other: EditGraph, _ otherClocks: GraphClocks) -> (graph: EditGraph, clocks: GraphClocks) {
        precondition(base == other.base, "an edit's base never changes")
        var graph = self, clocks = clocks
        for (id, clock) in otherClocks.nodes where clocks.nodes[id].map({ $0 < clock }) ?? true {
            graph.nodes[id] = other.nodes[id]
            clocks.nodes[id] = clock
        }
        var links = links
        let theirs = other.links
        for (link, clock) in otherClocks.links where clocks.links[link].map({ $0 < clock }) ?? true {
            if theirs.contains(link) { links.insert(link) } else { links.remove(link) }
            clocks.links[link] = clock
        }
        graph.links = links
        return (graph, clocks)
    }
}

final class GraphMergeTests: XCTestCase {
    private func devices(_ count: Int, _ start: EditGraph) -> [Device] {
        (0..<count).map { Device(graph: start, name: "\($0)") }
    }

    /// Everything any merge must hold, whatever the devices did.
    private func check(_ devices: [Device], _ random: inout SeededRandom, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        var all: [Device] = []
        for _ in 0..<4 {
            // In any order, some of them twice, and in groups.
            var groups = (devices + devices.filter { _ in Bool.random(using: &random) }).shuffled(using: &random)
            while groups.count > 1 {
                let other = groups.removeLast()
                groups[Int.random(in: 0..<groups.count, using: &random)].receive(other)
            }
            all.append(groups[0])
        }
        let merged = all[0]
        XCTAssert(all.allSatisfy { $0.hasTheSame(as: merged) }, "the order of merging matters: \(message)", file: file, line: line)

        let (graph, _) = merged.graph.resolved(merged.clocks)
        for other in all { XCTAssertEqual(other.graph.resolved(other.clocks).graph, graph, message, file: file, line: line) }
        assertSettled(graph, message, file: file, line: line)
        XCTAssertEqual(graph.nodes, merged.graph.nodes, "a node changed: \(message)", file: file, line: line)
        XCTAssertEqual(Set(graph.nodes.keys), Set(devices.flatMap(\.graph.nodes.keys)), "a node vanished: \(message)", file: file, line: line)
        for clocks in [merged.clocks, GraphClocks()] {
            let again = graph.resolved(clocks)
            XCTAssertEqual(again.graph, graph, "resolving twice changes it: \(message)", file: file, line: line)
            XCTAssertEqual(again.dropped, [], message, file: file, line: line)
        }
    }

    private func assertSettled(_ graph: EditGraph, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let links = graph.links
        let inputs = links.map { "\($0.to).\($0.input)" }
        XCTAssertEqual(inputs.count, Set(inputs).count, "an input with two links: \(message)", file: file, line: line)
        for id in Set(links.map(\.to)) {
            XCTAssertFalse(EditGraph.upstream(of: id, in: links).contains(id), "a cycle at \(id): \(message)", file: file, line: line)
        }
        for id in graph.base.nodes + [.output] {
            XCTAssert(links.contains { $0.to == id && $0.input == Link.image }, "\(id) has no picture: \(message)", file: file, line: line)
        }
    }

    // MARK: Inserting on several devices

    /// Nodes inserted on two to four devices, some of them on more than one, give the graph
    /// that one device would have made: whatever order they're merged in, and whether or
    /// not a device saves a settled merge in between.
    func testInsertionsMergeToWhatOneDeviceWouldMake() {
        var random = SeededRandom(10)
        for trial in 0..<trials(1500) {
            var start = EditGraph.randomPath(&random)
            var outputs: [NodeID] = [.output]
            if Bool.random(using: &random) {
                // A second output, from somewhere along the path (or straight from the photo).
                let from = ([.photo] + start.path()).randomElement(using: &random)!
                let branch = (0..<Int.random(in: 0...3, using: &random)).map { NodeID("w\($0)") }
                for id in branch { start.nodes[id] = testNode(Double(Int.random(in: 0...9, using: &random))) }
                start.rewire(branch, from: from, to: "output2")
                outputs.append("output2")
            }
            let new = (0..<Int.random(in: 2...5, using: &random)).map {
                (id: NodeID("x\($0)"), node: testNode(Double(Int.random(in: 0...9, using: &random))), output: outputs.randomElement(using: &random)!)
            }
            var one = start
            for x in new.shuffled(using: &random) { one.insert(x.node, as: x.id, onPathTo: x.output) }

            var devices = devices(Int.random(in: 2...4, using: &random), start)
            for (i, x) in new.shuffled(using: &random).enumerated() {
                for d in devices.indices where d == i % devices.count || Int.random(in: 0..<4, using: &random) == 0 {
                    devices[d].change { $0.insert(x.node, as: x.id, onPathTo: x.output) }
                }
            }
            check(devices, &random, "trial \(trial)")
            var merged = devices[0]
            for other in devices.dropFirst().shuffled(using: &random) {
                merged.receive(other)
                XCTAssertEqual(merged.graph.resolved(merged.clocks).dropped, [], "trial \(trial)")
                if Bool.random(using: &random) { merged.change { _ in } }
            }
            XCTAssertEqual(merged.shown, one, "trial \(trial)")
        }
    }

    func testTwoToolsInTheSamePlaceKeepBoth() {
        var d = devices(2, EditGraph(path: [("sharpen", 1), ("tone", 9)]))
        d[0].change { $0.insert(testNode(5), as: "mixer") }
        d[1].change { $0.insert(testNode(6), as: "grading") }
        d[0].receive(d[1])
        XCTAssertEqual(d[0].graph.links.filter { $0.to == "tone" }.count, 2)
        XCTAssertEqual(d[0].shown.path(), ["sharpen", "mixer", "grading", "tone"])
    }

    /// They share nothing but the photo, and belong in one line all the same.
    func testTwoToolsAtTheVeryStartKeepBoth() {
        var d = devices(2, EditGraph(path: [("tone", 9)]))
        d[0].change { $0.insert(testNode(2), as: "b") }
        d[1].change { $0.insert(testNode(1), as: "a") }
        d[0].receive(d[1])
        XCTAssertEqual(d[0].shown.path(), ["a", "b", "tone"])
        XCTAssertEqual(d[0].graph.resolved(d[0].clocks).dropped, [])
    }

    /// Three devices, some turning on the same tool: when `p`'s two sources are put in one
    /// line, `x` also leads to `q`. That's no reason to drop one: all lead to the same output.
    func testToolsTurnedOnOnMoreThanOneDeviceKeepAll() {
        var d = devices(3, EditGraph(path: [("tone", 9)]))
        let priorities: [NodeID: Double] = ["x": 2, "y": 3, "p": 5, "q": 6]
        for (i, ids) in ([["x", "p"], ["y", "p"], ["x", "q"]] as [[NodeID]]).enumerated() {
            for id in ids { d[i].change { $0.insert(testNode(priorities[id]!), as: id) } }
        }
        d[0].receive(d[1])
        d[0].receive(d[2])
        XCTAssertEqual(d[0].graph.resolved(d[0].clocks).dropped, [])
        XCTAssertEqual(d[0].shown.path(), ["x", "y", "p", "q", "tone"])
    }

    func testAToolBesideOneThatWasDeletedKeepsItsPlace() {
        var d = devices(2, EditGraph(path: [("a", 1), ("b", 5), ("c", 9)]))
        d[0].change { $0.delete("b") }
        d[1].change { $0.insert(testNode(6), as: "x") }
        d[0].receive(d[1])
        XCTAssertEqual(d[0].shown.path(), ["a", "b", "x", "c"])
        XCTAssertEqual(d[0].shown.nodes["b"]?.isOn, false)
    }

    func testTheNewestChangeToANodeWins() {
        var d = devices(2, EditGraph(path: [("a", 1)]))
        d[0].change { $0.nodes["a"]?.opacity = 0.5 }
        d[1].change { $0.delete("a") }
        d[1].change { $0.nodes["a"]?.name = "later" }
        let deleted = d[1].graph
        d[0].receive(d[1])
        XCTAssertEqual(d[0].graph, deleted)
    }

    // MARK: Changes that don't fit together

    /// Two masks for one tool share nothing: the newest wins and the other is kept.
    func testTheNewestOfTwoMasksWins() {
        for newest in 0...1 {
            var d = devices(2, EditGraph(path: [("a", 1), ("b", 5)]))
            for i in 0...1 {
                if i == newest { d[i].time = 10 }
                d[i].change {
                    $0.nodes[NodeID("mask\(i)")] = testNode(0)
                    $0.connect("a", NodeID("mask\(i)"))
                    $0.connect(NodeID("mask\(i)"), "b", Link.mask)
                }
            }
            d[0].receive(d[1])
            let (graph, dropped) = d[0].graph.resolved(d[0].clocks)
            let winner = NodeID("mask\(newest)"), loser = NodeID("mask\(1 - newest)")
            XCTAssertEqual(dropped, [DroppedLink(link: Link(from: loser, to: "b", input: Link.mask), instead: winner)])
            XCTAssert(graph.links.contains(Link(from: winner, to: "b", input: Link.mask)))
            XCTAssertEqual(graph.path(), ["a", "b"])
            XCTAssertNotNil(graph.nodes[loser])
        }
    }

    /// Two adjustments, each through a mask made from the picture they share. That the mask
    /// branches off is no reason to drop one.
    func testTwoMaskedAdjustmentsInTheSamePlaceKeepBothAndTheirMasks() {
        var d = devices(2, EditGraph(path: [("a", 1), ("b", 9)]))
        var masks: Set<Link> = []
        for (i, id) in (["x", "y"] as [NodeID]).enumerated() {
            let mask = NodeID("mask\(i)")
            d[i].change {
                $0.insert(testNode(Double(5 + i)), as: id)
                $0.nodes[mask] = testNode(0)
                $0.connect("a", mask)
                $0.connect(mask, id, Link.mask)
            }
            masks.formUnion([Link(from: "a", to: mask), Link(from: mask, to: id, input: Link.mask)])
        }
        d[0].receive(d[1])
        let (graph, dropped) = d[0].graph.resolved(d[0].clocks)
        XCTAssertEqual(dropped, [])
        XCTAssertEqual(graph.path(), ["a", "x", "y", "b"])
        XCTAssert(graph.links.isSuperset(of: masks))
    }

    /// Two changes to a mask are put in one line, like two changes to a picture.
    func testTwoToolsOnOneMaskKeepBoth() {
        var start = EditGraph(path: [("a", 1), ("b", 5)])
        start.connect("a", "sky")
        start.connect("sky", "b", Link.mask)
        var d = devices(2, start)
        for (i, id) in (["feather", "invert"] as [NodeID]).enumerated() {
            d[i].change {
                $0.nodes[id] = testNode(Double(i))
                $0.connect("sky", id, Link.mask)
                $0.connect(id, "b", Link.mask)
            }
        }
        d[0].receive(d[1])
        let (graph, dropped) = d[0].graph.resolved(d[0].clocks)
        XCTAssertEqual(dropped, [])
        let masks = [Link(from: "sky", to: "feather", input: Link.mask), Link(from: "feather", to: "invert", input: Link.mask), Link(from: "invert", to: "b", input: Link.mask)]
        XCTAssertEqual(graph.links.filter { $0.input == Link.mask }, Set(masks))
    }

    /// One device's new tool also feeds a second output, which the other's mustn't change.
    func testANodeSomethingElseUsesIsntMoved() {
        var d = devices(2, EditGraph(path: [("a", 1), ("b", 9)]))
        d[0].change { $0.insert(testNode(5), as: "x"); $0.connect("x", "output2") }
        d[1].time = 10
        d[1].change { $0.insert(testNode(4), as: "y") }
        d[0].receive(d[1])
        let (graph, dropped) = d[0].graph.resolved(d[0].clocks)
        XCTAssertEqual(graph.path(), ["a", "y", "b"])
        XCTAssertEqual(graph.path(to: "output2"), ["a", "x"])
        XCTAssertEqual(dropped, [DroppedLink(link: Link(from: "x", to: "b"), instead: "y")])
    }

    /// Two tools swapped by hand on one device, and one inserted between them on the other:
    /// the links make a circle.
    func testASwapAndAnInsertionBetweenKeepAWorkingPath() {
        for newest in 0...1 {
            var d = devices(2, EditGraph(path: [("a", 1), ("b", 5)]))
            d[newest].time = 10
            d[0].change { $0.rewire(["b", "a"]) }
            d[1].change { $0.insert(testNode(3), as: "x") }
            d[0].receive(d[1])
            let (graph, dropped) = d[0].graph.resolved(d[0].clocks)
            assertSettled(graph, "")
            XCTAssertEqual(graph.path(), newest == 0 ? ["b", "a"] : ["x", "b", "a"])
            XCTAssertFalse(dropped.isEmpty)
        }
    }

    /// Each device puts the other's first: neither saw a circle.
    func testACircleOfMasksLosesItsNewestLink() {
        var d = devices(2, EditGraph(path: [("a", 1)]))
        d[0].change { $0.connect("m", "n", Link.mask) }
        d[1].time = 10
        d[1].change { $0.connect("n", "m", Link.mask) }
        d[0].receive(d[1])
        let (graph, dropped) = d[0].graph.resolved(d[0].clocks)
        XCTAssertEqual(dropped, [DroppedLink(link: Link(from: "n", to: "m", input: Link.mask), instead: nil)])
        XCTAssertEqual(graph.links.filter { $0.input == Link.mask }, [Link(from: "m", to: "n", input: Link.mask)])
    }

    /// A page of changes has arrived with a link but not yet its node.
    /// Two devices with a newer version each add a tool at the end of the same branch. What that
    /// comes to is for such a version to say: here both links stay, also when it's saved.
    func testLinksIntoAnUnknownInputStay() {
        let input = "from a newer version", into = ["a", "b"].map { Link(from: $0, to: "mix", input: input) }
        var start = EditGraph(path: [("exposure", 1), ("mix", 5), ("tone", 9)])
        start.nodes["branched"] = testNode(2)
        start.connect("exposure", "branched")
        start.connect("branched", "mix", input)
        for (first, second) in [("a", "b"), ("b", "a")] as [(NodeID, NodeID)] {
            var d = devices(3, start)
            for (i, id) in [first, second].enumerated() {
                d[i].change {
                    $0.nodes[id] = testNode(3)
                    $0.connect("branched", id)
                    $0.connect(id, "mix", input)
                }
            }
            d[2].receive(d[0]); d[2].receive(d[1])
            let (graph, clocks) = (d[2].graph, d[2].clocks)
            XCTAssertEqual(graph.links.filter { $0.input == input }, Set(into))
            XCTAssertEqual(graph.resolved(clocks).graph, graph)
            XCTAssertEqual(graph.resolved(clocks).dropped, [])
            XCTAssertEqual(d[2].shown.path(), ["exposure", "mix", "tone"])
            // A change here is saved, and nothing else.
            d[2].change { $0.insert(testNode(7), as: "grading") }
            XCTAssertEqual(d[2].graph.path(), ["exposure", "mix", "grading", "tone"])
            for link in graph.links.union(into) where link.to == "mix" || ["a", "b", "branched"].contains(link.to) {
                XCTAssert(d[2].graph.links.contains(link), "\(link)")
                XCTAssertEqual(d[2].clocks.links[link], clocks.links[link], "\(link)")
            }
            // Two tools in the same place on the path are still put in one line.
            d[0].receive(d[1])
            d[0].change { $0.insert(testNode(6), as: "mixer") }
            d[0].receive(d[2])
            XCTAssertEqual(d[0].shown.path(), ["exposure", "mix", "mixer", "grading", "tone"])
            XCTAssertEqual(d[0].shown.links.filter { $0.input == input }, Set(into))
        }
    }

    /// A circle through such an input is left to a version that knows it, too.
    func testACircleThroughAnUnknownInputStays() {
        var graph = EditGraph(path: [("mix", 1), ("tone", 9)])
        graph.connect("tone", "mix", "from a newer version")
        let (resolved, dropped) = graph.resolved()
        XCTAssertEqual(resolved, graph)
        XCTAssertEqual(dropped, [])
        graph.insert(testNode(5), as: "grading")
        XCTAssertEqual(graph.path(), ["mix", "grading", "tone"])
    }

    func testALinkCanArriveBeforeItsNode() {
        var graph = EditGraph(path: [("a", 1), ("b", 9)])
        graph.links.formUnion([Link(from: "a", to: "late"), Link(from: "late", to: "b"), Link(from: "a", to: "x"), Link(from: "x", to: "b")])
        graph.links.remove(Link(from: "a", to: "b"))
        graph.nodes["x"] = testNode(5)
        XCTAssertEqual(graph.resolved().graph.path(), ["a", "x", "late", "b"])
    }

    // MARK: Anything at all

    /// One change someone could make in the app or a graph editor.
    private func randomChange(_ graph: inout EditGraph, _ random: inout SeededRandom) {
        let outputs: [NodeID] = [.output, "output2"]
        let ids = graph.nodes.keys.sorted()
        let priority = Double(Int.random(in: 0...9, using: &random))
        switch Int.random(in: 0..<8, using: &random) {
        case 0, 1:
            graph.insert(testNode(priority), as: NodeID("x\(random.next())"), onPathTo: outputs.randomElement(using: &random)!)
        case 2:
            // A standard tool the edit doesn't have, or one that was left unconnected.
            let n = Int.random(in: 0..<4, using: &random)
            graph.insert(testNode(Double(n * 2)), as: NodeID("standard\(n)"), onPathTo: outputs.randomElement(using: &random)!)
        case 3:
            graph.delete(ids.randomElement(using: &random)!)
        case 4:
            graph.nodes[ids.randomElement(using: &random)!]?.opacity = Float.random(in: 0...1, using: &random)
        case 5:
            // Reorder a whole path, where nothing else depends on it.
            let output = outputs.randomElement(using: &random)!
            var new = graph
            new.rewire(graph.path(to: output).shuffled(using: &random), to: output)
            if !Self.hasCycle(new) { graph = new }
        default:
            // Any input to any source, a picture or a mask.
            var new = graph
            let to = (ids + outputs).randomElement(using: &random)!
            let from = ([.photo] + ids).randomElement(using: &random)!
            new.connect(from, to, outputs.contains(to) || Bool.random(using: &random) ? Link.image : Link.mask)
            if !Self.hasCycle(new) { graph = new }
        }
    }

    private static func hasCycle(_ graph: EditGraph) -> Bool {
        let links = graph.links
        return Set(links.map(\.to)).contains { EditGraph.upstream(of: $0, in: links).contains($0) }
    }

    /// Two to four devices do anything, exchange what they have now and then, and at the end
    /// all have the same working edit.
    func testDevicesThatDoAnythingEndUpWithTheSameEdit() {
        var random = SeededRandom(20)
        var drops = 0, circles = 0
        for trial in 0..<trials(1200) {
            var start = EditGraph.randomPath(&random)
            start.connect(([.photo] + start.path()).randomElement(using: &random)!, "output2")
            var devices = devices(Int.random(in: 2...4, using: &random), start)
            for _ in 0..<Int.random(in: 1...3, using: &random) {
                for d in devices.indices {
                    for _ in 0..<Int.random(in: 0...3, using: &random) {
                        devices[d].change { randomChange(&$0, &random) }
                        assertSettled(devices[d].graph, "one device's own changes, trial \(trial)")
                    }
                }
                if Bool.random(using: &random) {
                    let from = devices.randomElement(using: &random)!
                    devices[Int.random(in: 0..<devices.count, using: &random)].receive(from)
                }
                check(devices, &random, "trial \(trial)")
            }
            let sent = devices
            for d in devices.indices { for other in sent.shuffled(using: &random) { devices[d].receive(other) } }
            XCTAssert(devices.allSatisfy { $0.hasTheSame(as: devices[0]) }, "trial \(trial)")
            if Self.hasCycle(devices[0].graph) { circles += 1 }
            drops += devices[0].graph.resolved(devices[0].clocks).dropped.isEmpty ? 0 : 1
        }
        // The changes do meet: this isn't testing nothing.
        XCTAssertGreaterThan(drops, trials(200))
        XCTAssertGreaterThan(circles, trials(50))
    }
}
