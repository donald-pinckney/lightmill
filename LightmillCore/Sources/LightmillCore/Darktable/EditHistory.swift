import Foundation

/// One history item, exactly as darktable stores it (a row of `main.history`, or one
/// `rdf:li` of `darktable:history` in an XMP sidecar).
///
/// `params` and `blendParams` are kept as the raw darktable blobs. They're the source of
/// truth: modules Lightmill doesn't implement (or newer versions it can't decode) round-trip
/// byte for byte, so a library edited in Lightmill and reopened in darktable loses nothing.
public struct HistoryItem: Equatable, Sendable, Codable {
    public var operation: String
    public var moduleVersion: Int32
    public var enabled: Bool
    public var params: Data
    public var blendVersion: Int32
    public var blendParams: Data
    public var multiPriority: Int32
    public var multiName: String
    public var multiNameHandEdited: Bool

    public init(operation: String, moduleVersion: Int32, enabled: Bool = true, params: Data,
                blendVersion: Int32 = 0, blendParams: Data = Data(), multiPriority: Int32 = 0,
                multiName: String = "", multiNameHandEdited: Bool = false) {
        self.operation = operation
        self.moduleVersion = moduleVersion
        self.enabled = enabled
        self.params = params
        self.blendVersion = blendVersion
        self.blendParams = blendParams
        self.multiPriority = multiPriority
        self.multiName = multiName
        self.multiNameHandEdited = multiNameHandEdited
    }

    /// Identifies a module instance in the pipe.
    public var instance: ModuleInstanceID { ModuleInstanceID(operation: operation, multiPriority: multiPriority) }
}

public struct ModuleInstanceID: Hashable, Sendable, Codable, CustomStringConvertible {
    public var operation: String
    public var multiPriority: Int32
    public init(operation: String, multiPriority: Int32 = 0) {
        self.operation = operation
        self.multiPriority = multiPriority
    }
    public var description: String { multiPriority == 0 ? operation : "\(operation) #\(multiPriority)" }
}

/// darktable's `module_order` row: which pipe order the image uses.
public struct ModuleOrder: Equatable, Sendable, Codable {
    /// darktable's `dt_iop_order_t`: 0 custom, 1 legacy, 2 v3.0, 3 v3.0 JPEG, 4 v5.0, 5 v5.0 JPEG.
    public var version: Int32
    /// darktable's `iop_list`: "op,priority,op,priority,…". Only set for custom orders
    /// (and some multi-instance cases).
    public var iopList: String?

    public init(version: Int32 = 4, iopList: String? = nil) {
        self.version = version
        self.iopList = iopList
    }

    public static let v50 = ModuleOrder(version: 4)

    /// Parsed `iop_list`, if present.
    public var instances: [ModuleInstanceID]? {
        guard let iopList, !iopList.isEmpty else { return nil }
        let parts = iopList.split(separator: ",").map(String.init)
        guard parts.count % 2 == 0 else { return nil }
        return stride(from: 0, to: parts.count, by: 2).map {
            ModuleInstanceID(operation: parts[$0], multiPriority: Int32(parts[$0 + 1]) ?? 0)
        }
    }
}

/// An image's full edit: the history stack, how much of it is applied, and the pipe order.
public struct EditHistory: Equatable, Sendable, Codable {
    public var items: [HistoryItem]
    /// Number of history items applied (darktable's `history_end`). Items past this are
    /// the redo stack.
    public var end: Int
    public var order: ModuleOrder

    public init(items: [HistoryItem] = [], end: Int? = nil, order: ModuleOrder = .v50) {
        self.items = items
        self.end = min(end ?? items.count, items.count)
        self.order = order
    }

    /// Where a photo's develop starts (`EditGraph.defaults`), as darktable's.
    public static func defaults(isRaw: Bool) -> EditHistory { EditHistory(EditGraph.defaults(isRaw: isRaw)) }

    /// The active stack: for each module instance, its latest settings within `end`.
    public var resolved: [HistoryItem] {
        var latest: [ModuleInstanceID: HistoryItem] = [:]
        var firstSeen: [ModuleInstanceID] = []
        for item in items.prefix(end) {
            if latest[item.instance] == nil { firstSeen.append(item.instance) }
            latest[item.instance] = item
        }
        return firstSeen.compactMap { latest[$0] }
    }

    /// The resolved stack sorted into pipe order.
    public var pipe: [HistoryItem] {
        let stack = Dictionary(uniqueKeysWithValues: resolved.map { ($0.instance, $0) })
        return PipeOrder.sorted(Array(stack.keys), by: order).map { stack[$0]! }
    }

