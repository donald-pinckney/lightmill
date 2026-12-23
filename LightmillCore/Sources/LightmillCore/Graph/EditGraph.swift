import Foundation

/// A place in an edit: a tool in use, the photo or the output.
///
/// What every photo has gets a predictable id, so that two devices mean the same node by
/// it: a standard tool's is its name (`exposure`), an imported second one's is
/// `exposure#1`, and a mask's own is `exposure@` and the mask's id. A node added in Lightmill,
/// such as a mask, gets a random one (`NodeID.random`). In the order of ids a tool's own comes
/// first and those in masks last.
public struct NodeID: RawRepresentable, Hashable, Sendable, Codable, CodingKeyRepresentable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    /// The standard node of a tool.
    public init(_ tool: ToolID) { rawValue = tool.rawValue }
    /// A mask's own node of a tool, which works through that mask.
    public init(_ tool: ToolID, in mask: NodeID) { rawValue = "\(tool)@\(mask)" }

    /// The mask that a node with such an id works through: all that's after the first @, which
    /// no tool has in its name. Nil for any other.
    var mask: NodeID? { rawValue.firstIndex(of: "@").map { NodeID(String(rawValue[$0...].dropFirst())) } }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    /// Where every picture comes from.
    public static let photo = NodeID("photo")
    /// The finished picture. Any other id that's linked to and isn't a node is an output too.
    public static let output = NodeID("output")

    /// An id for a node someone adds: the tool's name, so that a second Exposure comes after the
    /// standard one (equal priorities go by id), and a UUID that begins with the time (version
    /// 7, RFC 9562), so that every device lists masks in the order they were added.
    public static func random(_ tool: ToolID, at time: Date = Date()) -> NodeID {
        let milliseconds = String(format: "%012llx", UInt64(max(0, time.timeIntervalSince1970) * 1000))
        // The digit after the time is the version; what's random stays as it is.
        return NodeID("\(tool)-\(milliseconds.prefix(8))-\(milliseconds.suffix(4))-7\(UUID().uuidString.lowercased().dropFirst(15))")
    }

    public static func < (a: NodeID, b: NodeID) -> Bool { a.rawValue < b.rawValue }
    public var description: String { rawValue }
}

/// From a node's result (or the photo) to an input of another (or the output). An input
/// takes one link; only right after two devices' changes were merged can it have more
/// (`EditGraph.resolved`).
public struct Link: Hashable, Sendable, Codable, Comparable {
    public var from: NodeID
    public var to: NodeID
    /// What it's for: `image` takes a picture, `mask` a mask, and a Mix's `over` a branch.
    public var input: String

    public static let image = "image"
    public static let mask = "mask"
    public static let over = "over"
    /// The inputs this version knows. A newer one can have others.
    static let inputs: Set<String> = [image, mask, over]

    public init(from: NodeID, to: NodeID, input: String = Link.image) {
        self.from = from
        self.to = to
        self.input = input
    }

    public static func < (a: Link, b: Link) -> Bool { (a.to, a.input, a.from) < (b.to, b.input, b.from) }
}

/// What a node was in the darktable edit it was imported from. Only import, export and the
/// notes read it. A node that its settings alone would write back exactly has none.
public struct DarktableItem: Equatable, Sendable, Codable {
    /// darktable's item, byte for byte. Nil if its edit has none for this node: the default
    /// tone mapping, say, that import added.
    public var item: HistoryItem?
    /// What import made of it, if it's more than the item's settings read: a conversion to
    /// another tool, or a node that was added. While the node still has these settings, it
    /// goes back as it came. Worked out again they could be others: when a conversion gets
    /// better, or the tone mapping it was fitted to has changed since.
    public var converted: ToolSettings?

    public init(_ item: HistoryItem?, converted: ToolSettings? = nil) {
        self.item = item
        self.converted = converted
    }
}

/// What a darktable edit had that isn't a tool here: its module order, and its raw stages
/// and bookkeeping (`ModuleRegistry.handledByDecoder`) in pipe order.
public struct DarktableEdit: Equatable, Sendable, Codable {
    public var order: ModuleOrder
    public var items: [HistoryItem]

    public init(order: ModuleOrder, items: [HistoryItem] = []) {
        self.order = order
        self.items = items
    }
}

