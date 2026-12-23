import Foundation

extension PipelinePlan {
    /// The steps that render a graph, followed back from the output through its links. For a
    /// graph that has been resolved.
    ///
    /// Any graph renders. Where a node can't do what its links ask:
    /// - **One that's off, deleted, unknown or unreadable** passes on what it takes.
    /// - **A tool whose mask can't be used doesn't run**, and the notes say so: its change over
    ///   the whole photo would be worse than none. That's when the mask's own node is one of
    ///   those above, so that a picture arrives in its place; and for a tool that moves
    ///   pixels, where before and after can't be mixed. For a mask that someone switched off or
    ///   deleted there's no note: they asked for it.
    /// - **A mask where a picture belongs** stands for the picture it was made from. For a
    ///   gradient that's the photo.
    /// - **An input with no link** takes the photo.
    ///
    /// On a gray picture, tools run without what only changes color (`EditModule.onGray`), or
    /// not at all. That's not in the notes: every edit from a color photo has some.
    ///
    /// Warps that follow one another become one step (`WarpChain`), so the photo is resampled
    /// once.
    ///
    /// - Parameters:
    ///   - warp: a region's (`PreparedRegion.warp`), to run right after Denoise if that comes
    ///     before all geometry, and first of all if not.
    ///   - types, tool: every tool there is.
    package init(_ given: EditGraph, sceneReferred: Bool, isGray: Bool = false, camera: CameraInfo?, warp: PixelWarp? = nil,
         types: [ToolID: ToolType] = ToolType.standard,
         tool: (ToolID) -> (any Tool.Type)? = { ModuleRegistry.tool(for: $0) }) {
        var graph = given
        let instances = graph.darktableInstances(graph.path())
        func instance(_ id: NodeID) -> ModuleInstanceID {
            id == .blueMapping ? ModuleInstanceID(operation: "colorin")
                : graph.nodes[id]!.imported?.item?.instance ?? instances[id] ?? ModuleInstanceID(operation: graph.nodes[id]!.tool.rawValue)
        }

        // What runs, and as what. The rest is switched off, in this copy of the graph.
        var running: [NodeID: (module: any EditModule, type: ToolType)] = [:], read: [NodeID: any Tool] = [:]
        for id in EditGraph.upstream(of: .output, in: graph.links) {
            guard let node = graph.nodes[id], node.isOn else { continue }
            if let type = types[node.tool], let module = try? tool(node.tool)?.init(settings: node.settings) {
                running[id] = ((module as? LensModule)?.forPhoto(camera) ?? module, type)
                read[id] = module
            } else {
                graph.nodes[id]!.enabled = false
            }
        }
        var notes = given.notes(camera: camera, read: read)
        var types = types
        if let warp {
            let still = graph.path().prefix { running[$0]?.type.movesPixels != true }
            graph.insertRegion(after: still.last { running[$0]?.module is DenoiseModule } ?? .photo)
            types[.region] = ToolType(movesPixels: true)
            running[.region] = (RegionWarp(warp), types[.region]!)
        }
        let links = graph.links, masked = links.filter { $0.input == Link.mask }.map(\.to)
        let light = sceneReferred ? PictureType.Light.scene : .display, photo = PictureType(isGray ? .gray(light) : .color(light))
        var checked = graph.check(photo: photo, tools: types)
        // Those that someone switched off, and what works through them.
        var switchedOff = Set(given.nodes.filter { !$0.value.isOn }.keys)
        while case let through = links.filter({ $0.input == Link.mask && switchedOff.contains($0.from) }).map(\.to), !switchedOff.isSuperset(of: through) {
            switchedOff.formUnion(through)
        }
        while true {
            let unusable = Set(checked.problems.filter { $0.kind == .pictureForMask }.map(\.node).filter { running[$0] != nil }
                + masked.filter { running[$0]?.type.movesPixels == true })
            if unusable.isEmpty { break }
            for id in unusable.sorted() {
                running[id] = nil
                graph.nodes[id]!.enabled = false
                if switchedOff.contains(id) { continue }
                notes.append(RenderNote(instance: instance(id), kind: .moduleMissing, detail: localized("its mask can't be used; skipped")))
            }
            // Those after it get something else now.
            checked = graph.check(photo: photo, tools: types)
        }
        var moves: [NodeID: (undo: [NodeID], apply: [NodeID])] = [:]
        for case let (id, .maskInAnotherFrame(undo, apply)) in checked.problems.map({ ($0.node, $0.kind) }) { moves[id] = (undo, apply) }

        let inputs = Dictionary(grouping: links, by: \.to).mapValues { Dictionary($0.map { ($0.input, $0.from) }, uniquingKeysWith: min) }
        var steps: [NodeID: PipelineStep] = [:], order: [NodeID] = [], geometry: [NodeID: PipelineStep] = [:]
        var results: [NodeID: NodeID] = [.photo: .photo]

        /// The node whose step makes what this one gives, once that step and those before it
        /// are there.
        func result(_ id: NodeID) -> NodeID {
            if let known = results[id] { return known }
            results[id] = .photo // For a cycle, which a resolved graph doesn't have.
            let image = inputs[id]?[Link.image], mask = inputs[id]?[Link.mask]
            guard let (module, type) = running[id] else {
                results[id] = image.map(picture) ?? mask.map(result) ?? .photo
                return results[id]!
            }
            let opacity = graph.nodes[id]!.opacity
            var step = PipelineStep(instance: instance(id), module: module, opacity: opacity < 1 ? opacity : nil, node: id,
                                    type: checked.types[id]!, makesMask: type.gives == .mask)
            if image == nil, let mask, type.changesMasks {
                step.image = result(mask)
            } else {
                step.image = type.isDrawn ? .photo : (image ?? mask).map(picture) ?? .photo
                if (steps[step.image]?.type ?? photo).isGray {
                    guard let gray = module.onGray() else {
                        results[id] = step.image
                        return step.image
                    }
                    step.module = gray
                }
                if let mask {
                    let (undo, apply) = moves[id] ?? ([], []), frame = steps[step.image]?.type.frame ?? []
                    step.mask = PipelineStep.MaskInput(node: result(mask), shared: frame.dropLast(apply.count), undo: undo, apply: apply)
                    if steps[step.mask!.node]?.type.pixels != .mask { // Only in a cycle.
                        results[id] = step.image
                        return step.image
                    }
                }
            }
            if type.movesPixels { geometry[id] = PipelineStep(instance: step.instance, module: step.module, opacity: nil) }
            if let before = steps[step.image], let joined = WarpChain.joining(before, step) { step = joined }
            steps[id] = step
            order.append(id)
            results[id] = id
            return id
        }
        /// The same for a picture: a mask stands for the one it was made from.
        func picture(_ id: NodeID) -> NodeID {
            var at = result(id)
            while let step = steps[at], step.type.pixels == .mask { at = step.image }
            return at
        }

        // Without those that only a joined step or a mask's picture needed.
        let output = inputs[.output]?[Link.image].map(picture) ?? .photo
        self.init(steps: Self.needed(for: output, of: order.map { steps[$0]! }), notes: notes, geometry: geometry)
    }