    /// Records a change the way darktable does: anything past `end` is discarded, and a
    /// change to the same instance as the top item replaces it (so dragging a slider
    /// makes one history item, not hundreds).
    public mutating func record(_ item: HistoryItem) {
        items.removeSubrange(end...)
        if let top = items.last, top.instance == item.instance {
            items[items.count - 1] = item
        } else {
            items.append(item)
        }
        end = items.count
    }

    /// Adds a step without merging into the top one, e.g. for a change that arrived from
    /// another device, which should be undoable on its own.
    public mutating func append(_ item: HistoryItem) {
        items.removeSubrange(end...)
        items.append(item)
        end = items.count
    }

    /// The current settings of an instance, if it's in the active stack.
    public func current(_ id: ModuleInstanceID) -> HistoryItem? {
        items.prefix(end).last { $0.instance == id }
    }
}

/// darktable's default pipe orders, for placing modules that aren't in a custom list.
public enum PipeOrder {
    /// darktable 5.0 order (`v50_order`). Lightmill follows it so edits mean the same thing.
    public static let v50: [String] = """
    rawprepare invert temperature rasterfile highlights cacorrect hotpixels rawdenoise demosaic demosaicscale \
    denoiseprofile bilateral rotatepixels scalepixels lens cacorrectrgb hazeremoval ashift flip enlargecanvas \
    overlay clipping liquify spots retouch exposure mask_manager tonemap toneequal crop graduatednd profile_gamma \
    equalizer colorin channelmixerrgb contrastntexture diffuse censorize negadoctor blurs primaries nlmeans \
    colorchecker neutral defringe atrous lowpass highpass sharpen colortransfer colormapping channelmixer basicadj \
    colorharmonizer colorbalance colorequal colorbalancergb satcurvergb rgbcurve rgblevels basecurve filmic sigmoid \
    agx filmicrgb spektrafilm lut3d colisa tonecurve levels shadhi zonesystem globaltonemap relight bilat \
    colorcorrection colorcontrast velvia vibrance colorzones bloom colorize lowlight monochrome grain soften \
    splittoning vignette colorreconstruct finalscale colorout clahe overexposed rawoverexposed dither borders \
    watermark gamma
    """.split(separator: " ").map(String.init)

    static let v50Index: [String: Int] = Dictionary(uniqueKeysWithValues: v50.enumerated().map { ($1, $0) })

    /// Pipe position for each instance. A custom `iop_list` wins; otherwise the v5.0
    /// order, with extra instances of a module placed just after the base instance in
    /// priority order. (Legacy and v3.0 orders are approximated by v5.0 — they differ
    /// mainly in display-referred modules.)
    public static func positions(for order: ModuleOrder, instances: [ModuleInstanceID]) -> [ModuleInstanceID: Double] {
        // Positions are spaced 1000 apart so unlisted instances can slot in between.
        guard let list = order.instances else {
            var result: [ModuleInstanceID: Double] = [:]
            for id in instances {
                result[id] = Double(v50Index[id.operation] ?? v50.count) * 1000 + Double(id.multiPriority)
            }
            return result
        }
        var listed: [ModuleInstanceID: Double] = [:]
        for (i, id) in list.enumerated() { listed[id] = Double(i) * 1000 }
        var result = listed
        for id in instances where listed[id] == nil {
            if let sibling = listed.filter({ $0.key.operation == id.operation }).values.max() {
                // Another instance of the same module is listed: go right after it.
                result[id] = sibling + 1 + Double(id.multiPriority)
            } else {
                // Keep it where v5.0 would put it relative to the listed modules.
                result[id] = nearestListedPosition(for: id.operation, in: listed) + 500 + Double(id.multiPriority)
            }
        }
        return result
    }

    /// Instances in pipe order. Two that a custom list leaves out can have the same position:
    /// they go in v5.0's order, not in the order they were first used.
    static func sorted(_ instances: [ModuleInstanceID], by order: ModuleOrder) -> [ModuleInstanceID] {
        let position = positions(for: order, instances: instances)
        func key(_ id: ModuleInstanceID) -> (Double, Int, String, Int32) {
            (position[id] ?? .infinity, v50Index[id.operation] ?? v50.count, id.operation, id.multiPriority)
        }
        return instances.sorted { key($0) < key($1) }
    }

    static func nearestListedPosition(for op: String, in listed: [ModuleInstanceID: Double]) -> Double {
        guard let idx = v50Index[op] else { return listed.values.max() ?? 0 }
        var best = -1000.0
        for (id, pos) in listed {
            if let j = v50Index[id.operation], j <= idx { best = max(best, pos) }
        }
        return best
    }
}