/// A tool in use: which one, its settings, and how it's applied.
public struct Node: Equatable, Sendable {
    public var tool: ToolID
    /// The tool's place in the standard order. Only for inserting nodes and settling merges:
    /// what runs after what is what the links say. It's stored so that a device that
    /// doesn't know the tool still puts it in the same place.
    public var priority: Double
    public var settings: ToolSettings
    public var opacity: Float
    public var enabled: Bool
    /// A deleted node keeps its links and passes its picture through, like one that's off,
    /// so that a node added next to it on another device keeps its place.
    public var deleted = false
    /// If the person gave it one.
    public var name: String?
    /// darktable's data for it, if it was imported and holds more than the settings do.
    public var imported: DarktableItem?
    /// Fields from a newer Lightmill, kept as they are.
    var unknown: [String: SettingValue] = [:]

    public init(tool: ToolID, priority: Double, settings: ToolSettings, opacity: Float = 1, enabled: Bool = true,
                name: String? = nil, imported: DarktableItem? = nil) {
        self.tool = tool
        self.priority = priority
        self.settings = settings
        self.opacity = opacity
        self.enabled = enabled
        self.name = name
        self.imported = imported
    }

    /// Whether it does anything to the picture. If not, it passes it through.
    public var isOn: Bool { enabled && !deleted }
    /// Whether its tool makes a mask. Then it isn't on a picture's path: other nodes work through it.
    var isMask: Bool { ToolType.standard[tool]?.gives == .mask }
}

/// The links an edit starts with, by a short name, so that a photo with no wiring of its own
/// stores none: one path from the photo to the output.
public enum Base: Equatable, Sendable {
    /// Lightmill's standard pipeline, by its version. A shipped version never changes.
    case standard(Int)
    /// These nodes in this order, for an import with an order of its own.
    case list([NodeID])

    /// The tools of the newest standard pipeline in order, each with its priority. Edits
    /// store the priorities, so they never change: a tool added between two others gets a
    /// number between theirs.
    private static let priorities: KeyValuePairs<ToolID, Double> = [
        .denoise: 1, .lensCorrection: 2, .rotatePerspective: 3, .orientation: 4, .exposure: 5, .highlightsShadows: 5.5,
        .toneEqualizer: 6, .crop: 7, .colorCalibration: 8, .sharpening: 9, .colorMixer: 10, .colorGrading: 11, .toneMapping: 12,
        .localContrast: 13,
    ]
    public static let standardTools: [ToolID] = priorities.map(\.key)
    public static let currentStandard = 1

    /// A standard tool's priority; nil for any other. A mask is on no path, but a Lightmill that
    /// doesn't know its tool could put it on one, passing its picture through: right after the
    /// photo that changes nothing.
    public static func priority(of tool: ToolID) -> Double? {
        priorities.first { $0.key == tool }?.value ?? (ToolType.standard[tool]?.gives == .mask ? 0 : nil)
    }

    public var nodes: [NodeID] {
        switch self {
        case .standard: return Self.standardTools.map { NodeID($0) }
        case .list(let nodes): return nodes
        }
    }

    var links: Set<Link> {
        let path = [.photo] + nodes + [.output]
        return Set(zip(path, path.dropFirst()).map { Link(from: $0, to: $1) })
    }
}

/// An edit: nodes and the links between them. All its structure is links, and no path is
/// special: one output or several, a picture or a mask, they follow the same rules.
///
/// It starts as a whole pipeline (`base`) of tools that are off. The adjustments panel turns
/// them on and off and changes their settings, which changes no links.
public struct EditGraph: Equatable, Sendable {
    /// The newest form this Lightmill reads.
    public static let currentVersion = 1

    public internal(set) var version = currentVersion
    /// Whether it's from a newer Lightmill: it's shown as well as it can be, and not changed.
    public var isNewer: Bool { version > Self.currentVersion }
    /// The links the edit started with. It never changes.
    public let base: Base
    /// Nodes with something to say. A base tool that was never touched isn't here: it's off.
    public var nodes: [NodeID: Node]
    /// Changes to the base's links.
    public private(set) var added: Set<Link> = []
    public private(set) var removed: Set<Link> = []
    /// What darktable's edit had that isn't a tool here.
    public var imported: DarktableEdit?
    /// Fields from a newer Lightmill, kept as they are.
    var unknown: [String: SettingValue] = [:]

    public init(base: Base = .standard(Base.currentStandard), nodes: [NodeID: Node] = [:], imported: DarktableEdit? = nil) {
        self.base = base
        self.nodes = nodes
        self.imported = imported
    }

    /// Two are the same edit if they have the same nodes and links, whatever base each
    /// started from.
    public static func == (a: EditGraph, b: EditGraph) -> Bool {
        a.version == b.version && a.nodes == b.nodes && a.imported == b.imported && a.unknown == b.unknown
            && (a.base == b.base ? a.added == b.added && a.removed == b.removed : a.links == b.links)
    }

