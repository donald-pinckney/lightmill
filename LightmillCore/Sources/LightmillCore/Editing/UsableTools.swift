/// Which of the adjustments panel's tools and controls can do something to a photo, as it's
/// edited now. The others aren't shown.
///
/// What counts is the picture each tool gets in this edit (`EditGraph.check`), not only the
/// photo: after a Color Grading tint, a gray photo has color for the tools that come next. In an
/// edit from darktable, Denoise can come after a tool that changed the noise in ways it can't follow.
public struct UsableTools: Equatable, Sendable {
    private let sceneReferred: Bool
    /// The tools that get a gray picture. For one that isn't connected, the picture is the one
    /// where it would be inserted.
    private var onGray: Set<NodeID> = []
    /// Those of `onRequest` that are on their pages.
    private var requested: Set<ToolID>
    /// What each Denoise knows of its picture's noise: the photo's own, and those in masks.
    private var noise: [NodeID: PictureType.Noise] = [:]

    /// Tools with a page's place only in an edit that uses them, or once someone has asked for
    /// them: Highlights & Shadows does the Tone Equalizer's job, more simply. The search finds
    /// them for any photo.
    static let onRequest: Set<ToolID> = [.toneEqualizer]

    /// `before` is what this photo's edit could use until now: a tool that's on its page stays
    /// there while the photo is open, also when it was just reset.
    public init(_ graph: EditGraph, photo: RenderContext, before: UsableTools? = nil) {
        sceneReferred = photo.sceneReferred
        requested = (before?.requested ?? []).union(Self.onRequest.filter { graph.uses($0) })
        var graph = graph
        let connected = EditGraph.upstream(of: .output, in: graph.links)
        let photos = Base.standardTools.map { ($0, NodeID($0)) }
        let masks = graph.masks.flatMap { mask in EditControls.maskTools.map { ($0, NodeID($0, in: mask.id)) } }
        for (tool, id) in photos + masks where !connected.contains(id) {
            var node = graph.nodes[id] ?? Node(tool: tool, priority: Base.priority(of: tool)!, settings: ToolSettings(version: 1))
            node.enabled = false
            graph.insert(node, as: id)
        }
        let light = photo.sceneReferred ? PictureType.Light.scene : .display
        let takes = graph.check(photo: PictureType(photo.isGray ? .gray(light) : .color(light))).takes
        onGray = Set(takes.filter(\.value.isGray).keys)
        for (tool, id) in photos + masks where tool == .denoise {
            noise[id] = takes[id]?.noise
            noise[id]?.through = [] // Exposure's place makes no difference to the panels.
        }
    }

    /// Whether a control changes something, whatever page it's on: a raw's edit pasted on a
    /// JPEG can have Denoise.
    public func canUse(_ control: EditControl) -> Bool {
        !(control.needsColor && onGray.contains(control.node)) && control.needsNoise.flatMap { noise[control.node]?[keyPath: $0] } != false
    }

    /// The same for a whole tool.
    public func canUse(_ tool: ToolID) -> Bool {
        guard let module = ModuleRegistry.tool(for: tool)?.init() else { return true }
        return working(module) != nil
    }

    /// The same for one of Lens Correction's corrections (a bit of `LensModule.corrections`).
    public func canUse(lensCorrection: Int32) -> Bool {
        var lens = LensModule()
        lens.corrections = lensCorrection
        return !onGray.contains(NodeID(.lensCorrection)) || lens.onGray()?.corrections == lensCorrection
    }

    /// Whether a tool does something else to its picture than in the photo's `start`. On a gray
    /// one, a change that's only to color isn't one. `graph` is the edit this was made for.
    public func isChanged(_ tool: ToolID, in graph: EditGraph, from start: EditGraph) -> Bool {
        let id = NodeID(tool)
        guard onGray.contains(id) || noise[id, default: .known] != .known else { return graph.differs(id, from: start) }
        /// The settings that do something, or nil if it does nothing.
        func used(_ graph: EditGraph) -> ToolSettings? {
            guard graph.isEnabled(id), let settings = graph.nodes[id]?.settings else { return nil }
            guard let module = try? ModuleRegistry.tool(for: tool)?.init(settings: settings) else { return settings }
            return working(module)?.settings
        }
        return used(graph) != used(start)
    }

    /// What of a tool does something to the picture it gets, or nil if nothing.
    private func working(_ module: any Tool) -> (any Tool)? {
        guard let used = onGray.contains(NodeID(type(of: module).tool)) ? module.onGray() : module else { return nil }
        return (used as? DenoiseModule).map { $0.knowing(noise[NodeID(.denoise)] ?? .known) } ?? used
    }

    /// Whether the search finds a control.
    public func finds(_ control: EditControl) -> Bool { (sceneReferred || !control.rawOnly) && canUse(control) }

    /// Whether a tool is on its group's page.
    public func shows(_ tool: ToolID) -> Bool { canUse(tool) && isRequested(tool) }

    /// Whether a control is on its group's page.
    public func shows(_ control: EditControl) -> Bool { finds(control) && isRequested(control.tool) }

    /// Whether the keyboard adjusts a control that was made the active one, maybe in another
    /// photo.
    public func canAdjust(_ control: EditControl) -> Bool { canUse(control) && isRequested(control.tool) }

    private func isRequested(_ tool: ToolID) -> Bool { !Self.onRequest.contains(tool) || requested.contains(tool) }

    /// Puts a tool that's only there on request on its page: it was chosen in the search.
    public mutating func show(_ tool: ToolID) {
        if Self.onRequest.contains(tool) { requested.insert(tool) }
    }

    /// Whether anything is on a group's page. Geometry has tools of its own, for every photo.
    public func shows(_ group: ToolGroup) -> Bool {
        group == .geometry || EditControls.all.contains { $0.group == group && shows($0) }
    }
}

extension EditGraph {
    /// Whether a tool is on, or off with settings of its own.
    func uses(_ tool: ToolID) -> Bool {
        guard let node = nodes[NodeID(tool)], !node.deleted else { return false }
        guard !node.enabled, let type = ModuleRegistry.tool(for: tool), let module = try? type.init(settings: node.settings) else { return true }
        return module.settings != type.init().settings
    }
}
