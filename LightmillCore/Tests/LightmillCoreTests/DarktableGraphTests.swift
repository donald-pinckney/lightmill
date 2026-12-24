@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// darktable's edits as graphs, and back.
final class DarktableGraphTests: XCTestCase {
    typealias ID = ModuleInstanceID

    // MARK: Edits to convert

    static let toneItem = SigmoidModule.smooth.historyItem()

    /// darktable's blend params as it writes them for every module, from a real edit.
    static func blend(mode: UInt32 = 0, blendMode: UInt32 = 0x18, opacity: Float = 100) -> Data {
        var w = BlobWriter()
        w.u32(mode); w.u32(4); w.u32(blendMode); w.f32(0); w.f32(opacity)
        for word in 5..<105 { w.u32(word == 8 ? 0 : word == 9 ? 5 : word == 103 ? .max : 0) }
        return w.data
    }

    static func item(_ operation: String, _ version: Int32, _ words: [Float], enabled: Bool = true) -> HistoryItem {
        var w = BlobWriter()
        w.floats(words)
        return HistoryItem(operation: operation, moduleVersion: version, enabled: enabled, params: w.data)
    }

    static func shadhi(_ shadows: Float, _ highlights: Float, white: Float = 0, enabled: Bool = true) -> HistoryItem {
        item("shadhi", 5, [0, 100, shadows, white, highlights, 0, 50, 100, 50, 0, 0.000001, 1], enabled: enabled)
    }

    static func primaries(_ words: [Float] = [0, 0, 0, 1, 0, 1.153, 0, 1.4]) -> HistoryItem { item("primaries", 1, words) }

    static func colorin(blueMapping: Bool = false, workingSpace: Int32 = 3) -> HistoryItem {
        var p = Data(count: 1044)
        p.withUnsafeMutableBytes { b in
            b.storeBytes(of: Int32(11), toByteOffset: 0, as: Int32.self)
            b.storeBytes(of: blueMapping ? 1 : 0, toByteOffset: 524, as: Int32.self)
            b.storeBytes(of: workingSpace, toByteOffset: 528, as: Int32.self)
        }
        return HistoryItem(operation: "colorin", moduleVersion: 7, params: p, blendVersion: 14, blendParams: blend())
    }

    /// Every tool's settings changed, as darktable 5.6 writes them: at its versions, with its
    /// blend params and a preset's name.
    static let everyTool: [HistoryItem] = {
        var items: [ID: HistoryItem] = [:]
        for module in ToolFormatTests.edited {
            var item = module.historyItem()
            let version = type(of: module).sidecarVersion
            (item.moduleVersion, item.params) = (version, module.darktableBlob(version: version)!)
            (item.blendVersion, item.blendParams, item.multiName) = (14, blend(), "scene-referred default")
            items[item.instance] = item
        }
        return items.values.sorted { $0.operation < $1.operation }
    }()

    static func with(_ item: HistoryItem, _ change: (inout HistoryItem) -> Void) -> HistoryItem {
        var item = item
        change(&item)
        return item
    }