    /// Every link: the base's, with the edit's changes.
    public var links: Set<Link> {
        get { base.links.subtracting(removed).union(added) }
        set {
            let base = base.links
            added = newValue.subtracting(base)
            removed = base.subtracting(newValue)
        }
    }

    /// A node's place in the standard order. A node whose tool isn't known at all (its row
    /// hasn't arrived yet) goes last.
    func place(_ id: NodeID) -> (Double, NodeID) { Self.place(id, in: nodes) }

    static func place(_ id: NodeID, in nodes: [NodeID: Node]) -> (Double, NodeID) {
        (nodes[id]?.priority ?? Base.priority(of: ToolID(rawValue: id.rawValue)) ?? .infinity, id)
    }

    /// The nodes a picture goes through to an output, first to last, on or off. For a graph
    /// that has been resolved.
    public func path(to output: NodeID = .output) -> [NodeID] {
        if added.isEmpty, removed.isEmpty { return output == .output ? base.nodes : [] }
        let from = Dictionary(links.filter { $0.input == Link.image }.map { ($0.to, $0.from) }, uniquingKeysWith: min)
        var path: [NodeID] = [], seen: Set<NodeID> = [output], at = output
        while let next = from[at], next != .photo, seen.insert(next).inserted {
            path.append(next)
            at = next
        }
        return path.reversed()
    }

    /// The nodes that can't be put into an edit without their links: those that take something
    /// besides the picture, such as a mask, and those off the path that it's made with. On the
    /// path on their own, they'd change the whole photo.
    var needingTheirLinks: Set<NodeID> {
        let others = links.filter { $0.input != Link.image }
        let sources = others.reduce(into: Set(others.map(\.from))) { $0.formUnion(Self.upstream(of: $1.from, in: links)) }
        return sources.subtracting(path()).union(others.map(\.to))
    }

    /// Adds a node where its priority says: on the path to `output`, right after the last
    /// node with a lower one. Nodes already there don't move, so any order of insertions
    /// gives the same graph. A node that already leads to the output stays where it is, and
    /// only its contents are set. For a graph that has been resolved.
    ///
    /// A mask goes on no path, only beside the photo. One of a mask's own tools takes that mask,
    /// however it comes in: without it, it would change the whole photo.
    public mutating func insert(_ node: Node, as id: NodeID, onPathTo output: NodeID = .output) {
        nodes[id] = node
        if let mask = id.mask { fill(Link(from: mask, to: id, input: Link.mask)) }
        if node.isMask { return fill(Link(from: .photo, to: id)) }
        let path = path(to: output)
        if path.contains(id) { return }
        var links = links
        guard !Self.upstream(of: output, in: links).contains(id) else { return }
        let index = path.lastIndex { place($0) < place(id) }
        let before = index.map { path[$0] } ?? .photo
        let after = index.map { $0 + 1 < path.count ? path[$0 + 1] : output } ?? path.first ?? output
        links = links.filter { !(($0.to == id || $0.to == after) && $0.input == Link.image) }
        links.formUnion([Link(from: before, to: id), Link(from: id, to: after)])
        // One that a merge left unconnected can have a mask made from what now comes after it.
        let known = links.filter { Link.inputs.contains($0.input) }
        let circular = known.filter { $0.to == id && Self.upstream(of: $0.from, in: known).contains(id) }
        self.links = links.subtracting(circular)
    }

    /// Adds a link, unless its input has one.
    private mutating func fill(_ link: Link) {
        if !links.contains(where: { $0.to == link.to && $0.input == link.input }) { links.insert(link) }
    }

    /// Marks a node deleted. A base tool that was never touched is off already.
    public mutating func delete(_ id: NodeID) { nodes[id]?.deleted = true }

    /// Takes a node out altogether, for another in its stead: what took its result takes what it
    /// took. A standard tool's place stays, as when it was never touched.
    mutating func remove(_ id: NodeID) {
        nodes[id] = nil
        let own = links.filter { $0.from == id || $0.to == id }
        guard !own.isEmpty, !Base.standard(Base.currentStandard).nodes.contains(id) else { return }
        let before = own.first { $0.to == id && $0.input == Link.image }?.from ?? .photo
        links = links.subtracting(own).union(own.filter { $0.from == id }.map { Link(from: before, to: $0.to, input: $0.input) })
    }

