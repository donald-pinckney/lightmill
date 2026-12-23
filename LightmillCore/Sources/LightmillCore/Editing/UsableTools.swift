/// Which of the adjustments panel's tools and controls can do something to a photo, as it's
/// edited now. The others aren't shown.
///
/// What counts is the picture each tool gets in this edit (`EditGraph.check`), not only the
/// photo: after a Color Grading tint, a gray photo has color for the tools that come next.
public struct UsableTools: Equatable, Sendable {
    private let sceneReferred: Bool
    /// The tools that get a gray picture. For one that isn't connected, the picture is the one
    /// where it would be inserted.
    private var onGray: Set<NodeID> = []

    public init(_ graph: EditGraph, photo: RenderContext) {
        sceneReferred = photo.sceneReferred
        guard photo.isGray else { return } // Nothing takes a photo's color away.
        var graph = graph
        let connected = EditGraph.upstream(of: .output, in: graph.links)
        for tool in Base.standardTools where !connected.contains(NodeID(tool)) {
            var node = graph.nodes[NodeID(tool)] ?? Node(tool: tool, priority: Base.priority(of: tool)!, settings: ToolSettings(version: 1))
            node.enabled = false
            graph.insert(node, as: NodeID(tool))
        }
        let takes = graph.check(photo: PictureType(.gray(photo.sceneReferred ? .scene : .display))).takes
        onGray = Set(takes.filter(\.value.isGray).keys)
    }

    /// Whether a control changes something, whatever page it's on: a raw's edit pasted on a
    /// JPEG can have Denoise.
    public func canUse(_ control: EditControl) -> Bool { !(control.needsColor && onGray.contains(control.node)) }

    /// The same for a whole tool.
    public func canUse(_ tool: ToolID) -> Bool {
        !onGray.contains(NodeID(tool)) || ModuleRegistry.tool(for: tool)?.init().onGray() != nil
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
        guard onGray.contains(id) else { return graph.differs(id, from: start) }
        /// The settings that do something, or nil if it does nothing.
        func used(_ graph: EditGraph) -> ToolSettings? {
            guard graph.isEnabled(id), let settings = graph.nodes[id]?.settings else { return nil }
            guard let module = try? ModuleRegistry.tool(for: tool)?.init(settings: settings) else { return settings }
            return module.onGray()?.settings
        }
        return used(graph) != used(start)
    }

    /// Whether a control is on its group's page.
    public func shows(_ control: EditControl) -> Bool { (sceneReferred || !control.rawOnly) && canUse(control) }

    /// Whether anything is on a group's page. Geometry has tools of its own, for every photo.
    public func shows(_ group: ToolGroup) -> Bool {
        group == .geometry || EditControls.all.contains { $0.group == group && shows($0) }
    }
}
