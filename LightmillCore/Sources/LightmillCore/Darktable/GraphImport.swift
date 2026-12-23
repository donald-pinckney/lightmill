import Foundation

// A darktable edit becomes a graph once, when it's imported. darktable's own data stays with
// the nodes that need it (`DarktableItem`), so that `EditGraph.forDarktable` gives back what
// was read.

extension EditGraph {
    /// A darktable edit as one of Lightmill's: each module that's a tool here with its
    /// settings, what's rendered as another tool as that tool, and the rest kept.
    ///
    /// The same edit gives the same graph on every device.
    ///
    /// - Parameter isRaw: whether the photo is a raw, which gets the default tone mapping if
    ///   the edit has none. One developed elsewhere is left without, as darktable does.
    public init(darktable history: EditHistory, isRaw: Bool) {
        let pipe = history.pipe, on = pipe.filter(\.enabled)
        let items = Dictionary(uniqueKeysWithValues: pipe.map { ($0.instance, $0) })
        let workingSpace = Pipeline.darktableWorkingSpace(on)
        var nodes: [NodeID: Node] = [:], path: [NodeID] = []

        // Another tone mapper (AgX) is the edit's Tone Mapping, unless there's a sigmoid item:
        // that takes over, on or off.
        var agx: (instance: ModuleInstanceID, node: Node)?
        let hasSigmoid = items[ModuleInstanceID(operation: SigmoidModule.operation)] != nil
        if !hasSigmoid, let item = (on + pipe).first(where: { ToneMappingConversion.converted.contains($0.operation) }),
           let node = Self.node(converting: item, toneMapping: nil, workingSpace: workingSpace) {
            agx = (item.instance, node)
        }

        let standard = Base.standardTools.compactMap { ModuleRegistry.type(for: $0).map { ModuleInstanceID(operation: $0.operation) } }
        for instance in PipeOrder.sorted(Array(Set(items.keys).union(standard)), by: history.order) {
            let operation = instance.operation, number = instance.multiPriority == 0 ? "" : "#\(instance.multiPriority)"
            let type = ModuleRegistry.type(for: operation)
            if instance == agx?.instance {
                nodes[NodeID(.toneMapping)] = agx?.node
                path.append(NodeID(.toneMapping))
                continue
            }
            // A standard tool the edit doesn't use (or can't be read) is there, off.
            let isStandard = type != nil && number.isEmpty && !(operation == SigmoidModule.operation && agx != nil)
            guard let item = items[instance] else {
                if isStandard { path.append(NodeID(type!.tool)) }
                continue
            }
            if ModuleRegistry.handledByDecoder.contains(operation) { continue }

            if let type, let node = Self.node(reading: item) {
                let id = NodeID(importing: instance)
                nodes[id] = node
                path.append(id)
                continue
            }
            // Shadows & highlights is Tone Equalizer's job, before tone mapping (where
            // darktable runs it after, on display values).
            let before = operation == ShadowsHighlightsConversion.operation
                ? path.lastIndex { nodes[$0]?.tool == .toneMapping && nodes[$0]?.isOn == true } : nil
            let toneMapping = before.flatMap { try? SigmoidModule(settings: nodes[path[$0]]!.settings) }
            if !hasSigmoid || !ToneMappingConversion.converted.contains(operation),
               let node = Self.node(converting: item, toneMapping: toneMapping, workingSpace: workingSpace) {
                let id = NodeID("\(node.tool)#\(operation)\(number)")
                nodes[id] = node
                path.insert(id, at: before ?? path.endIndex)
                continue
            }
            if isStandard { path.append(NodeID(type!.tool)) }
            let id = NodeID("\(ToolID(darktable: operation))\(number)")
            nodes[id] = Node(tool: ToolID(darktable: operation), priority: Base.priority(besideDarktables: operation),
                             settings: ToolSettings(version: 1), enabled: item.enabled, name: item.givenName, imported: DarktableItem(item))
            path.append(id)
        }

        if let colorin = on.last(where: { $0.operation == "colorin" }), Pipeline.colorinBlueMapping(colorin) {
            // darktable's input profile has a "blue mapping" option (on in 19 of the user's
            // 1,002 edits, with a linear Rec.709 working space; the working space alone changes
            // nothing measurable). Measured with darktable-cli, raw stages and the input
            // profile only, linear Rec.2020 out: turning it on is an exact linear map of the
            // whole photo (fits a 3×3 matrix to 0.002 %) that depends on the photo's as-shot
            // white balance: grey × (0.81, 0.92, 1.25) on a shot whose camera balance was
            // (1.59, 1, 1.82), × (0.74, 0.86, 1.44) on one at (1.48, 1, 2.02). That is darktable
            // keeping the camera's as-shot balance on top of its reference balance. Lightmill
            // does the same by balancing to the as-shot light first; on the edit that showed it,
            // b* went from 13.3 off to 0.1.
            var balance = ColorCalibrationModule()
            balance.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
            nodes[.blueMapping] = Node(tool: .colorCalibration, priority: 0, settings: balance.settings,
                                       imported: DarktableItem(nil, converted: balance.settings))
            path.insert(.blueMapping, at: 0)
        }

        // A raw edit with no tone mapping at all (some darktable edits) gets the default so
        // it's viewable. One that has tone mapping switched off is left without.
        let hasToneMapping = nodes.values.contains { $0.tool == .toneMapping && $0.isOn }
        let choseNone = pipe.contains { !$0.enabled && ModuleRegistry.displayTransforms.contains($0.operation) }
        if isRaw, !hasToneMapping, !choseNone {
            let id = NodeID(.toneMapping), settings = SigmoidModule.smooth.settings
            nodes[id] = Node(tool: .toneMapping, priority: Base.priority(of: .toneMapping)!, settings: settings,
                             imported: DarktableItem(nil, converted: settings))
            // In its standard place, or last if something after that would change the picture.
            let place = path.firstIndex(of: id)!
            if path[place...].dropFirst().contains(where: { nodes[$0].map { $0.isOn && !$0.tool.isDarktables } ?? false }) {
                path.remove(at: place)
                path.append(id)
            }
        }

        // The tools that aren't darktable modules are there too, off, where the rule puts them.
        for id in Base.standardTools.filter({ ModuleRegistry.type(for: $0) == nil }).map({ NodeID($0) }) {
            let before = path.lastIndex { Self.place($0, in: nodes) < Self.place(id, in: nodes) }
            path.insert(id, at: before.map { $0 + 1 } ?? 0)
        }

        let raw = pipe.filter { ModuleRegistry.handledByDecoder.contains($0.operation) }
        let standardBase = Base.standard(Base.currentStandard)
        self.init(base: path == standardBase.nodes ? standardBase : .list(path), nodes: nodes,
                  imported: raw.isEmpty && history.order == .v50 ? nil : DarktableEdit(order: history.order, items: raw))
    }