    /// The nodes of its branches: what a picture on the way to the output is made from too, but
    /// isn't on the path. Not what only a mask is made from. For a graph that has been resolved.
    var branched: [NodeID] {
        if added.isEmpty { return [] }
        return Self.upstream(of: .output, in: links.filter { $0.input != Link.mask }).subtracting(path() + [.photo]).sorted()
    }

    /// Everything a node's result is made from, through all of its inputs.
    static func upstream(of id: NodeID, in links: Set<Link>) -> Set<NodeID> {
        let into = Dictionary(grouping: links, by: \.to)
        var found: Set<NodeID> = [], next = [id]
        while let at = next.popLast() {
            for link in into[at] ?? [] where found.insert(link.from).inserted { next.append(link.from) }
        }
        return found
    }
}

// MARK: - Stored form

/// An edit from a Lightmill too new for this one to read.
public struct NewerEditError: Error, Equatable, CustomStringConvertible {
    public let found: Int, supported: Int
    public var description: String { "this edit has version \(found), and this Lightmill reads up to \(supported)" }
}

/// Any name, for reading fields this version doesn't know.
private struct FieldName: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private func unknownFields(_ decoder: Decoder, known: [String]) throws -> [String: SettingValue] {
    let c = try decoder.container(keyedBy: FieldName.self)
    var fields: [String: SettingValue] = [:]
    for key in c.allKeys where !known.contains(key.stringValue) {
        fields[key.stringValue] = try c.decode(SettingValue.self, forKey: key)
    }
    return fields
}

private func encodeUnknown(_ fields: [String: SettingValue], to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: FieldName.self)
    for (key, value) in fields { try c.encode(value, forKey: FieldName(stringValue: key)) }
}

extension Node: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case tool, priority, settings, opacity, enabled, deleted, name, imported
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(tool: try c.decode(ToolID.self, forKey: .tool), priority: try c.decode(Double.self, forKey: .priority),
                  settings: try c.decode(ToolSettings.self, forKey: .settings), opacity: try c.decode(Float.self, forKey: .opacity),
                  enabled: try c.decode(Bool.self, forKey: .enabled), name: try c.decodeIfPresent(String.self, forKey: .name),
                  imported: try c.decodeIfPresent(DarktableItem.self, forKey: .imported))
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        unknown = try unknownFields(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(tool, forKey: .tool)
        try c.encode(priority, forKey: .priority)
        try c.encode(settings, forKey: .settings)
        try c.encode(opacity, forKey: .opacity)
        try c.encode(enabled, forKey: .enabled)
        if deleted { try c.encode(true, forKey: .deleted) }
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(imported, forKey: .imported)
        try encodeUnknown(unknown, to: encoder)
    }
}

/// In JSON: `{"standard": 1}` or `{"list": ["exposure", "tone_mapping"]}`.
extension Base: Codable {
    private enum CodingKeys: String, CodingKey { case standard, list }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let list = try c.decodeIfPresent([NodeID].self, forKey: .list) {
            self = .list(list)
        } else {
            let version = try c.decode(Int.self, forKey: .standard)
            guard version <= Self.currentStandard else { throw NewerEditError(found: version, supported: Self.currentStandard) }
            self = .standard(version)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .standard(let version): try c.encode(version, forKey: .standard)
        case .list(let nodes): try c.encode(nodes, forKey: .list)
        }
    }
}

extension EditGraph: Codable {
    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, base, nodes, added, removed, imported
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let version = try c.decode(Int.self, forKey: .version)
        guard version <= Self.currentVersion else { throw NewerEditError(found: version, supported: Self.currentVersion) }
        let nodes = try c.decode([String: Node].self, forKey: .nodes)
        self.init(base: try c.decode(Base.self, forKey: .base),
                  nodes: Dictionary(uniqueKeysWithValues: nodes.map { (NodeID($0), $1) }),
                  imported: try c.decodeIfPresent(DarktableEdit.self, forKey: .imported))
        self.version = version
        links = base.links.subtracting(try c.decode([Link].self, forKey: .removed)).union(try c.decode([Link].self, forKey: .added))
        unknown = try unknownFields(decoder, known: CodingKeys.allCases.map(\.rawValue))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(base, forKey: .base)
        try c.encode(Dictionary(uniqueKeysWithValues: nodes.map { ($0.rawValue, $1) }), forKey: .nodes)
        try c.encode(added.sorted(), forKey: .added)
        try c.encode(removed.sorted(), forKey: .removed)
        try c.encodeIfPresent(imported, forKey: .imported)
        try encodeUnknown(unknown, to: encoder)
    }

    /// The edit as JSON, the same bytes on every device.
    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
