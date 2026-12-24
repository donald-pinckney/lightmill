@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// Edits in the library's rows, and between devices. What the apps do to them is in
/// `EditDocumentTests`, and older libraries in `SavedLibraryTests`.
final class EditStorageTests: XCTestCase {
    static let photo = PhotoInfo(key: PhotoKey(contentHash: "00000000000000f1"), filename: "A.RAF")
    var id: String { Self.photo.id }
    var dir: URL!
    override func setUpWithError() throws { dir = try temporaryDirectory(self) }

    /// A device with the photo at its start.
    func device(_ name: String, now: @escaping () -> Int64 = { 1_000_000 }) throws -> LightmillStore {
        let store = try LightmillStore(path: dir.appendingPathComponent(name + ".db").path, device: name, now: now)
        try store.addPhoto(Self.photo, addedTime: Date(timeIntervalSince1970: 1))
        try store.save(EditDocument(isRaw: true), for: id)
        return store
    }

    func rows(_ store: LightmillStore) throws -> [String] {
        try SavedLibraryTests.edits.flatMap { try store.db.query("SELECT * FROM \($0)").map { try json($0.mapValues { SyncValue($0) }) }.sorted() }
    }

    // MARK: Tools

    /// A tool that darktable has no module for, and that this Lightmill hasn't either, is
    /// stored and undone like any other.
    func testAToolOnlyLightmillHas() async throws {
        let store = try device("a"), other = try device("b"), server = InMemorySyncServer()
        let tones = Node(tool: ToolID(rawValue: "test_tones"), priority: 5.2, settings: ToolSettings(version: 3, values: [
            "highlights": SettingValue(-0.7), "curve": .list([.number(1), .bool(true), .null]), "mode": .object(["name": .text("soft \"light\" / é")]),
        ]), opacity: 0.3, name: "Mine")
        var document = try store.document(for: id)
        document.change("test_tones") { $0.insert(tones, as: "test_tones") }
        document.change("test_tones") { $0.nodes["test_tones"]!.settings.values["highlights"] = SettingValue(0.2) }
        document.change("test_tones") { $0.nodes["test_tones"]!.enabled = false }
        document.change("exposure") { $0.update(TestGraphs.bright) }
        document.change("test_tones") { $0.nodes["test_tones"]!.settings.values["highlights"] = SettingValue(1) }
        document.undo()
        try store.save(document, for: id)
        try await store.sync(with: server); try await other.sync(with: server)
        var opened = try store.document(for: id)
        XCTAssertEqual(opened.graph, document.graph)
        XCTAssertEqual(try other.graph(for: id), document.graph)
        XCTAssertEqual(opened.graph.nodes["test_tones"]?.settings.values["highlights"], .number(0.2))
        XCTAssertEqual(opened.graph.path().firstIndex(of: "test_tones"), opened.graph.path().firstIndex(of: "exposure")! + 1)
        opened.redo()
        XCTAssertEqual(opened.graph.nodes["test_tones"]?.settings.values["highlights"], .number(1))
        while opened.canUndo { opened.undo() }
        XCTAssertEqual(opened.graph, opened.start)
        // darktable's sidecar has the rest of the edit.
        let sidecar = try XMPSidecar(data: DarktableTransfer.sidecar(for: id, in: store).data).history
        XCTAssertEqual(sidecar.settings(ExposureModule.self)?.exposure, 1.5)
        XCTAssertEqual(sidecar.items.count, EditHistory.defaults(isRaw: true).items.count)
    }

