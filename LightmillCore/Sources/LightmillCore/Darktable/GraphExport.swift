import Foundation

extension EditHistory {
    /// An edit as darktable's, one item for each module (`EditGraph.forDarktable`).
    public init(_ graph: EditGraph) { self = graph.forDarktable().history }
}

extension EditGraph {
    /// The edit as darktable's, and notes about what darktable can't hold.
    ///
    /// What hasn't changed since it was imported goes back as it came, byte for byte. A tool
    /// that has changed is written with its new settings over darktable's item, whose
    /// blending and settings of its own it keeps. If the tool was a conversion, it's written
    /// as itself, and the module it came from is switched off. Tools that were never touched,
    /// and what import added, aren't written.
    ///
    /// Settings are written at the versions Lightmill follows, like its own edits;
    /// `EditHistory.forDarktableRelease` takes them to the ones a sidecar needs. For a graph
    /// that has been resolved.
    public func forDarktable() -> (history: EditHistory, notes: [RenderNote]) {
        let path = path(), instances = darktableInstances(path)
        var raw = imported?.items ?? []
        var kept: [HistoryItem] = [], tools: [HistoryItem] = [], switchedOff: [HistoryItem] = []
        // What's written, in the order it runs here.
        var order: [ModuleInstanceID] = []
        var notes: [RenderNote] = []

        for id in path {
            guard var node = nodes[id], let instance = instances[id] else { continue }
            func note(_ detail: String) { notes.append(RenderNote(instance: instance, kind: .partial, detail: detail)) }
            // Without its mask it would change the whole photo.
            if node.isOn, links.contains(where: { $0.to == id && $0.input != Link.image }) {
                note(localized("its mask isn't written for darktable, so it's switched off there"))
                node.enabled = false
            }
            var original = node.imported?.item
            if node.name != original?.givenName {
                original?.multiName = node.name ?? ""
                original?.multiNameHandEdited = node.name != nil
            }
            original?.enabled = node.isOn

            guard let now = try? ModuleRegistry.type(for: node.tool)?.init(settings: node.settings) else {
                // Not one of our tools, or its settings are from a newer Lightmill.
                if let original { kept.append(original); order.append(original.instance) }
                if !node.tool.isDarktables { note(localized("this version of Lightmill can't write \(node.tool.rawValue) for darktable; left out")) }
                continue
            }
            var item: HistoryItem
            if node.imported?.converted != nil {
                if node.opacity == 1, isAsImported(node, now) {
                    if let original {
                        kept.append(original)
                        // Import moved shadows & highlights, so its place here isn't darktable's.
                        if original.operation != ShadowsHighlightsConversion.operation { order.append(original.instance) }
                        continue
                    }
                    if node.isOn { continue }
                }
                if var original {
                    original.enabled = false
                    switchedOff.append(original)
                } else if id == .blueMapping {
                    for i in raw.indices where Pipeline.colorinBlueMapping(raw[i]) { raw[i].params.replaceSubrange(524..<528, with: Data(count: 4)) }
                    if !node.isOn { continue }
                }
                item = now.historyItem(for: node, multiPriority: instance.multiPriority)
            } else if let original, isAsImported(node, now) {
                item = original
            } else {
                let written = now.keeping(original)
                if !written.isHeldByDarktable { note(localized("darktable can't hold some of its settings")) }
                item = written.historyItem(for: node, multiPriority: instance.multiPriority)
                if let original {
                    (item.blendVersion, item.blendParams) = (original.blendVersion, original.blendParams)
                    (item.multiName, item.multiNameHandEdited) = (original.multiName, original.multiNameHandEdited)
                }
            }
            if node.opacity != item.uniformOpacity {
                if let blend = BlendSettings.setting(opacity: node.opacity, in: item.blendParams) {
                    item.blendParams = blend
                } else if node.isOn {
                    note(localized("its opacity isn't written for darktable, where it applies fully"))
                }
            }
            tools.append(item)
            order.append(instance)
        }
        for (id, node) in nodes.sorted(by: { $0.key < $1.key }) where !node.deleted && !path.contains(id) {
            notes.append(RenderNote(instance: ModuleInstanceID(operation: node.tool.rawValue), kind: .partial,
                                    detail: localized("it isn't connected to the finished photo; left out for darktable")))
        }

        // A tool replaces darktable's settings for the same module that couldn't be read.
        let written = Set(tools.map(\.instance))
        for item in kept where written.contains(item.instance) {
            notes.append(RenderNote(instance: item.instance, kind: .partial, detail: localized("replaces settings from darktable that Lightmill can't read")))
        }
        kept.removeAll { written.contains($0.instance) }
        // And a changed Tone Mapping any other tone mapper it stood in for.
        if written.contains(ModuleInstanceID(operation: SigmoidModule.operation)), nodes[NodeID(.toneMapping)]?.imported?.converted != nil {
            for i in kept.indices where ModuleRegistry.displayTransforms.contains(kept[i].operation) { kept[i].enabled = false }
        }

        let items = raw + kept + tools + switchedOff
        var seen: Set<ModuleInstanceID> = []
        return (EditHistory(items: items, order: Self.moduleOrder(imported?.order ?? .v50, running: order.filter { seen.insert($0).inserted })), notes)
    }