    // MARK: Masks in another frame

    /// How a mask comes to lie on the picture it's for: looked up once, through everything
    /// that only one of them has been through. Nil if it does already. Outside of what the
    /// mask was made on, it leads nowhere in the mask.
    ///
    /// - Parameter photo: the size of what the steps start from, which every frame begins with.
    package func move(_ input: PipelineStep.MaskInput, photo: (width: Int, height: Int), context: RenderContext) -> PixelWarp? {
        guard !input.undo.isEmpty || !input.apply.isEmpty else { return nil }
        var size = photo
        _ = through(input.shared, size: &size, context: context)
        let shared = size
        let undo = through(input.undo.reversed(), size: &size, context: context)
        size = shared
        let apply = through(input.apply, size: &size, context: context)
        return PixelWarp(width: size.width, height: size.height) { x, y in
            var p = (x: x, y: y)
            for step in apply.reversed() { p = step.input(p) }
            for step in undo { p = step.output(p) }
            return WarpSample(p)
        }
    }

    /// The geometry of these nodes, one after the other on a picture of this size, which
    /// becomes the size after them.
    func through(_ nodes: [NodeID], size: inout (width: Int, height: Int), context: RenderContext) -> [PixelGeometry] {
        nodes.compactMap { node in
            guard let step = geometry[node]?.geometry(inputWidth: size.width, inputHeight: size.height, context: context) else { return nil }
            size = step.outputSize ?? size
            return step
        }
    }