    /// Two devices with a newer Lightmill each add a tool at the end of the same branch, and this
    /// one, which doesn't know what it's for, then changes the edit. All of the branch stays.
    func testABranchFromANewerLightmillStays() async throws {
        nonisolated(unsafe) var time: Int64 = 1_000_000
        let stores = try ["a", "b", "old"].map { try device($0) { time += 10; return time } }, server = InMemorySyncServer()
        for store in stores + stores { try await store.sync(with: server) }
        let input = "from a newer version"
        try stores[0].edit(id) {
            $0.insert(Node(tool: ToolID(rawValue: "newer"), priority: 30, settings: ToolSettings(version: 1, values: ["mode": .text("add")])), as: "newer")
            $0.nodes["start"] = TestGraphs.node(TestGraphs.bright)
            $0.connect(.photo, "start")
            $0.connect("start", "newer", input)
        }
        for store in stores { try await store.sync(with: server) }
        for (store, end) in zip(stores, ["end-1", "end-2"] as [NodeID]) {
            try store.edit(id) {
                $0.nodes[end] = TestGraphs.node(TestGraphs.bright)
                $0.connect("start", end)
                $0.connect(end, "newer", input)
            }
        }
        for store in stores + stores { try await store.sync(with: server) }
        func branch(_ store: LightmillStore) throws -> [String] { try rows(store).filter { $0.contains("newer") || $0.contains("start") || $0.contains("end-") } }
        let before = try branch(stores[2])
        XCTAssertEqual(try stores[2].graph(for: id).links.filter { $0.input == input }.map(\.from).sorted(), ["end-1", "end-2"])
        var document = try stores[2].document(for: id)
        document.change("exposure") { $0.update(TestGraphs.bright) }
        document.change("crop") { $0.update(TestGraphs.cropped) }
        document.undo()
        try stores[2].save(merging: &document, for: id)
        XCTAssertGreaterThan(stores[2].pendingChangeCount, 0)
        for store in stores + stores { try await store.sync(with: server) }
        for store in stores {
            XCTAssertEqual(try branch(store), before)
            XCTAssertTrue(try store.graph(for: id).isEnabled("exposure"))
        }
    }

    /// Highlights & Shadows is kept as it is, on this device and others, though a sidecar only
    /// has a Tone Equalizer that comes close.
    func testHighlightsAndShadowsAreSaved() async throws {
        let store = try device("a"), other = try device("b"), server = InMemorySyncServer()
        let tones = HighlightsShadowsTests.tones(-0.8, 0.65, -0.35, 0.2)
        try store.edit(id) { $0.update(tones) }
        let graph = try store.graph(for: id)
        let (sidecar, notes) = try DarktableTransfer.sidecar(for: id, in: store)
        XCTAssertEqual(notes.map(\.instance), [ModuleInstanceID(operation: "toneequal", multiPriority: 1)])
        // Written again over the first, it's the same.
        let rewritten = try DarktableTransfer.sidecar(for: id, in: store, existing: sidecar).data
        XCTAssertEqual(try XMPSidecar(data: rewritten).history, try XMPSidecar(data: sidecar).history)
        try await store.sync(with: server); try await other.sync(with: server)
        let again = try LightmillStore(path: dir.appendingPathComponent("a.db").path, device: "a")
        for opened in [again, other] {
            XCTAssertEqual(try opened.graph(for: id), graph)
            XCTAssertEqual(try opened.document(for: id).graph.settings(HighlightsShadowsModule.self), tones)
        }
        // As the edit of a photo that isn't in the library yet, the sidecar's is a Tone Equalizer.
        let read = EditGraph(darktable: try XMPSidecar(data: sidecar).history, isRaw: true)
        XCTAssertEqual(read.nodes["tone_equalizer#1"]?.settings, tones.asToneEqualizer.settings)
        XCTAssertNil(read.nodes["highlights_shadows"])
    }

    /// Every setting of every tool, and all that a node can have.
    func testNodesAreStoredExactly() throws {
        let store = try device("a")
        var random = SeededRandom(133)
        for (n, tool) in (ToolFormatTests.edited as [any Tool]).enumerated() {
            for opacity in [1, 0.3, Float.random(in: 0...1, using: &random)] {
                try store.edit(id) { graph in
                    graph.update(tool)
                    let id = NodeID(type(of: tool).tool)
                    graph.nodes[id]!.opacity = opacity
                    graph.nodes[id]!.enabled = n % 2 == 0
                    graph.nodes[id]!.name = n % 3 == 0 ? "Name \(n)" : nil
                    graph.nodes[id]!.deleted = n % 4 == 0
                }
                let node = try XCTUnwrap(store.graph(for: id).nodes[NodeID(type(of: tool).tool)])
                XCTAssertEqual(node.settings, tool.settings)
                XCTAssertEqual(node.opacity.bitPattern, opacity.bitPattern)
                XCTAssertEqual([node.enabled, node.deleted, node.name != nil], [n % 2 == 0, n % 4 == 0, n % 3 == 0])
            }
        }
    }

    // MARK: Links