    /// Whether a node's settings, now read as `module`, are what they were at import.
    func isAsImported(_ node: Node, _ module: any DarktableModule) -> Bool {
        guard let imported = node.imported else { return false }
        let then = imported.converted.map { try? type(of: module).init(settings: $0).settings } ?? imported.item.flatMap { try? ModuleRegistry.decode($0)?.settings }
        return then == module.settings
    }

    /// The darktable module each node on a path is, or would be written as.
    func darktableInstances(_ path: [NodeID]) -> [NodeID: ModuleInstanceID] {
        var instances: [NodeID: ModuleInstanceID] = [:], others: [(NodeID, String)] = []
        for id in path {
            guard let node = nodes[id] else { continue }
            let operation = ModuleRegistry.type(for: node.tool)?.operation ?? node.tool.rawValue
            if node.imported?.converted == nil, let item = node.imported?.item {
                instances[id] = item.instance
            } else if id == NodeID(node.tool) {
                instances[id] = ModuleInstanceID(operation: operation)
            } else if id.rawValue.hasPrefix(node.tool.rawValue + "#"), let number = Int32(id.rawValue.dropFirst(node.tool.rawValue.count + 1)) {
                instances[id] = ModuleInstanceID(operation: operation, multiPriority: number)
            } else {
                others.append((id, operation))
            }
        }
        // The rest get the next free number; 0 is the standard node's.
        var taken = Set(instances.values)
        for (id, operation) in others {
            let instance = (1...).lazy.map { ModuleInstanceID(operation: operation, multiPriority: $0) }.first { !taken.contains($0) }!
            instances[id] = instance
            taken.insert(instance)
        }
        return instances
    }

    /// `order`, or if it wouldn't run these instances in this order, a custom one that does:
    /// they swap places among themselves.
    private static func moduleOrder(_ order: ModuleOrder, running instances: [ModuleInstanceID]) -> ModuleOrder {
        guard PipeOrder.sorted(instances, by: order) != instances else { return order }
        let all = Set(PipeOrder.v50.map { ModuleInstanceID(operation: $0) }).union(order.instances ?? []).union(instances)
        var list = PipeOrder.sorted(Array(all), by: order)
        let moving = Set(instances)
        for (place, instance) in zip(list.indices.filter { moving.contains(list[$0]) }, instances) { list[place] = instance }
        return ModuleOrder(version: 0, iopList: list.map { "\($0.operation),\($0.multiPriority)" }.joined(separator: ","))
    }
}

private extension DarktableModule {
    /// These settings with what only darktable uses from `item`, if that's how they'd be
    /// read again.
    func keeping(_ item: HistoryItem?) -> Self {
        guard let item, var module = try? Self(darktable: item.params, version: item.moduleVersion) else { return self }
        for setting in Self.format where setting.get(module) != setting.get(self) { _ = setting.set(&module, setting.get(self)) }
        return module.settings == settings && module.isHeldByDarktable ? module : self
    }

    /// Whether darktable's format gives these settings back.
    var isHeldByDarktable: Bool {
        (try? Self(darktable: darktableBlob(), version: Self.version))?.settings == settings
    }
}

// MARK: - Notes