    static let histories: [(name: String, history: EditHistory)] = {
        let agx = ToneMappingConversionTests.agx(contrast: 3.5, toe: 2.1)
        let agxOff = ToneMappingConversionTests.agx(enabled: false)
        let raw = EditHistory.defaults(isRaw: true).items
        let toneOff = with(toneItem) { $0.enabled = false }
        func second(_ item: HistoryItem, _ number: Int32 = 1, name: String = "") -> HistoryItem {
            with(item) { $0.multiPriority = number; $0.multiName = name; $0.multiNameHandEdited = !name.isEmpty }
        }
        var bright = ExposureModule()
        bright.exposure = 1.3
        var local = LocalContrastModule()
        local.detail = 0.6
        let filmic = item("filmicrgb", 6, [1, 2, 3])
        let hazeRemoval = item("hazeremoval", 3, [0.2, 0.3])
        func shorter(_ item: HistoryItem, by bytes: Int, version: Int32) -> HistoryItem {
            with(item) { $0.params = Data($0.params.dropLast(bytes)); $0.moduleVersion = version }
        }
        let reversed = ModuleOrder(version: 0, iopList: PipeOrder.v50.reversed().map { "\($0),0" }.joined(separator: ","))

        var edits: [(name: String, history: EditHistory)] = []
        func add(_ name: String, _ items: [HistoryItem], _ order: ModuleOrder = .v50) {
            edits.append((name, EditHistory(items: items, order: order)))
        }
        add("nothing", [])
        add("raw defaults", raw)
        add("other defaults", EditHistory.defaults(isRaw: false).items)
        add("every tool", everyTool)
        add("every tool, reversed", everyTool, reversed)
        add("a sidecar", try! XMPSidecar(data: Data(DarktableInteropTests.darktableSidecar.utf8)).history.items)
        // Tone mapping.
        add("agx", [agx])
        add("agx outside the fit", [ToneMappingConversionTests.agx(contrast: 6, whiteEV: 4)])
        add("agx of another version", [with(agx) { $0.moduleVersion = 8 }])
        add("agx off", [agxOff])
        add("agx and sigmoid", [agx, toneItem])
        add("agx and sigmoid off", [agx, toneOff])
        add("agx off and sigmoid", [agxOff, toneItem])
        add("agx and a second sigmoid", [agx, second(toneItem)])
        add("two agx", [agx, second(ToneMappingConversionTests.agx())])
        add("two agx, the first off", [agxOff, second(agx)])
        add("a second agx", [second(agx)])
        add("no tone mapping", [bright.historyItem()])
        add("no tone mapping, local contrast", [bright.historyItem(), local.historyItem()])
        add("no tone mapping, local contrast off", [bright.historyItem(), local.historyItem(enabled: false)])
        add("no tone mapping, a module after it that's missing", [bright.historyItem(), item("vignette", 4, [1])])
        add("filmic", [filmic, local.historyItem()])
        add("filmic off", [with(filmic) { $0.enabled = false }])
        add("filmic and agx off", [filmic, agxOff])
        add("filmic and sigmoid", [filmic, toneItem])
        add("sigmoid from a newer darktable", [with(toneItem) { $0.moduleVersion = 5 }])
        // Shadows & highlights.
        add("shadhi", raw + [shadhi(50, -50)])
        add("shadhi, white point", raw + [shadhi(-30, 63, white: 4.4), local.historyItem()])
        add("shadhi and tone equalizer", raw + [shadhi(50, -50), ToolFormatTests.edited.first { $0 is ToneEqualizerModule }!.historyItem()])
        add("shadhi and agx", [agx, shadhi(20, 10)])
        add("shadhi and agx off", [agxOff, shadhi(20, 10)])
        add("shadhi off", raw + [shadhi(50, -50, enabled: false)])
        add("shadhi without tone mapping", [shadhi(50, -50)])
        add("shadhi with nothing set", raw + [shadhi(0, 0)])
        add("two shadhi", raw + [shadhi(50, -50), second(shadhi(20, 0))])
        add("shadhi of another version", raw + [with(shadhi(50, 50)) { $0.moduleVersion = 4 }])
        add("shadhi before tone mapping", raw + [shadhi(50, -50)], reversed)
        add("shadhi in a list without it", raw + [shadhi(50, -50)], ModuleOrder(version: 0, iopList: "flip,0,sharpen,0"))
        // The input profile, and rgb primaries.
        add("primaries", raw + [primaries()])
        add("primaries in rec709", raw + [primaries(), colorin()])
        add("primaries, hue and tint", raw + [primaries([0.1, 0.2, 0.3, 1.1, 0, 1, 0, 1])])
        add("primaries with nothing set", raw + [primaries([0, 0, 0, 1, 0, 1, 0, 1])])
        add("primaries of another version", raw + [with(primaries()) { $0.moduleVersion = 2 }])
        add("blue mapping", raw + [colorin(blueMapping: true)])
        add("blue mapping and primaries", raw + [colorin(blueMapping: true, workingSpace: 26), primaries()])
        add("raw stages", raw + [item("rawprepare", 2, [1, 2]), item("temperature", 4, [1, 1, 1, 0, 0]), item("highlights", 4, [0, 0, 0, 0, 1]),
                              item("demosaic", 6, [0]), item("gamma", 1, [0, 0]), item("colorout", 5, [1])])
        // Several instances, and orders.
        add("instances", raw + [second(bright.historyItem(), name: "Sky"), second(bright.historyItem(), 7), second(local.historyItem(), 2),
                             second(ColorCalibrationModule().historyItem(), -1)])
        add("only a second instance", [second(bright.historyItem()), second(toneItem)])
        add("custom order", raw, ModuleOrder(version: 0, iopList: "sigmoid,0,exposure,0"))
        add("custom order with instances", raw + [second(bright.historyItem())], ModuleOrder(version: 0, iopList: "exposure,1,flip,0,sigmoid,0,exposure,0,sharpen,0"))
        add("a list that can't be read", raw, ModuleOrder(version: 0, iopList: "exposure"))
        add("legacy order", raw, ModuleOrder(version: 1))
        add("JPEG order", raw, ModuleOrder(version: 5, iopList: ""))
        // Versions, and what can't be read.
        add("older versions", [shorter(bright.historyItem(), by: 4, version: 6), shorter(toneItem, by: 4, version: 3),
                            shorter(ColorBalanceRGBModule().historyItem(), by: 4, version: 4),
                            with(CropModule().historyItem()) { $0.moduleVersion = 2; $0.params += Data([1, 0, 0, 0]) }])
        add("unknown", raw + [hazeRemoval, second(hazeRemoval, 3), HistoryItem(operation: "futuremodule", moduleVersion: 99, params: Data(0..<77), multiName: "x")])
        add("too old", raw + [with(ToneEqualizerModule().historyItem()) { $0.moduleVersion = 1 }])
        add("too new", raw + [with(local.historyItem()) { $0.moduleVersion = 4 }])
        add("too short", [shorter(bright.historyItem(), by: 3, version: 7), shorter(toneItem, by: 56, version: 4)])
        add("too long", [with(bright.historyItem()) { $0.params += Data([1]) }])
        add("empty", (ModuleRegistry.all.map { $0.operation } + ["agx", "shadhi", "primaries", "colorin", "temperature", "highlights", ""]).map {
            HistoryItem(operation: $0, moduleVersion: 4, params: Data())
        })
        for (i, module) in (ToolFormatTests.edited + ModuleRegistry.all.map { $0.init() }).enumerated() {
            add("\(type(of: module).tool) \(i)", [module.historyItem()])
        }
        for (name, params) in [("half", blend(mode: 1, opacity: 30)), ("none", blend(mode: 1, opacity: 0)), ("more than full", blend(mode: 1, opacity: 140)),
                              ("off", blend(mode: 0, opacity: 30)), ("masked", blend(mode: 7, opacity: 70)), ("multiplied", blend(mode: 1, blendMode: 4, opacity: 50)),
                              ("not a number", blend(mode: 1, opacity: .nan)), ("damaged", Data([1, 0, 0]))] {
            // On a conversion too, where it isn't used.
            add("blended: \(name)", [bright.historyItem(), agx, shadhi(30, 0), RotatePerspectiveModule().historyItem(), local.historyItem()]
                .map { with($0) { $0.blendVersion = 14; $0.blendParams = params } })
        }
        var undone = EditHistory(items: raw + [bright.historyItem(), agx, bright.historyItem(), shadhi(10, 10)], order: .v50)
        undone.end -= 1
        edits.append(("past and undone steps", undone))
        return edits
    }()