    /// Only links that aren't as the edit's base has them have rows.
    func testLinksOfItsOwn() throws {
        let store = try device("a")
        var document = try store.document(for: id)
        document.change { $0.insert(TestGraphs.node(TestGraphs.bright), as: "exposure-1") }
        try store.save(document, for: id)
        func links() throws -> [String] {
            try store.db.query("SELECT * FROM edit_links ORDER BY deleted, from_node").map { "\($0["from_node"]!.string!) \($0["to_node"]!.string!) \($0["deleted"]!.string!)" }
        }
        XCTAssertEqual(try links(), ["exposure exposure-1 0", "exposure-1 highlights_shadows 0", "exposure highlights_shadows 1"])
        XCTAssertEqual(try store.graph(for: id), document.graph)
        document.undo()
        try store.save(document, for: id)
        XCTAssertEqual(try links(), ["exposure highlights_shadows 0", "exposure exposure-1 1", "exposure-1 highlights_shadows 1"])
        XCTAssertEqual(try store.graph(for: id), .defaults(isRaw: true))
        XCTAssertNil(try store.editTime(for: id))
    }

    /// Resetting an import with an order of its own puts the links back too, and it's a photo
    /// that isn't edited. Its base stays.
    func testResettingAnImport() throws {
        let store = try device("a"), photo = PhotoInfo(key: PhotoKey(contentHash: "00000000000000f2"), filename: "B.RAF")
        try store.addPhoto(photo)
        let history = try XCTUnwrap(DarktableGraphTests.histories.first { $0.name == "custom order with instances" }).history
        try store.save(EditDocument(darktable: history, isRaw: true), for: photo.id)
        let imported = try store.graph(for: photo.id)
        XCTAssertNotNil(try store.editTime(for: photo.id))
        var document = try store.document(for: photo.id)
        document.resetAll()
        try store.save(document, for: photo.id)
        XCTAssertEqual(try store.graph(for: photo.id), .defaults(isRaw: true))
        XCTAssertEqual(try store.graph(for: photo.id).path(), Base.standard(1).nodes)
        XCTAssertEqual(try store.graph(for: photo.id).base, imported.base)
        XCTAssertNil(try store.editTime(for: photo.id))
        document = try store.document(for: photo.id)
        document.undo()
        try store.save(document, for: photo.id)
        XCTAssertEqual(try store.graph(for: photo.id), imported)
        XCTAssertEqual(EditHistory(try store.graph(for: photo.id)).order, history.order)
    }

    // MARK: What this version can't read

    /// An edit from a newer Lightmill is shown as well as it can be, and never written.
    func testANewerEditIsKeptByteForByte() throws {
        for (n, change) in ["graph_version = 2", #"base = '{"standard":2}'"#, #"base = '{"future":["exposure"]}', graph_version = 7"#].enumerated() {
            let store = try device("newer \(n)")
            try store.db.execute("UPDATE edits SET \(change); UPDATE edit_nodes SET settings = '{\"version\":9,\"future\":[1]}' WHERE node_id = 'sharpening'")
            let before = try rows(store), pending = store.pendingChangeCount
            var document = try store.document(for: id)
            XCTAssertTrue(document.graph.isNewer)
            XCTAssertEqual(document.graph.settings(ExposureModule.self).exposure, 0.7)
            XCTAssertFalse(document.graph.notes().filter { $0.kind == .unreadable }.isEmpty)
            document.change("exposure") { $0.update(TestGraphs.bright) }
            document.resetAll()
            document.paste(.defaults(isRaw: false))
            XCTAssertEqual(document.graph, try store.graph(for: id))
            XCTAssertFalse(document.canUndo)
            for edit in [document, EditDocument(isRaw: true)] {
                XCTAssertThrowsError(try store.save(edit, for: id)) { XCTAssert($0 is NewerEditError) }
            }
            XCTAssertEqual(try rows(store), before)
            XCTAssertEqual(store.pendingChangeCount, pending)
        }
    }

    /// A row that can't be read is left as it is while the rest of the edit changes.
    func testAnUnreadableNodeIsKept() throws {
        let store = try device("a")
        try store.db.execute("UPDATE edit_nodes SET settings = 'not json' WHERE node_id = 'sharpening'")
        let row = try store.db.query("SELECT * FROM edit_nodes WHERE node_id = 'sharpening'")
        try store.edit(id) { $0.update(TestGraphs.bright) }
        XCTAssertEqual(try store.graph(for: id).settings(ExposureModule.self).exposure, 1.5)
        XCTAssertFalse(try store.graph(for: id).isEnabled("sharpening"))
        XCTAssertEqual(try store.db.query("SELECT * FROM edit_nodes WHERE node_id = 'sharpening'"), row)
    }