extension EditGraph {
    /// What isn't as darktable would render it: what was converted, what's missing and what
    /// isn't supported. Worked out from the items kept with the nodes, so they're in the
    /// person's language.
    ///
    /// - Parameter camera: the photo's, for a Lens Correction that leaves the lens to it.
    public func notes(camera: CameraInfo? = nil) -> [RenderNote] { notes(camera: camera, read: [:]) }

    /// `read`: the settings that have been read already.
    func notes(camera: CameraInfo?, read: [NodeID: any DarktableModule]) -> [RenderNote] {
        let path = path(), instances = darktableInstances(path)
        var notes: [ModuleInstanceID: [RenderNote]] = [:], last: [RenderNote] = []
        for item in imported?.items ?? [] where item.enabled { notes[item.instance] = ModuleRegistry.decoderNote(item).map { [$0] } }

        for id in path {
            guard let node = nodes[id], node.isOn, let instance = instances[id] else { continue }
            let item = node.imported?.item
            func note(_ instance: ModuleInstanceID, _ kind: RenderNote.Kind, _ detail: String) {
                notes[instance, default: []].append(RenderNote(instance: instance, kind: kind, detail: detail))
            }
            guard let type = ModuleRegistry.type(for: node.tool) else {
                if let skipped = item.map(Self.note(skipping:)) ?? Self.missing(instance) { notes[instance, default: []].append(skipped) }
                continue
            }
            let module: any DarktableModule
            do { module = try read[id] ?? type.init(settings: node.settings) } catch {
                note(instance, .unreadable, "\(error)")
                continue
            }
            if node.imported?.converted != nil {
                guard isAsImported(node, module) else { continue }
                if let item, let detail = Self.conversion(of: item, toneMapping: .smooth, workingSpace: .rec2020)?.detail {
                    note(item.instance, .partial, detail)
                } else if id == NodeID(.toneMapping), !path.contains(where: {
                    guard let other = nodes[$0], other.isOn, other.tool.isDarktables, let item = other.imported?.item else { return false }
                    return ModuleRegistry.displayTransforms.contains(item.operation)
                }) {
                    last.append(RenderNote(instance: instance, kind: .substituted,
                                           detail: localized("no tone mapping in this edit; added the default so the image is viewable")))
                }
                continue
            }
            let whole = module.keeping(item), used: any EditModule = (whole as? LensModule)?.forPhoto(camera) ?? whole
            for feature in used.unsupportedFeatures { note(instance, .partial, localized("\(feature) not supported yet")) }
            if let unsupported = item.flatMap({ BlendSettings(darktable: $0.blendParams)?.uniformOpacity().unsupported }) {
                note(instance, .partial, localized("\(unsupported) not supported yet; applied to the whole image"))
            }
        }
        return PipeOrder.sorted(Array(notes.keys), by: imported?.order ?? .v50).flatMap { notes[$0]! } + last
    }

    /// The note for a module that's only kept: Lightmill doesn't have it, or can't read it.
    private static func note(skipping item: HistoryItem) -> RenderNote? {
        do {
            if let module = try ModuleRegistry.decode(item) ?? conversion(of: item, toneMapping: .smooth, workingSpace: .rec2020)?.module {
                _ = try module.rebuilt()
            }
        } catch {
            return RenderNote(instance: item.instance, kind: .unreadable, detail: "\(error)")
        }
        switch item.operation {
        case ShadowsHighlightsConversion.operation:
            guard ShadowsHighlightsConversion.settings(item) != nil else { return nil }
            return RenderNote(instance: item.instance, kind: .moduleMissing,
                              detail: localized("shadows & highlights needs tone mapping before it to convert; skipped"))
        case PrimariesConversion.operation:
            return nil
        case let operation where ToneMappingConversion.converted.contains(operation):
            return nil // A sigmoid item took over.
        case let operation where ModuleRegistry.displayTransforms.contains(operation):
            return RenderNote(instance: item.instance, kind: .substituted,
                              detail: localized("\(operation) isn't in Lightmill yet; using Tone Mapping (sigmoid) instead"))
        default:
            return missing(item.instance)
        }
    }

    private static func missing(_ instance: ModuleInstanceID) -> RenderNote? {
        RenderNote(instance: instance, kind: .moduleMissing, detail: localized("\(instance.operation) isn't in Lightmill yet; skipped"))
    }
}