    // MARK: Nothing lost, and the same picture

    func testEveryEditConvertsAndComesBack() {
        for (name, history) in Self.histories {
            for isRaw in [true, false] { XCTAssertEqual(ConversionCheck.problems(history, isRaw: isRaw), [], "\(name), raw: \(isRaw)") }
        }
    }

    /// Rendered from the graph's own settings, and from what it goes back to.
    func testEveryEditLooksTheSame() {
        let source = sampleImage(width: 40, height: 28)
        var context = RenderContext(exposureBias: 0.5, fileOrientation: 6, asShotIlluminant: Chromaticity.daylight(kelvin: 5500))
        context.noise = DenoiseModule.estimate(source)
        var late: Set<String> = []
        for (name, given) in Self.histories {
            for isRaw in [true, false] {
                context.sceneReferred = isRaw
                // A Denoise after other tools was wrong before (#161).
                let without = given.withoutLateDenoise(isRaw: isRaw), history = without ?? given
                if without != nil { late.insert(name) }
                let graph = EditGraph(darktable: history, isRaw: isRaw)
                let want = FrozenPipeline.render(source, history: history, context: context).image
                for image in [Pipeline.render(source, graph: graph, context: context).image,
                              FrozenPipeline.render(source, history: EditHistory(graph), context: context).image] {
                    XCTAssertEqual([image.width, image.height], [want.width, want.height], name)
                    XCTAssertTrue(zip(image.pixels, want.pixels).allSatisfy { $0.bitPattern == $1.bitPattern }, "\(name), raw: \(isRaw)")
                }
            }
        }
        XCTAssertEqual(late, ["every tool, reversed", "shadhi before tone mapping"])
    }

    func testAnyEditConvertsAndComesBack() {
        var random = SeededRandom(129)
        for trial in 0..<1000 {
            let history = Self.history(&random)
            XCTAssertEqual(ConversionCheck.problems(history, isRaw: trial % 4 != 0), [], "trial \(trial)")
        }
    }

