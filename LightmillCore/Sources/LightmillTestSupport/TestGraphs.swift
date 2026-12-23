import Foundation
import LightmillCore

/// Stands in for real masks, which come later: how bright the picture is, averaged over
/// `radius` pixels each way, as a soft step around `threshold`.
public struct BrightnessMask: Tool {
    public static let displayName = "Test mask"
    public static let tool = ToolID(rawValue: "test_mask")
    public static let format: [ToolSetting<Self>] = [.number("threshold", \.threshold), .number("radius", \.radius)]
    public var threshold: Float = 0.2, radius: Float = 0

    public init() {}
    public init(threshold: Float, radius: Float = 0) { (self.threshold, self.radius) = (threshold, radius) }

    public func reach(longEdge: Float) -> Int { Int(radius) }
    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        let (w, h, r) = (image.width, image.height, Int(radius))
        var light = (0..<w * h).map { image.pixels[4 * $0 + 1] }
        func average(_ count: Int, _ step: Int, _ start: (Int) -> Int, _ lines: Int) {
            let from = light
            for line in 0..<lines {
                for i in 0..<count {
                    let near = max(0, i - r)...min(count - 1, i + r)
                    light[start(line) + i * step] = near.reduce(0) { $0 + from[start(line) + $1 * step] } / Float(near.count)
                }
            }
        }
        if r > 0 { average(w, 1, { $0 * w }, h); average(h, w, { $0 }, w) }
        // Only the first of a pixel's numbers is the mask; the rest are never read.
        image.pixels = light.flatMap { [$0 / ($0 + threshold), .nan, .nan, .nan] }
    }
}

/// The other half of a mask.
public struct InverseMask: Tool {
    public static let displayName = "Test inverse"
    public static let tool = ToolID(rawValue: "test_feather")
    public static let format: [ToolSetting<Self>] = []

    public init() {}

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        for i in stride(from: 0, to: image.pixels.count, by: 4) { image.pixels[i] = 1 - image.pixels[i] }
    }
}

/// Graphs with those masks, for testing the CPU's and the GPU's renders.
public enum TestGraphs {
    static let masks: [ToolID: any Tool.Type] = [BrightnessMask.tool: BrightnessMask.self, InverseMask.tool: InverseMask.self]
    public static let types = ToolType.standard.merging([BrightnessMask.tool: ToolType(gives: .mask), InverseMask.tool: ToolType(changesMasks: true)]) { a, _ in a }

    public static func plan(_ graph: EditGraph, _ context: RenderContext) -> PipelinePlan {
        PipelinePlan(graph, sceneReferred: context.sceneReferred, isGray: context.isGray, camera: context.camera, types: types) { masks[$0] ?? ModuleRegistry.tool(for: $0) }
    }

    public static func node(_ tool: any Tool) -> Node {
        Node(tool: type(of: tool).tool, priority: Base.priority(of: type(of: tool).tool) ?? 0, settings: tool.settings)
    }

    /// These tools on, in the standard order.
    public static func graph(_ tools: [any Tool]) -> EditGraph {
        EditGraph(nodes: Dictionary(uniqueKeysWithValues: tools.map { (NodeID(type(of: $0).tool), node($0)) }))
    }

    /// `graph` with a mask made from what `source` gives, on `node`.
    public static func masking(_ node: NodeID, from source: NodeID, _ mask: BrightnessMask = BrightnessMask(), in graph: EditGraph) -> EditGraph {
        var graph = graph
        graph.nodes["mask"] = self.node(mask)
        graph.connect(source, "mask")
        graph.connect("mask", node, Link.mask)
        return graph
    }

