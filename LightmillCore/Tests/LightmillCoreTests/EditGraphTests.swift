@testable import LightmillCore
import XCTest

/// Random numbers from a seed, so that a failure happens again.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A node of a made-up tool, for tests about structure.
func testNode(_ priority: Double, tool: ToolID = ToolID(rawValue: "test")) -> Node {
    Node(tool: tool, priority: priority, settings: ToolSettings(version: 1))
}

extension EditGraph {
    /// A path of made-up nodes, each with its priority.
    init(path: [(id: NodeID, priority: Double)]) {
        self.init(base: .list(path.map(\.id)), nodes: Dictionary(uniqueKeysWithValues: path.map { ($0.id, testNode($0.priority)) }))
    }

    /// Takes a link to its input, in place of the one there.
    mutating func connect(_ from: NodeID, _ to: NodeID, _ input: String = Link.image) {
        links = links.filter { !($0.to == to && $0.input == input) }.union([Link(from: from, to: to, input: input)])
    }

    /// Puts nodes in this order, from `start` to `output`, as someone would by hand.
    mutating func rewire(_ order: [NodeID], from start: NodeID = .photo, to output: NodeID = .output) {
        for (from, to) in zip([start] + order, order + [output]) { connect(from, to) }
    }
}

final class EditGraphTests: XCTestCase {
    let exposure = Node(tool: .exposure, priority: 5, settings: ToolSettings(version: 1, values: ["exposure": SettingValue(Float(0.7))]))

    // MARK: The standard pipeline

    func testTheStandardOrderIsTodays() throws {
        let operations: [ToolID: String] = [
            .exposure: "exposure", .toneMapping: "sigmoid", .toneEqualizer: "toneequal", .localContrast: "bilat",
            .colorCalibration: "channelmixerrgb", .colorMixer: "colorequal", .colorGrading: "colorbalancergb",
            .denoise: "denoiseprofile", .sharpening: "sharpen", .lensCorrection: "lens", .rotatePerspective: "ashift",
            .orientation: "flip", .crop: "crop",
        ]
        let items = operations.values.map { HistoryItem(operation: $0, moduleVersion: 1, params: Data()) }
        XCTAssertEqual(try Base.standardTools.map { try XCTUnwrap(operations[$0]) }, EditHistory(items: items).pipe.map(\.operation))
        XCTAssertEqual(EditGraph().path(), Base.standardTools.map { NodeID($0) })
    }

    /// Priorities are stored in edits, so they never change.
    func testPrioritiesArePinned() {
        XCTAssertEqual(Base.standardTools.map(\.rawValue), [
            "denoise", "lens_correction", "rotate_perspective", "orientation", "exposure", "tone_equalizer", "crop",
            "color_calibration", "sharpening", "color_mixer", "color_grading", "tone_mapping", "local_contrast",
        ])
        XCTAssertEqual(Base.standardTools.map { Base.priority(of: $0) }, (1...13).map(Double.init))
        XCTAssertNil(Base.priority(of: ToolID(rawValue: "from_the_future")))
    }

    func testTurningToolsOnInAnyOrderGivesTheSameGraph() throws {
        var random = SeededRandom(1)
        var first: Data?
        for _ in 0..<50 {
            var graph = EditGraph()
            for tool in Base.standardTools.shuffled(using: &random) {
                graph.insert(testNode(Base.priority(of: tool)!, tool: tool), as: NodeID(tool))
            }
            XCTAssert(graph.added.isEmpty && graph.removed.isEmpty)
            first = try first ?? graph.json()
            XCTAssertEqual(try graph.json(), first)
        }
    }

    // MARK: Inserting

    func testASecondExposureGoesAfterTheFirst() {
        var graph = EditGraph()
        let id = NodeID.random(.exposure)
        graph.insert(exposure, as: id)
        XCTAssertEqual(graph.path().firstIndex(of: id), graph.path().firstIndex(of: "exposure").map { $0 + 1 })
        XCTAssertEqual(graph.added, [Link(from: "exposure", to: id), Link(from: id, to: "tone_equalizer")])
        XCTAssertEqual(graph.removed, [Link(from: "exposure", to: "tone_equalizer")])
        XCTAssertNotEqual(id, NodeID.random(.exposure))
    }

    func testAnyOrderOfInsertionsGivesTheSameGraphOnAnyPath() {
        var random = SeededRandom(2)
        for trial in 0..<1500 {
            var start = EditGraph.randomPath(&random)
            if Bool.random(using: &random) { start.rewire(start.path().shuffled(using: &random)) }
            let before = start.path()
            let new = (0..<Int.random(in: 2...4, using: &random)).map { (NodeID("x\($0)"), testNode(Double(Int.random(in: 0...9, using: &random)))) }
            var graphs: [EditGraph] = []
            for _ in 0..<6 {
                var graph = start
                for (id, node) in new.shuffled(using: &random) { graph.insert(node, as: id) }
                graphs.append(graph)
            }
            XCTAssert(graphs.allSatisfy { $0 == graphs[0] }, "trial \(trial)")
            XCTAssertEqual(graphs[0].path().filter(before.contains), before, "the nodes already there don't move")
            XCTAssertEqual(graphs[0].path().count, before.count + new.count)
        }
    }