    /// The mask, if it's a gradient: drawn right where the picture is that it's for. Nil if it's
    /// made from a picture, or through another mask.
    package func drawn(_ input: PipelineStep.MaskInput, photo: (width: Int, height: Int), context: RenderContext) -> DrawnMask? {
        guard let step = steps.first(where: { $0.node == input.node }), let tool = step.drawn else { return nil }
        // Its frame is the photo's, so there's nothing to undo.
        var size = photo
        let moves = through(input.apply, size: &size, context: context)
        var gradient = tool.gradient(width: photo.width, height: photo.height, part: context.photoPart)
        gradient.opacity = step.opacity ?? 1
        if moves.contains(where: { if case .warp = $0 { true } else { false } }) {
            return DrawnMask(gradient: gradient, width: size.width, height: size.height, warp: move(input, photo: photo, context: context))
        }
        return DrawnMask(gradient: gradient.moved { x, y in moves.reversed().reduce((x: x, y: y)) { $1.input($0) } }, width: size.width, height: size.height)
    }

    /// The mask moved so, and 0 outside of what it was made on.
    package func moved(_ mask: ImageBuffer, _ input: PipelineStep.MaskInput, photo: (width: Int, height: Int), context: RenderContext) -> ImageBuffer {
        move(input, photo: photo, context: context).map(mask.warped) ?? mask
    }
}

extension Pipeline {
    /// What makes a node's mask, and how that comes to lie on the finished photo. Also for a mask
    /// that no tool uses yet. Nil if the node gives none, because it's off, say.
    package static func plan(maskOf node: NodeID, _ graph: EditGraph, context: RenderContext, warp: PixelWarp?,
                             planning: Planning) -> (plan: PipelinePlan, input: PipelineStep.MaskInput)? {
        // A tool that takes the finished photo and that mask. It never runs.
        var graph = graph
        let last = graph.path().last ?? .photo, user = NodeID("mask_user")
        graph.nodes[user] = Node(tool: .sharpening, priority: 0, settings: SharpenModule().settings)
        graph.links = graph.links.subtracting([Link(from: last, to: .output)])
            .union([Link(from: last, to: user), Link(from: node, to: user, input: Link.mask), Link(from: user, to: .output)])
        let plan = planning(graph, context, warp)
        guard let step = plan.steps.last, step.node == user, let input = step.mask else { return nil }
        return (plan.upTo(input.node), input)
    }

    /// A node's mask as it lies on the finished photo, for showing where it is: the first of each
    /// pixel's four numbers, 0…1. Nil if the node gives none, because it's off, say.
    ///
    /// - Parameter warp: a region's (`PreparedRegion.warp`), in place of the edit's own warps.
    public static func mask(of node: NodeID, photo: ImageBuffer, warp: PixelWarp? = nil, graph: EditGraph, context: RenderContext = RenderContext(),
                            planning: Planning = { plan($0, for: $1, warp: $2) }) -> ImageBuffer? {
        guard let (plan, input) = plan(maskOf: node, graph, context: context, warp: warp, planning: planning) else { return nil }
        let size = (photo.width, photo.height)
        return plan.drawn(input, photo: size, context: context)?.image()
            ?? plan.moved(render(photo, plan: plan, context: context).image, input, photo: size, context: context)
    }
}

private extension ToolID { static let region = ToolID("region") }
private extension NodeID { static let region = NodeID(.region) }

extension EditGraph {
    /// Puts the place for a region's warp after a node on the path, or after the photo.
    fileprivate mutating func insertRegion(after before: NodeID) {
        let path = [.photo] + path() + [.output]
        let after = path[path.firstIndex(of: before)! + 1]
        nodes[.region] = Node(tool: .region, priority: 0, settings: ToolSettings(version: 1))
        links = links.subtracting([Link(from: before, to: after)]).union([Link(from: before, to: .region), Link(from: .region, to: after)])
    }
}

/// A region's warp, which does what the edit's own warps would.
struct RegionWarp: EditModule {
    static let displayName = WarpChain.displayName
    var warp = PixelWarp(width: 0, height: 0) { x, y in WarpSample((x, y)) }
    /// Two warps can't be compared, so each is another one.
    private let id = UUID()

    init() {}
    init(_ warp: PixelWarp) { self.warp = warp }

    func process(_ image: inout ImageBuffer, context: RenderContext) { image = image.warped(warp) }
    static func == (a: RegionWarp, b: RegionWarp) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