    // MARK: Between devices

    /// Two devices adding a node each in the same place keep both, in the same order, and
    /// reading that writes nothing.
    func testTwoDevicesInsertingInTheSamePlace() async throws {
        nonisolated(unsafe) var time: Int64 = 1_000_000
        let stores = try ["a", "b"].map { try device($0) { time += 10; return time } }, server = InMemorySyncServer()
        for store in stores + stores { try await store.sync(with: server) }
        try stores[0].edit(id) { $0.insert(TestGraphs.node(TestGraphs.bright), as: "exposure-2") }
        try stores[1].edit(id) { $0.insert(TestGraphs.node(TestGraphs.bright), as: "exposure-1") }
        for store in stores + stores { try await store.sync(with: server) }
        let pending = stores.map(\.pendingChangeCount), before = try stores.map(rows)
        XCTAssertEqual(before[0], before[1])
        let graphs = try stores.map { try $0.graph(for: id) }
        XCTAssertEqual(graphs[0], graphs[1])
        XCTAssertEqual(graphs[0].path().filter { ["exposure", "crop"].contains(graphs[0].nodes[$0]?.tool.rawValue) }, ["exposure", "exposure-1", "exposure-2"])
        for store in stores { try store.save(try store.document(for: id), for: id) }
        XCTAssertEqual(stores.map(\.pendingChangeCount), pending)
        // The next change saves how that was settled, the same whichever device it's on.
        for store in stores { try store.edit(id) { $0.update(TestGraphs.cropped) } }
        for store in stores + stores { try await store.sync(with: server) }
        XCTAssertEqual(try stores[0].graph(for: id).links, graphs[0].links)
        XCTAssertEqual(try rows(stores[0]), try rows(stores[1]))
    }

    /// Any changes on three devices, synced in any order and in small pages: in the end they
    /// all have the same edit, no node lost, and one that a renderer can follow.
    func testAnyChangesOnThreeDevices() async throws {
        for seed in 0..<24 as Range<UInt64> {
            var random = SeededRandom(seed)
            nonisolated(unsafe) var time: Int64 = 1_000_000
            let server = InMemorySyncServer(cursorKey: "memory", pageSize: 3)
            let stores = try (0..<3).map { try device("\(seed) \($0)") { time += 10; return time } }
            // Half of them only insert and switch on, as the panel does; there no tool may
            // lose its place either.
            let rewires = seed % 2 == 1
            var added: Set<NodeID> = []
            for step in 0..<25 {
                let store = stores.randomElement(using: &random)!
                switch Int.random(in: 0..<(rewires ? 6 : 4), using: &random) {
                case 0:
                    let tool = ToolFormatTests.edited.randomElement(using: &random)!, node = NodeID("\(type(of: tool).tool)-\(step)")
                    added.insert(node)
                    try store.edit(id) { $0.insert(TestGraphs.node(tool), as: node) }
                case 1:
                    let tool = ToolFormatTests.edited.randomElement(using: &random)!
                    try store.edit(id) { $0.update(tool) }
                case 4:
                    try store.edit(id) { graph in
                        let nodes = graph.path()
                        guard let from = nodes.randomElement(using: &random), let to = (nodes + [.output]).randomElement(using: &random), from != to else { return }
                        graph.connect(from, to)
                        graph = graph.resolved().graph
                    }
                case 5:
                    var document = try store.document(for: id)
                    document.undo()
                    try store.save(document, for: id)
                    added = added.filter { node in document.graph.nodes[node] != nil || stores.contains { (try? $0.graph(for: id).nodes[node]) != nil } }
                default: try await store.sync(with: server)
                }
            }
            for store in stores.shuffled(using: &random) + stores.shuffled(using: &random) { try await store.sync(with: server) }
            let graphs = try stores.map { try $0.graph(for: id) }
            XCTAssertEqual(graphs[0], graphs[1], "seed \(seed)")
            XCTAssertEqual(graphs[0], graphs[2], "seed \(seed)")
            XCTAssertEqual(try rows(stores[0]), try rows(stores[1]), "seed \(seed)")
            XCTAssertEqual(graphs[0].resolved().graph, graphs[0], "seed \(seed)")
            if !rewires {
                XCTAssertTrue(added.isSubset(of: graphs[0].path()), "seed \(seed)")
                XCTAssertEqual(graphs[0].path().filter { !added.contains($0) }, Base.standard(1).nodes, "seed \(seed)")
            }
        }
    }
}