    func testInsertingANodeThatsThereOnlySetsIt() {
        var graph = EditGraph()
        graph.rewire(["tone_mapping", "exposure"])
        let links = graph.links
        graph.insert(exposure, as: "exposure")
        XCTAssertEqual(graph.links, links)
        graph.delete("exposure")
        XCTAssertEqual(graph.links, links)
        XCTAssertEqual(graph.nodes["exposure"]?.isOn, false)
        graph.insert(exposure, as: "exposure")
        XCTAssertEqual(graph.nodes["exposure"]?.isOn, true)
        // A base tool that was left out goes back by the rule, and leaves its old source.
        graph.insert(testNode(7, tool: .crop), as: "crop")
        XCTAssertEqual(graph.path(), ["tone_mapping", "exposure", "crop"])
    }

    /// A merge can leave a node unconnected, with a mask from a tool it's now put before.
    func testInsertingAnUnconnectedNodeMakesNoCircle() {
        var graph = EditGraph(path: [("a", 1), ("b", 5)])
        graph.connect("b", "x", Link.mask)
        graph.insert(testNode(3), as: "x")
        XCTAssertEqual(graph.path(), ["a", "x", "b"])
        XCTAssertFalse(graph.links.contains { $0.input == Link.mask })
    }

    // MARK: The stored form

    func testAnUntouchedEditStoresNoLinks() throws {
        XCTAssertEqual(String(decoding: try EditGraph(nodes: ["exposure": exposure]).json(), as: UTF8.self), """
        {"added":[],"base":{"standard":1},"nodes":{"exposure":{"enabled":true,"opacity":1,"priority":5,\
        "settings":{"exposure":0.7,"version":1},"tool":"exposure"}},"removed":[],"version":1}
        """)
    }

    func testAWholeGraphComesBack() throws {
        var random = SeededRandom(3)
        let item = HistoryItem(operation: "agx", moduleVersion: 7, params: Data([1, 2, 255]), blendVersion: 14, blendParams: Data([9]))
        for _ in 0..<50 {
            var graph = EditGraph.randomPath(&random)
            graph.imported = DarktableEdit(order: .v50, items: [item])
            var node = exposure
            node.opacity = 0.3
            node.name = "Sky / left"
            node.imported = DarktableItem(item)
            for _ in 0..<5 { graph.insert(node, as: .random(.exposure)) }
            graph.delete(graph.nodes.keys.min()!)
            graph.connect(.photo, graph.path().last!, Link.mask)
            let json = try graph.json()
            let back = try JSONDecoder().decode(EditGraph.self, from: json)
            XCTAssertEqual(back, graph)
            XCTAssertEqual(try back.json(), json)
        }
    }

    /// Sets and dictionaries are in another order in every graph that was put together
    /// another way, and must not be in the stored form.
    func testTheSameEditIsTheSameBytes() throws {
        var random = SeededRandom(4)
        let nodes = (0..<40).map { NodeID("n\($0)") }
        var first: Data?
        for _ in 0..<20 {
            var graph = EditGraph(base: .list(nodes))
            for id in nodes.shuffled(using: &random) { graph.nodes[id] = testNode(1) }
            graph.links = Set(zip([.photo] + nodes.reversed(), nodes.reversed() + [.output]).map { Link(from: $0, to: $1) }.shuffled(using: &random))
            first = try first ?? graph.json()
            XCTAssertEqual(try graph.json(), first)
        }
    }

    func testWhatANewerVersionAddedIsKept() throws {
        let json = """
        {"added":[{"from":"glow","input":"halo","to":"film-1"},{"from":"exposure","input":"image","to":"film-1"},\
        {"from":"film-1","input":"image","to":"tone_equalizer"}],"base":{"standard":1},"created_by":{"build":[7,null]},"nodes":{"film-1":\
        {"blend":{"mode":"soft"},"color_label":3,"enabled":true,"opacity":0.7,"priority":5.5,\
        "settings":{"stock":{"grain":[0.1,true]},"version":4},"tool":"film_look"}},\
        "removed":[{"from":"exposure","input":"image","to":"tone_equalizer"}],"version":1}
        """
        let graph = try JSONDecoder().decode(EditGraph.self, from: Data(json.utf8))
        XCTAssertEqual(graph.nodes["film-1"]?.tool.rawValue, "film_look")
        XCTAssertEqual(graph.path().firstIndex(of: "film-1"), 5)
        XCTAssertEqual(String(decoding: try graph.json(), as: UTF8.self), json)
        // Also after a change to it here.
        var changed = graph
        changed.nodes["film-1"]?.enabled = false
        XCTAssertEqual(String(decoding: try changed.json(), as: UTF8.self), json.replacingOccurrences(of: #""enabled":true"#, with: #""enabled":false"#))
    }

    func testANewerEditIsRefusedClearly() {
        for (json, error) in [
            (#"{"version":2,"nodes":"another form"}"#, NewerEditError(found: 2, supported: 1)),
            (#"{"version":1,"base":{"standard":3},"nodes":{},"added":[],"removed":[]}"#, NewerEditError(found: 3, supported: 1)),
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(EditGraph.self, from: Data(json.utf8))) {
                XCTAssertEqual($0 as? NewerEditError, error)
            }
        }
    }
}

extension NodeID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(value) }
}

extension EditGraph {
    /// Up to six nodes in any order of priority, as if wired by hand.
    static func randomPath(_ random: inout SeededRandom) -> EditGraph {
        EditGraph(path: (0..<Int.random(in: 1...6, using: &random)).map { (NodeID("n\($0)"), Double(Int.random(in: 0...9, using: &random))) })
    }
}
