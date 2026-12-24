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
    /// Highlights & Shadows, which darktable has no module for, is written as a Tone Equalizer
    /// of its own beside the edit's, as close as that comes.
    ///
    /// A branch has no equal in darktable, and is left out. But one tool that's mixed back in as it
    /// is, is that tool with the Mix's opacity and mask, and is written as that.
    ///
    /// Settings are written at the versions Lightmill follows, like its own edits;
    /// `EditHistory.forDarktableRelease` takes them to the ones a sidecar needs. For a graph
    /// that has been resolved.
    public func forDarktable() -> (history: EditHistory, notes: [RenderNote]) {
        var graph = self, approximate: Set<NodeID> = []
        let branched = Set(branched)
        for (id, node) in nodes where node.tool == .mix && node.isOn { graph.nodes[id] = branchedTool(id) ?? node }
        for (id, node) in graph.nodes where node.tool == .highlightsShadows {
            guard let tones = try? HighlightsShadowsModule(settings: node.settings) else { continue }
            guard !tones.isNeutral else { graph.nodes[id] = nil; continue }
            graph.nodes[id]!.tool = .toneEqualizer
            graph.nodes[id]!.settings = tones.asToneEqualizer.settings
            graph.nodes[id]!.name = node.name ?? HighlightsShadowsModule.displayName
            approximate.insert(id)
        }
        let nodes = graph.nodes, path = path(), instances = graph.darktableInstances(path)
        var raw = imported?.items ?? []
        var kept: [HistoryItem] = [], tools: [HistoryItem] = [], switchedOff: [HistoryItem] = []
        // What's written, in the order it runs here, and what of that darktable didn't have.
        var order: [ModuleInstanceID] = [], new: [ModuleInstanceID] = []
        var notes: [RenderNote] = []
        let masks = Dictionary(links.filter { $0.input == Link.mask }.map { ($0.to, $0.from) }, uniquingKeysWith: min)

        for id in path {
            // What works through a deleted mask is gone with it.
            guard var node = nodes[id], let instance = instances[id], masks[id].flatMap({ nodes[$0] })?.deleted != true else { continue }
            func note(_ detail: String) { notes.append(RenderNote(instance: instance, kind: .partial, detail: detail)) }
            if node.tool == .mix {
                if node.isOn, links.contains(where: { $0.to == id && $0.input == Link.over }) { note(localized("darktable has no branches; left out")) }
                continue
            }
            // Without its mask it would change the whole photo.
            if node.isOn, let mask = masks[id] {
                if nodes[mask]?.enabled != false { note(localized("its mask isn't written for darktable, so it's switched off there")) }
                node.enabled = false
            }
            var original = node.imported?.item
            if node.name != original?.givenName {
                original?.multiName = node.name ?? ""
                original?.multiNameHandEdited = node.name != nil
            }
            original?.enabled = node.isOn

            guard let written = Self.written(node, multiPriority: instance.multiPriority) else {
                // Not one of our tools, or its settings are from a newer Lightmill.
                if let original { kept.append(original); order.append(original.instance) }
                if !node.tool.isDarktables { note(localized("this version of Lightmill can't write \(node.tool.rawValue) for darktable; left out")) }
                continue
            }
            if node.imported?.converted != nil {
                if node.opacity == 1, written.asImported {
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
            }
            if node.isOn, approximate.contains(id) { note(localized("stands for Highlights & Shadows, which it only comes close to")) }
            if !written.holdsSettings { note(localized("darktable can't hold some of its settings")) }
            if !written.holdsOpacity { note(localized("its opacity isn't written for darktable, where it applies fully")) }
            let item = written.item
            tools.append(item)
            order.append(instance)
            if id != NodeID(importing: instance) { new.append(instance) }
        }
        for (id, node) in nodes.sorted(by: { $0.key < $1.key }) where !node.deleted && !node.isMask && !path.contains(id) && !branched.contains(id) {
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
        return (EditHistory(items: items, order: Self.moduleOrder(imported?.order ?? .v50, running: order.filter { seen.insert($0).inserted }, new: new)), notes)
    }

    /// The tool that a Mix and its branch come to, if there's one that does the same: when the
    /// branch is that tool alone, on the picture that's under it.
    private func branchedTool(_ mix: NodeID) -> Node? {
        let from = Dictionary(grouping: links, by: \.to).mapValues { Dictionary($0.map { ($0.input, $0.from) }, uniquingKeysWith: min) }
        /// What gives an input its picture: the last node on the way that's on, or the photo.
        func source(_ to: NodeID, _ input: String = Link.image) -> NodeID? {
            var at = from[to]?[input], seen: Set<NodeID> = []
            while let id = at, id != .photo, nodes[id]?.isOn != true, seen.insert(id).inserted { at = from[id]?[Link.image] ?? .photo }
            return at
        }
        guard let mixed = nodes[mix], (try? MixModule(settings: mixed.settings))?.mode == .normal,
              let id = source(mix, Link.over), var node = nodes[id], source(id) == source(mix), from[id]?[Link.mask] == nil,
              let type = ToolType.standard[node.tool], type.gives == .same, !type.movesPixels, !type.mixes else { return nil }
        node.opacity *= mixed.opacity
        node.name = node.name ?? mixed.name
        return node
    }

    /// A node of one of our tools as an item. What a conversion came from is up to the caller.
    private struct Written {
        var item: HistoryItem
        /// Whether its settings are what they were at import.
        var asImported: Bool
        /// Whether darktable's format holds them, and the node's opacity.
        var holdsSettings = true, holdsOpacity = true
    }

    /// Nil if it isn't one of our tools, or its settings can't be read.
    private static func written(_ node: Node, multiPriority: Int32) -> Written? {
        items.value(for: ItemKey(node: node, multiPriority: multiPriority)) { write(node, multiPriority) }
    }
    /// A slider changes one node, and the others needn't be written again for each frame, or
    /// for each step when the undo steps are saved.
    private static let items = Recent<ItemKey, Written?>(limit: 40)
    private struct ItemKey: Equatable {
        var node: Node
        var multiPriority: Int32
    }

    private static func write(_ node: Node, _ multiPriority: Int32) -> Written? {
        guard let now = try? ModuleRegistry.type(for: node.tool)?.init(settings: node.settings) else { return nil }
        let original = node.imported?.converted == nil ? node.imported?.item : nil
        var result: Written
        if var original, isAsImported(node, now) {
            if node.name != original.givenName { (original.multiName, original.multiNameHandEdited) = (node.name ?? "", node.name != nil) }
            original.enabled = node.isOn
            result = Written(item: original, asImported: true)
        } else {
            let module = now.keeping(original)
            result = Written(item: module.historyItem(for: node, multiPriority: multiPriority), asImported: isAsImported(node, now),
                             holdsSettings: module.isHeldByDarktable)
            if let original {
                (result.item.blendVersion, result.item.blendParams) = (original.blendVersion, original.blendParams)
                if node.name == original.givenName {
                    (result.item.multiName, result.item.multiNameHandEdited) = (original.multiName, original.multiNameHandEdited)
                }
            }
        }
        if node.opacity != result.item.uniformOpacity {
            if let blend = BlendSettings.setting(opacity: node.opacity, in: result.item.blendParams) {
                result.item.blendParams = blend
            } else if node.isOn {
                result.holdsOpacity = false
            }
        }
        return result
    }

    /// Whether a node's settings, now read as `module`, are what they were at import.
    static func isAsImported(_ node: Node, _ module: any DarktableModule) -> Bool {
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
    /// they swap places among themselves. darktable doesn't run a second instance that isn't
    /// in a list at all (seen with darktable-cli 5.6), so any `new` one gets the order a list.
    private static func moduleOrder(_ order: ModuleOrder, running instances: [ModuleInstanceID], new: [ModuleInstanceID]) -> ModuleOrder {
        let listed = Set(order.instances ?? []), isInOrder = PipeOrder.sorted(instances, by: order) == instances
        if isInOrder, new.allSatisfy({ $0.multiPriority == 0 || listed.contains($0) }) { return order }
        let all = Set(PipeOrder.v50.map { ModuleInstanceID(operation: $0) }).union(order.instances ?? []).union(instances)
        var list = PipeOrder.sorted(Array(all), by: order)
        let moving = Set(instances)
        for (place, instance) in zip(list.indices.filter { moving.contains(list[$0]) }, instances) { list[place] = instance }
        return ModuleOrder(version: isInOrder && order == .v50 ? order.version : 0, iopList: list.map { "\($0.operation),\($0.multiPriority)" }.joined(separator: ","))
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
    func notes(camera: CameraInfo?, read: [NodeID: any Tool]) -> [RenderNote] {
        let path = path(), instances = darktableInstances(path)
        var notes: [ModuleInstanceID: [RenderNote]] = [:], last: [RenderNote] = []
        for item in imported?.items ?? [] where item.enabled { notes[item.instance] = ModuleRegistry.decoderNote(item).map { [$0] } }
        // Settings that couldn't be read are replaced by the tool's own, once it has some. A
        // Tone Mapping that import added has once it's changed, and replaces any tone mapper.
        var replaced: Set<ModuleInstanceID> = [], hasNewToneMapping = false
        for (id, instance) in instances {
            guard let node = nodes[id], let type = ModuleRegistry.type(for: node.tool) else { continue }
            if node.imported?.converted == nil { replaced.insert(instance) }
            else if id == NodeID(.toneMapping), let module = try? type.init(settings: node.settings) { hasNewToneMapping = !Self.isAsImported(node, module) }
        }

        for id in path + branched {
            guard let node = nodes[id], node.isOn else { continue }
            let instance = instances[id] ?? ModuleInstanceID(operation: node.tool.rawValue)
            let item = node.imported?.item
            func note(_ instance: ModuleInstanceID, _ kind: RenderNote.Kind, _ detail: String) {
                notes[instance, default: []].append(RenderNote(instance: instance, kind: kind, detail: detail))
            }
            guard let type = ModuleRegistry.tool(for: node.tool) else {
                if replaced.contains(instance) || hasNewToneMapping && ModuleRegistry.displayTransforms.contains(instance.operation) { continue }
                if let skipped = item.map(Self.note(skipping:)) ?? Self.missing(instance) { notes[instance, default: []].append(skipped) }
                continue
            }
            let tool: any Tool
            do { tool = try read[id] ?? type.init(settings: node.settings) } catch {
                note(instance, .unreadable, "\(error)")
                continue
            }
            // darktable has nothing that it could differ from.
            guard let module = tool as? any DarktableModule else { continue }
            if node.imported?.converted != nil {
                guard Self.isAsImported(node, module) else { continue }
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
