import XCTest
@testable import LightmillCore

/// Compares an upgraded library's edits with what they were: version 2's tables are still
/// in it, unchanged. `testACopiedLibrary` does it for a whole library
/// (`tools/check-upgrade.sh`), without saying anything about its photos.
enum UpgradeCheck {
    /// What isn't as it was in version 2, for one photo; empty if everything is.
    ///
    /// - Parameter proxy: a picture of the photo; without one, a made-up picture is used.
    static func problems(_ photoID: String, in store: LightmillStore, proxy: Proxy? = nil) throws -> [String] {
        guard let old = try store.version2Edit(photoID), !old.isDeleted else { return try store.hasEdit(photoID) ? ["an edit that wasn't there"] : [] }
        var problems: [String] = []
        let graph = try store.graph(for: photoID)

        // The picture, as alpha 4 worked it out from the modules and as it's worked out now.
        var context = proxy?.renderContext ?? {
            var context = RenderContext(exposureBias: 0.5, fileOrientation: 6, asShotIlluminant: Chromaticity.daylight(kelvin: 5500))
            context.sceneReferred = old.isRaw
            return context
        }()
        // Small, so that a thousand photos take a minute or two.
        let picture = proxy?.image.resampled(maxEdge: 200) ?? sampleImage(width: 80, height: 56)
        if let proxy { context.scale *= Float(picture.width) / Float(proxy.image.width) }
        // Alpha 4 didn't know gray photos, and what it did to them wasn't quite nothing: up to
        // 3e-7 (#134 changed that). Both render them as color here, to compare only the edits.
        context.isGray = false
        context.noise = context.noise ?? DenoiseModule.estimate(picture, scale: context.scale)
        // A Denoise after other tools was wrong then (#161), so it's left out of both.
        let without = old.edit.withoutLateDenoise(isRaw: old.isRaw)
        let before = FrozenPipeline.render(picture, history: without ?? old.edit, context: context).image
        var compared = graph
        if without != nil { for (id, node) in graph.nodes where node.tool == .denoise { compared.nodes[id]!.enabled = false } }
        let now = Pipeline.render(picture, graph: compared, context: context).image
        if before.width != now.width || before.height != now.height || !zip(before.pixels, now.pixels).allSatisfy({ $0.bitPattern == $1.bitPattern }) {
            problems.append("the picture differs")
        }

        // The sidecar for darktable: each module as it was, byte for byte, in the same order.
        let sidecar = try XMPSidecar(data: DarktableTransfer.sidecar(for: photoID, in: store).data).history, was = old.edit.forDarktableRelease()
        if sidecar.pipe != was.pipe { problems.append("the sidecar's modules differ") }
        if sidecar.order != was.order { problems.append("the sidecar's module order differs") }

        // Undo and redo go through the same edits.
        if let data = try store.db.query("SELECT history FROM local_history WHERE photo_id = ?", [.text(photoID)]).first?["history"]?.data {
            let steps = try JSONDecoder().decode(EditHistory.self, from: data), document = try store.document(for: photoID)
            func edits(_ ends: some Sequence<Int>) -> [EditGraph] {
                var edits: [EditGraph] = []
                for end in ends {
                    let edit = EditGraph(darktable: EditHistory(items: steps.items, end: end, order: steps.order), isRaw: old.isRaw)
                    if edit != edits.last { edits.append(edit) }
                }
                return edits
            }
            var back = document, forward = document, undone = [document.graph], redone = [document.graph]
            while back.canUndo { back.undo(); undone.append(back.graph) }
            while forward.canRedo { forward.redo(); redone.append(forward.graph) }
            // Undo stops at the photo's start, which older versions took apart.
            let start = EditHistory.defaults(isRaw: old.isRaw).byInstance
            let first = steps.end >= start.count && EditHistory(items: Array(steps.items.prefix(start.count))).byInstance == start ? start.count : 0
            if undone != edits((first...steps.end).reversed()) { problems.append("undo differs") }
            if redone != edits(steps.end...steps.items.count) { problems.append("redo differs") }
        }
        return problems
    }
}

final class UpgradeCheckTests: XCTestCase {
    /// `tools/check-upgrade.sh` runs this, on a copy of a library.
    func testACopiedLibrary() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["LIGHTMILL_CHECK_UPGRADE"] else { throw XCTSkip("Only tools/check-upgrade.sh runs this") }
        for part in ["/Library/Containers/", "/Application Support/"] where URL(fileURLWithPath: path).resolvingSymlinksInPath().path.contains(part) {
            return XCTFail("This upgrades the library it's given. Copy it somewhere else first.")
        }
        func size(_ path: String) throws -> String {
            String(format: "%.1f MB", Double(try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int ?? 0) / 1e6)
        }
        let from = try SQLiteDatabase(path: path, readOnly: true).userVersion(), before = try size(path)
        var start = Date()
        let store = try LightmillStore(path: path, device: "check")
        print(String(format: "CHECK: upgraded from version %d to %d in %.2f s, \(before) before and \(try size(path)) after", from, try store.db.userVersion(), -start.timeIntervalSinceNow))
        let copy = LightmillStore.copyPath(of: path, version: from)
        if FileManager.default.fileExists(atPath: copy) { print("CHECK: the copy from before is \(try size(copy))") }

        start = Date()
        var found: [String: Int] = [:], pictures = 0, tools = 0, failed = 0
        let ids = try store.db.query("SELECT id FROM photos WHERE deleted = 0 ORDER BY id").compactMap { $0["id"]?.string }
        for id in ids {
            let proxy = environment["LIGHTMILL_CHECK_PROXIES"].flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0).appendingPathComponent(id + ".scpx")) }
                .flatMap { try? ProxyCodec.decode($0) }
            if proxy != nil { pictures += 1 }
            tools += (try? store.graph(for: id).nodes.count) ?? 0
            let problems = (try? UpgradeCheck.problems(id, in: store, proxy: proxy)) ?? ["it can't be read"]
            for problem in problems { found[problem, default: 0] += 1 }
            if !problems.isEmpty { failed += 1 }
        }
        print(String(format: "CHECK: compared \(ids.count) edits (\(tools) tools), \(pictures) on the photo itself and the rest on a made-up picture, in %.0f s", -start.timeIntervalSinceNow))
        for (problem, count) in found.sorted(by: { $0.key < $1.key }) { print("CHECK: \(problem): \(count) edits") }
        print("CHECK: \(failed) of \(ids.count) edits differ")
        XCTAssertEqual(failed, 0)
    }
}