    /// A module that's a tool here, with its settings. Nil if they can't be read, or have a
    /// number that isn't one, which can't be stored.
    private static func node(reading item: HistoryItem) -> Node? {
        read.value(for: item) { read(item) }
    }
    /// A slider changes one item, and the others needn't be read again for each frame.
    private static let read = Recent<HistoryItem, Node?>(limit: 40)

    private static func read(_ item: HistoryItem) -> Node? {
        guard let module = try? ModuleRegistry.decode(item) else { return nil }
        let tool = type(of: module).tool, settings = module.settings
        guard let rebuilt = try? type(of: module).init(settings: settings) else { return nil }
        var node = Node(tool: tool, priority: Base.priority(of: tool)!, settings: settings, opacity: item.uniformOpacity,
                        enabled: item.enabled, name: item.givenName)
        // Whether the settings are enough is tried out, not known for each tool.
        if rebuilt.historyItem(for: node, multiPriority: item.multiPriority) != item { node.imported = DarktableItem(item) }
        return node
    }

    /// A module that's rendered as another tool, as that tool. Nil if it isn't, or if there's
    /// nothing to convert.
    private static func node(converting item: HistoryItem, toneMapping: SigmoidModule?, workingSpace: RGBSpace) -> Node? {
        guard let module = try? conversion(of: item, toneMapping: toneMapping, workingSpace: workingSpace)?.module.rebuilt() else { return nil }
        let tool = type(of: module).tool
        // Shadows & highlights is put right before tone mapping, not in its tool's place.
        let priority = item.operation == ShadowsHighlightsConversion.operation
            ? Base.priority(of: .toneMapping)! - 0.5 : Base.priority(of: tool)!
        return Node(tool: tool, priority: priority, settings: module.settings, enabled: item.enabled, name: item.givenName,
                    imported: DarktableItem(item, converted: module.settings))
    }

    static func conversion(of item: HistoryItem, toneMapping: SigmoidModule?,
                           workingSpace: RGBSpace) -> (module: any DarktableModule, detail: String)? {
        if let made = ToneMappingConversion.convert(item) { return (made.module, made.detail) }
        if let toneMapping, let made = ShadowsHighlightsConversion.convert(item, toneMapping: toneMapping) { return (made.module, made.detail) }
        if let made = PrimariesConversion.convert(item, workingSpace: workingSpace) { return (made.module, made.detail) }
        return nil
    }
}

extension NodeID {
    /// The as-shot balance that stands for the input profile's blue mapping.
    static let blueMapping = NodeID("color_calibration#colorin")

    /// The node of a darktable module that isn't converted to another tool: `exposure#1`.
    init(importing instance: ModuleInstanceID) {
        let tool = ModuleRegistry.type(for: instance.operation)?.tool ?? ToolID(darktable: instance.operation)
        self.init(tool.rawValue + (instance.multiPriority == 0 ? "" : "#\(instance.multiPriority)"))
    }
}

extension ToolID {
    /// A node that only keeps the data of a darktable module Lightmill doesn't have, or can't
    /// read. It passes its picture through.
    init(darktable operation: String) { self.init("darktable.\(operation)") }
    var isDarktables: Bool { rawValue.hasPrefix("darktable.") }
}

private extension Base {
    /// Between the standard tools a darktable module runs between in its v5.0 order.
    static func priority(besideDarktables operation: String) -> Double {
        let index = PipeOrder.v50Index[operation] ?? .max
        let modules = standardTools.compactMap { ModuleRegistry.type(for: $0) }
        return Double(modules.filter { PipeOrder.v50Index[$0.operation]! <= index }.count) + 0.5
    }
}

extension HistoryItem {
    /// The name the person gave it. darktable also names instances after presets.
    var givenName: String? { multiNameHandEdited && !multiName.isEmpty ? multiName : nil }
    var uniformOpacity: Float { BlendSettings(darktable: blendParams)?.uniformOpacity().opacity ?? 1 }
}

extension DarktableModule {
    /// The module made from its settings alone, without what only darktable uses. Throws a
    /// `ToolSettingsError` if they can't be stored.
    func rebuilt() throws -> Self { try Self(settings: settings) }

    /// These settings as a new item, switched on and named as the node is.
    func historyItem(for node: Node, multiPriority: Int32) -> HistoryItem {
        var item = historyItem(enabled: node.isOn, multiPriority: multiPriority)
        item.multiName = node.name ?? ""
        item.multiNameHandEdited = node.name != nil
        return item
    }
}