    /// Up to ten of these tools, linked in any way: in cycles too.
    public static func random(_ tools: [any Tool], _ random: inout SeededRandom) -> EditGraph {
        var graph = EditGraph()
        let ids = (0..<Int.random(in: 1...10, using: &random)).map { NodeID("n\($0)") }
        for id in ids {
            graph.nodes[id] = node(tools.randomElement(using: &random)!)
            graph.nodes[id]!.enabled = Int.random(in: 0..<8, using: &random) > 0
            graph.nodes[id]!.opacity = Bool.random(using: &random) ? 1 : 0.5
        }
        // Mostly from earlier ones, and mostly a mask where one belongs.
        graph.links = Set(ids.indices.flatMap { i -> [Link] in
            [Link.image, Link.mask].filter { _ in Int.random(in: 0..<5, using: &random) > 0 }.map { input in
                let masks = ids[..<i].filter { types[graph.nodes[$0]!.tool]!.gives == .mask || types[graph.nodes[$0]!.tool]!.changesMasks }, earlier = input == Link.mask && !masks.isEmpty ? masks : [i > 0 ? ids[i - 1] : .photo]
                let from = (Int.random(in: 0..<10, using: &random) == 0 ? ids : earlier).randomElement(using: &random)!
                return Link(from: from, to: ids[i], input: input)
            } + (graph.nodes[ids[i]]!.tool == .mix ? [
                Link(from: (Int.random(in: 0..<10, using: &random) == 0 ? ids : ([.photo] + ids[..<i]).dropLast().suffix(2) + [.photo]).randomElement(using: &random)!, to: ids[i], input: Link.over),
            ] : [])
        } + [Link(from: ids.last!, to: .output)])
        return graph
    }

    /// The four tools that move pixels.
    public static func geometry(lens: LensModule) -> [any Tool] { [lens, turned, FlipModule(orientation: 6), cropped] }

    /// These in every order.
    public static func orders(_ ids: [NodeID]) -> [[NodeID]] {
        ids.isEmpty ? [[]] : ids.flatMap { first in orders(ids.filter { $0 != first }).map { [first] + $0 } }
    }

    public static let bright: ExposureModule = { var e = ExposureModule(); e.exposure = 1.5; return e }()
    public static let cropped: CropModule = { var c = CropModule(); c.left = 0.1; c.top = 0.2; return c }()
    public static let turned: RotatePerspectiveModule = {
        var m = RotatePerspectiveModule()
        m.rotation = 5; m.lensShiftV = 0.1; m.shear = 0.02
        m.cropLeft = 0.12; m.cropRight = 0.9; m.cropTop = 0.1; m.cropBottom = 0.85
        return m
    }()
}

extension NodeID: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self.init(value) }
}

public extension EditGraph {
    /// Takes a link to its input, in place of the one there.
    mutating func connect(_ from: NodeID, _ to: NodeID, _ input: String = Link.image) {
        links = links.filter { !($0.to == to && $0.input == input) }.union([Link(from: from, to: to, input: input)])
    }

    /// Puts nodes in this order, from `start` to `output`, as someone would by hand.
    mutating func rewire(_ order: [NodeID], from start: NodeID = .photo, to output: NodeID = .output) {
        for (from, to) in zip([start] + order, order + [output]) { connect(from, to) }
    }
}

public extension EditGraph {
    /// Branches off after `start`, through these tools (`mix0`, `mix1`…), and mixes that back in
    /// right after `under` on the path.
    mutating func branch(_ tools: [any Tool], from start: NodeID, after under: NodeID, _ mode: MixModule.Mode = .normal, opacity: Float = 1, as mix: NodeID = "mix") {
        let path = path() + [.output], next = under == .photo ? path[0] : path[path.firstIndex(of: under)! + 1]
        nodes[mix] = TestGraphs.node(MixModule(mode))
        nodes[mix]!.opacity = opacity
        connect(under, mix)
        connect(mix, next)
        var last = start
        for (i, tool) in tools.enumerated() {
            let id = NodeID("\(mix)\(i)")
            nodes[id] = TestGraphs.node(tool)
            connect(last, id)
            last = id
        }
        connect(last, mix, Link.over)
    }
}