    /// Any modules with any settings, blending and names, in any order.
    static func history(_ random: inout SeededRandom) -> EditHistory {
        func pick<T>(_ values: [T]) -> T { values.randomElement(using: &random)! }
        func chance(_ percent: Int) -> Bool { Int.random(in: 0..<100, using: &random) < percent }
        func bytes(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &random) }) }

        func item() -> HistoryItem {
            var item: HistoryItem
            switch Int.random(in: 0..<20, using: &random) {
            case 0: item = ToneMappingConversionTests.agx(contrast: .random(in: 2...5, using: &random), toe: .random(in: 1...3, using: &random))
            case 1: item = shadhi(.random(in: -100...100, using: &random), .random(in: -100...100, using: &random), white: pick([0, 0, 3, -2]))
            case 2: item = primaries((0..<8).map { _ in pick([0, 1, 1.2]) })
            case 3: item = colorin(blueMapping: chance(50), workingSpace: pick([2, 3, 4, 26]))
            case 4: item = HistoryItem(operation: pick(["rawprepare", "temperature", "highlights", "gamma"]), moduleVersion: 4, params: bytes(pick([4, 20, 24])))
            case 5: item = HistoryItem(operation: pick(["hazeremoval", "filmicrgb", "basecurve", "vignette", "atrous", "fromthefuture"]), moduleVersion: 3, params: bytes(12))
            default:
                let type = pick(ModuleRegistry.all)
                item = type.init().historyItem()
                let whole = ToolFormatTests.wholeNumbers[type.operation] ?? [:]
                for _ in 0..<Int.random(in: 0...6, using: &random) {
                    let word = Int.random(in: 0..<item.params.count / 4, using: &random)
                    let value = whole[word].map { UInt32(bitPattern: .random(in: $0, using: &random)) }
                        ?? pick([Float.random(in: -2...2, using: &random), random.float(), -0.0]).bitPattern
                    withUnsafeBytes(of: value.littleEndian) { item.params.replaceSubrange(4 * word..<4 * word + 4, with: $0) }
                }
                if chance(20), let older = try? ModuleRegistry.decode(item)?.darktableBlob(version: type.sidecarVersion) {
                    (item.moduleVersion, item.params) = (type.sidecarVersion, older)
                }
            }
            if chance(4) { item.params = item.params.dropLast(Int.random(in: 0...item.params.count, using: &random)) }
            if chance(4) { item.moduleVersion += pick([-1, 1]) }
            item.enabled = chance(80)
            item.multiPriority = pick([0, 0, 0, 0, 0, 1, 2, 9, -1])
            if chance(30) { item.multiName = pick([" ", "1", "Sky", "é/\"\\"]); item.multiNameHandEdited = chance(50) }
            if chance(70) {
                item.blendVersion = 14
                item.blendParams = pick([blend(), blend(), blend(mode: 1, opacity: .random(in: 0...100, using: &random)), blend(mode: 3, blendMode: pick([0x18, 4])), bytes(420), bytes(7)])
            }
            return item
        }
        let items = (0..<Int.random(in: 0...16, using: &random)).map { _ in item() }

        // A whole list, as darktable writes, or one that leaves some out.
        func list() -> String {
            var ids = Array(Set(PipeOrder.v50.map { ID(operation: $0) } + items.map(\.instance))).sorted { "\($0)" < "\($1)" }.shuffled(using: &random)
            if chance(50) { ids.removeLast(Int.random(in: 0..<ids.count, using: &random)) }
            return ids.map { "\($0.operation),\($0.multiPriority)" }.joined(separator: ",")
        }
        let order = chance(60) ? ModuleOrder.v50 : ModuleOrder(version: pick([0, 0, 0, 2, 5]), iopList: chance(80) ? list() : nil)
        return EditHistory(items: items, end: chance(20) ? Int.random(in: 0...items.count, using: &random) : nil, order: order)
    }

    /// A setting that isn't a number can't be stored: the item is kept, skipped and noted.
    func testSettingsThatArentNumbersAreKept() throws {
        var items = Self.everyTool
        items += [ToneMappingConversionTests.agx(), Self.shadhi(10, 10), Self.primaries()]
        for item in items {
            let whole = ToolFormatTests.wholeNumbers[item.operation] ?? [:]
            for word in 0..<item.params.count / 4 where whole[word] == nil && !(item.operation == "agx" && [16, 19, 20, 35].contains(word)) {
                for value in [Float.nan, .infinity, -.infinity] {
                    let broken = Self.with(item) { item in
                        withUnsafeBytes(of: value.bitPattern.littleEndian) { item.params.replaceSubrange(4 * word..<4 * word + 4, with: $0) }
                    }
                    let history = EditHistory(items: [broken])
                    let graph = EditGraph(darktable: history, isRaw: true)
                    let stored = try JSONDecoder().decode(EditGraph.self, from: graph.json())
                    XCTAssertEqual(stored, graph)
                    XCTAssertEqual(EditHistory(stored), history, "\(item.operation) word \(word)")
                }
            }
        }
        var dark = ExposureModule()
        dark.exposure = .nan
        let graph = EditGraph(darktable: EditHistory(items: [dark.historyItem(), Self.toneItem]), isRaw: true)
        XCTAssertEqual(Pipeline.plan(graph).steps.map(\.instance.operation), ["sigmoid"])
        XCTAssertEqual(graph.notes(), [RenderNote(instance: ID(operation: "exposure"), kind: .unreadable, detail: "exposure settings are damaged: exposure isn't a number")])
    }

    // MARK: What the graph has

    func graph(_ items: [HistoryItem], order: ModuleOrder = .v50, isRaw: Bool = true) -> EditGraph {
        EditGraph(darktable: EditHistory(items: items, order: order), isRaw: isRaw)
    }

    func testAnEditMadeInLightmillHasNothingOfDarktables() {
        var context = RenderContext(asShotIlluminant: Chromaticity.daylight(kelvin: 5500))
        context.camera = ToolFormatTests.photo
        for isRaw in [true, false] {
            var history = EditHistory.defaults(isRaw: isRaw)
            func check(_ what: String) {
                let graph = EditGraph(darktable: history, isRaw: isRaw)
                XCTAssertNil(graph.imported, what)
                XCTAssertEqual(graph.base, .standard(1), what)
                XCTAssertEqual(graph.nodes.filter { $0.value.imported != nil }.map(\.key), [], what)
                XCTAssert(graph.added.isEmpty && graph.removed.isEmpty, what)
            }
            check("defaults")
            var edit = EditGraph(darktable: history, isRaw: isRaw)
            // darktable has no module for Highlights & Shadows.
            for control in EditControls.all where control.tool != .highlightsShadows {
                for step in 0...20 {
                    let range = control.range
                    control.set(range.lowerBound + (range.upperBound - range.lowerBound) * Float(step) / 20, in: &edit, context: context)
                    history = EditHistory(edit)
                    check("\(control.id) \(step)")
                }
            }
            for module in ToolFormatTests.edited where !(module is SigmoidModule) { history.update(module); check("\(module)") }
            history.update(FlipModule().rotatedClockwise(fileOrientation: 6)); check("turned")
            history.setEnabled(false, for: ID(operation: "exposure")); check("off")
        }
    }

    func testAgXIsToneMapping() throws {
        let agx = ToneMappingConversionTests.agx(contrast: 3.5)
        let graph = graph([agx])
        XCTAssertEqual(graph.base, .standard(1))
        XCTAssertEqual(Set(graph.nodes.keys), ["tone_mapping"])
        let node = try XCTUnwrap(graph.nodes["tone_mapping"])
        XCTAssertEqual(node.settings, ToneMappingConversion.sigmoid(fromAgX: agx).module.settings)
        XCTAssertEqual(node.imported, DarktableItem(agx, converted: node.settings))
        // Off in darktable: Tone Mapping, off.
        XCTAssertEqual(self.graph([ToneMappingConversionTests.agx(enabled: false)]).nodes["tone_mapping"]?.enabled, false)
    }

    func testWhereNodesGo() {
        let raw = EditHistory.defaults(isRaw: true).items, exposure = raw.first { $0.operation == "exposure" }!
        let standard = Base.standard(1).nodes
        func path(_ items: [HistoryItem], _ order: ModuleOrder = .v50) -> [NodeID] {
            let graph = graph(items, order: order)
            XCTAssert(graph.added.isEmpty && graph.removed.isEmpty, "an import adds no links of its own")
            return graph.path()
        }
        func inserting(_ id: NodeID, before other: NodeID) -> [NodeID] {
            var path = standard
            path.insert(id, at: path.firstIndex(of: other)!)
            return path
        }
        XCTAssertEqual(path(raw), standard)
        XCTAssertEqual(path(raw + [Self.shadhi(50, 0)]), inserting("tone_equalizer#shadhi", before: "tone_mapping"))
        XCTAssertEqual(path(raw + [Self.primaries()]), inserting("color_calibration#primaries", before: "sharpening"))
        XCTAssertEqual(path(raw + [Self.colorin(blueMapping: true)]), ["color_calibration#colorin"] + standard)
        XCTAssertEqual(path(raw + [Self.item("hazeremoval", 3, [1])]), inserting("darktable.hazeremoval", before: "rotate_perspective"))
        XCTAssertEqual(path(raw + [Self.with(exposure) { $0.multiPriority = 2 }]), inserting("exposure#2", before: "highlights_shadows"))
        // The default tone mapping goes in its place, or after what's rendered.
        XCTAssertEqual(path([exposure]), standard)
        XCTAssertEqual(path([LocalContrastModule().historyItem()]), standard.dropLast(2) + ["local_contrast", "tone_mapping"])
        // Tools the edit doesn't use are where they'd go today if they were turned on.
        XCTAssertEqual(path(raw, ModuleOrder(version: 0, iopList: "sigmoid,0,exposure,0")),
                       ["denoise", "lens_correction", "rotate_perspective", "orientation", "tone_mapping", "exposure", "highlights_shadows",
                        "tone_equalizer", "crop", "color_calibration", "sharpening", "color_mixer", "color_grading", "local_contrast"])
    }

    /// Two nodes added later, by the rule, end up where they would in a standard edit.
    func testAddingToAnImport() {
        var graph = graph(EditHistory.defaults(isRaw: true).items + [Self.shadhi(50, 0), Self.item("hazeremoval", 3, [1]), Self.colorin(blueMapping: true)])
        for tool in [ToolID.colorCalibration, .crop, .lensCorrection] {
            let id = NodeID("\(tool)-x")
            graph.insert(testNode(Base.priority(of: tool)!, tool: tool), as: id)
            let path = graph.path(), at = path.firstIndex(of: id)!
            XCTAssertEqual(path[at - 1], NodeID(tool))
        }
    }

    func testBlending() {
        let exposure = Self.with(ExposureModule().historyItem()) { $0.blendParams = Self.blend(mode: 1, opacity: 30) }
        XCTAssertEqual(graph([exposure]).nodes["exposure"]?.opacity, 0.3)
        XCTAssertEqual(graph([Self.with(exposure) { $0.blendParams = Self.blend(opacity: 30) }]).nodes["exposure"]?.opacity, 1)
    }

    func testOnlyANameThePersonGaveIsKept() {
        func name(_ name: String, handEdited: Bool) -> String? {
            graph([Self.with(ExposureModule().historyItem()) { $0.multiName = name; $0.multiNameHandEdited = handEdited }]).nodes["exposure"]?.name
        }
        XCTAssertEqual(name("Sky", handEdited: true), "Sky")
        XCTAssertNil(name("scene-referred default", handEdited: false))
        XCTAssertNil(name("", handEdited: true))
    }

    /// The stored bytes, the same on macOS and Linux. If this fails, an edit imported now
    /// isn't the same as one imported before, and two devices upgrading one library can
    /// disagree: `convertModulesToGraphs` needs its own copy of the old code then, once a
    /// release has that upgrade (alpha 4 does not).
    func testConvertedEditsArePinned() throws {
        let pinned = ["raw defaults", "other defaults", "every tool", "agx", "agx and sigmoid off", "no tone mapping, local contrast", "shadhi, white point",
                      "blue mapping and primaries", "instances", "custom order with instances", "unknown", "too short", "blended: masked"]
        let edits = Dictionary(uniqueKeysWithValues: Self.histories.map { ($0.name, $0.history) })
        let lines = try pinned.map { "\"\($0)\": " + String(decoding: try EditGraph(darktable: XCTUnwrap(edits[$0]), isRaw: true).json(), as: UTF8.self) }
        let now = "{\n" + lines.joined(separator: ",\n") + "\n}\n"
        try XCTAssertPinned(now, "darktable-graphs.json")
    }

    // MARK: Changed here, and written back

    /// One setting changed in each tool: only that module's item changes, and it keeps what
    /// only darktable uses.
    func testOneChangeWritesOneItem() throws {
        let items = Self.everyTool.map { item in Self.with(item) { $0.blendParams = Self.blend(mode: 3, opacity: 40) } } + [Self.item("hazeremoval", 3, [1]), Self.colorin()]
        let history = EditHistory(items: items)
        let before = graph(items)
        for tool in Base.standardTools {
            // One that isn't a darktable module has no item.
            guard let type = ModuleRegistry.type(for: tool) else { XCTAssertEqual(tool, .highlightsShadows); continue }
            let id = NodeID(tool)
            for (name, value) in try XCTUnwrap(before.nodes[id]).settings.values {
                guard case .number(let old) = value else { continue }
                var graph = before
                let new = name == "mask_passes" ? .number(3) : SettingValue(Float(old == 0.25 ? 0.75 : 0.25))
                graph.nodes[id]!.settings.values[name] = new
                let (back, notes) = graph.forDarktable()
                XCTAssertEqual(notes, [], "\(tool) \(name)")
                XCTAssertEqual(back.order, history.order)
                XCTAssertEqual(back.pipe.map(\.instance), history.pipe.map(\.instance))
                for (was, now) in zip(history.pipe, back.pipe) where was != now {
                    XCTAssertEqual(now.operation, type.operation, "\(tool) \(name)")
                    XCTAssertEqual(now.moduleVersion, type.version)
                    XCTAssertEqual(now.blendParams, was.blendParams)
                    XCTAssertEqual(now.multiName, was.multiName)
                    XCTAssertEqual(try ModuleRegistry.decode(now)?.settings, graph.nodes[id]!.settings, "\(tool) \(name)")
                }
                XCTAssertNotEqual(back.pipe, history.pipe, "\(tool) \(name)")
            }
        }
    }

    func testAChangeKeepsWhatOnlyDarktableUses() throws {
        var local = LocalContrastModule()
        local.highlights = 0.8
        var mixer = ColorEqualizerModule()
        mixer.useFilter = true; mixer.contrast = 0.3
        var turned = RotatePerspectiveModule()
        turned.guides[5] = 9; turned.cropMode = 1
        var light = ColorCalibrationModule()
        light.illuminant = ColorCalibrationModule.Illuminant.led.rawValue; light.gamut = 2
        var graph = graph([local, mixer, turned, light].map { ($0 as! any DarktableModule).historyItem() } + [Self.toneItem])
        let notes = graph.notes()
        graph.nodes["local_contrast"]!.settings.values["detail"] = .number(0.9)
        graph.nodes["color_mixer"]!.settings.values[setting: "red.saturation"] = .number(1.5)
        graph.nodes["rotate_perspective"]!.settings.values["rotation"] = .number(2)
        graph.nodes["color_calibration"]!.settings.values[setting: "mix.red.red"] = .number(1.1)
        local.detail = 0.9; mixer.saturation[0] = 1.5; turned.rotation = 2; light.red[0] = 1.1
        let back = EditHistory(graph)
        XCTAssertEqual(back.settings(LocalContrastModule.self), local)
        XCTAssertEqual(back.settings(ColorEqualizerModule.self), mixer)
        XCTAssertEqual(back.settings(RotatePerspectiveModule.self), turned)
        XCTAssertEqual(back.settings(ColorCalibrationModule.self), light)
        XCTAssertEqual(graph.notes(), Pipeline.plan(EditGraph(darktable: back, isRaw: true)).notes)
        XCTAssertTrue(notes.contains { $0.instance.operation == "bilat" } && graph.notes().contains { $0.instance.operation == "bilat" })
        // What darktable has another way of doing is written so that it reads back.
        var manual = LensModule()
        manual.method = 2
        var other = self.graph([manual.historyItem()], isRaw: false)
        other.nodes["lens_correction"]!.settings.values["distortion"] = .bool(true)
        XCTAssertEqual(EditHistory(other).settings(LensModule.self)?.settings, other.nodes["lens_correction"]!.settings)
    }

    func testChangingToneMappingInAnAgXEdit() throws {
        let agx = Self.with(ToneMappingConversionTests.agx()) { $0.blendParams = Self.blend(mode: 1, opacity: 50) }
        var graph = graph([agx, ExposureModule().historyItem()])
        graph.nodes["tone_mapping"]!.settings.values["contrast"] = .number(2.5)
        let back = EditHistory(graph)
        XCTAssertEqual(Set(back.items.map(\.operation)), ["exposure", "sigmoid", "agx"])
        XCTAssertEqual(back.settings(SigmoidModule.self)?.contrast, 2.5)
        XCTAssertEqual(back.current(ID(operation: "sigmoid"))?.blendParams, Data(), "AgX's blending was never used here")
        XCTAssertEqual(back.current(ID(operation: "agx")), Self.with(agx) { $0.enabled = false })
        XCTAssertEqual(back.forDarktableRelease().items.filter { $0.operation == "agx" }.count, 1)
        XCTAssertEqual(graph.notes(), [])
        // Turned off, it's only AgX that's off, and on again it's as it was.
        graph = self.graph([agx])
        graph.nodes["tone_mapping"]!.enabled = false
        XCTAssertEqual(EditHistory(graph).items, [Self.with(agx) { $0.enabled = false }])
        graph.nodes["tone_mapping"]!.enabled = true
        XCTAssertEqual(EditHistory(graph).items, [agx])
    }

    /// The default tone mapping is written once it's changed, and then what it stood in for
    /// is off.
    func testChangingADefaultToneMapping() {
        let filmic = Self.item("filmicrgb", 6, [1])
        var graph = graph([filmic])
        XCTAssertEqual(EditHistory(graph).items, [filmic])
        graph.nodes["tone_mapping"]!.settings.values["contrast"] = .number(2)
        XCTAssertEqual(EditHistory(graph).items.map { "\($0.operation) \($0.enabled)" }, ["filmicrgb false", "sigmoid true"])
        graph = self.graph([ExposureModule().historyItem()])
        graph.nodes["tone_mapping"]!.enabled = false
        let back = EditHistory(graph)
        XCTAssertEqual(back.current(ID(operation: "sigmoid"))?.enabled, false)
        XCTAssertEqual(Pipeline.plan(EditGraph(darktable: back, isRaw: true)).steps.map(\.instance.operation), ["exposure"], "off stays off")
    }

    /// Conversions are compared with what they were at import, not worked out again.
    func testAConversionStaysAsImported() {
        let shadhi = Self.shadhi(50, -50), agx = ToneMappingConversionTests.agx()
        var graph = graph([agx, shadhi])
        graph.nodes["tone_mapping"]!.settings.values["contrast"] = .number(2)
        XCTAssertEqual(EditHistory(graph).current(ID(operation: "shadhi")), shadhi, "though its fit would now be another")
        // Imported when the fit was another one.
        graph = self.graph([agx])
        graph.nodes["tone_mapping"]!.settings.values["contrast"] = .number(1.45)
        graph.nodes["tone_mapping"]!.imported!.converted = graph.nodes["tone_mapping"]!.settings
        XCTAssertEqual(EditHistory(graph).items, [agx])
    }

    func testChangingConvertedTools() throws {
        let shadhi = Self.shadhi(50, -50)
        var graph = graph(EditHistory.defaults(isRaw: true).items + [shadhi, Self.primaries(), Self.colorin(blueMapping: true)])
        for id in ["tone_equalizer#shadhi", "color_calibration#primaries", "color_calibration#colorin"] as [NodeID] {
            var changed = graph
            changed.nodes[id]!.settings.values[id == "tone_equalizer#shadhi" ? "mask_smoothing" : "adaptation"] = id == "tone_equalizer#shadhi" ? .number(7) : .text("xyz")
            // Rendered as a tool of its own in the same place, with the original off.
            let back = EditHistory(changed)
            let again = EditGraph(darktable: back, isRaw: true)
            let steps = Pipeline.plan(changed).steps, stepsAgain = Pipeline.plan(again).steps
            XCTAssertEqual(steps.count, stepsAgain.count)
            for (a, b) in zip(steps, stepsAgain) { XCTAssertEqual(AnyHashable(a.module), AnyHashable(b.module), "\(id): \(a.instance), \(b.instance)") }
            XCTAssertEqual(back.order.version, id == "color_calibration#primaries" ? 4 : 0)
        }
        graph.nodes["color_calibration#colorin"]!.enabled = false
        let back = EditHistory(graph)
        XCTAssertEqual(back.items.filter { $0.operation == "channelmixerrgb" }.count, 1)
        XCTAssertEqual(back.current(ID(operation: "colorin")), Self.colorin(blueMapping: false))
    }

    func testOpacityAndNamesAreWritten() {
        let exposure = Self.with(ExposureModule().historyItem()) { $0.blendParams = Self.blend(blendMode: 4) }
        var graph = graph([exposure, Self.toneItem])
        for percent in 0...100 {
            let opacity = Float(percent) / 100
            graph.nodes["exposure"]!.opacity = opacity
            let (back, notes) = graph.forDarktable()
            XCTAssertEqual(notes, [])
            XCTAssertEqual(EditGraph(darktable: back, isRaw: true).nodes["exposure"]?.opacity, opacity)
            XCTAssertEqual(back.items[0].blendParams.dropFirst(20), exposure.blendParams.dropFirst(20))
            XCTAssertEqual(back.items[0].params, exposure.params)
            XCTAssertEqual(EditGraph(darktable: back, isRaw: true).notes(), [], "a blend mode that was off isn't turned on")
        }
        graph.nodes["exposure"]!.name = "Sky"
        XCTAssertEqual(EditHistory(graph).items[0].multiName, "Sky")
        XCTAssertEqual(EditHistory(graph).items[0].multiNameHandEdited, true)
    }

    func testAnyOrderIsWritten() {
        var random = SeededRandom(130)
        for _ in 0..<50 {
            var graph = graph(Self.everyTool + [Self.colorin()])
            graph.insert(Node(tool: .exposure, priority: 5, settings: ExposureModule().settings), as: "exposure-x")
            graph.rewire(graph.path().shuffled(using: &random))
            let (back, notes) = graph.forDarktable()
            XCTAssertEqual(notes, [])
            XCTAssertEqual(Pipeline.plan(EditGraph(darktable: back, isRaw: true)).steps.map(\.instance), Pipeline.plan(graph).steps.map(\.instance))
            // It names every module, as darktable's lists do.
            XCTAssertTrue(Set(back.order.instances ?? []).isSuperset(of: PipeOrder.v50.map { ID(operation: $0) }))
        }
    }

    func testWhatDarktableCantHoldIsNoted() {
        var graph = graph([ExposureModule().historyItem(), Self.toneItem, Self.with(CropModule().historyItem()) { $0.moduleVersion = 9 }])
        XCTAssertEqual(graph.forDarktable().notes, [])
        func noted(_ change: (inout EditGraph) -> Void) -> [String] {
            var graph = graph
            change(&graph)
            return graph.forDarktable().notes.map(\.description)
        }
        XCTAssertEqual(noted { $0.nodes["exposure"]!.opacity = 0.5 }, ["exposure: its opacity isn't written for darktable, where it applies fully"])
        XCTAssertEqual(noted { $0.insert(testNode(3, tool: ToolID(rawValue: "glow")), as: "glow-1") },
                       ["glow #1: this version of Lightmill can't write glow for darktable; left out"])
        XCTAssertEqual(noted { $0.nodes["x"] = $0.nodes["exposure"] }, ["exposure: it isn't connected to the finished photo; left out for darktable"])
        XCTAssertEqual(noted { $0.nodes["crop"] = Node(tool: .crop, priority: 7, settings: CropModule().settings) },
                       ["crop: replaces settings from darktable that Lightmill can't read"])
        XCTAssertEqual(noted {
            var lens = LensModule()
            lens.lens = String(repeating: "x", count: 200)
            $0.nodes["lens_correction"] = Node(tool: .lensCorrection, priority: 2, settings: lens.settings)
        }, ["lens: darktable can't hold some of its settings"])
        // Without its mask a tool would change the whole photo, so it's written off.
        for (items, id, operation) in [([ExposureModule().historyItem()], "exposure", "exposure"), ([ToneMappingConversionTests.agx()], "tone_mapping", "agx")] as [([HistoryItem], NodeID, String)] {
            var masked = self.graph(items)
            masked.connect("sky", id, Link.mask)
            let (back, notes) = masked.forDarktable()
            XCTAssertEqual(back.current(ID(operation: operation))?.enabled, false)
            XCTAssertEqual(notes.map(\.detail), ["its mask isn't written for darktable, so it's switched off there"])
        }
        // A tool that's off, or deleted, is written off.
        graph.delete("exposure")
        XCTAssertEqual(EditHistory(graph).current(ID(operation: "exposure"))?.enabled, false)
    }
}
