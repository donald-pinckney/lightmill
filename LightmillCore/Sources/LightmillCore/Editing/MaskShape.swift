import Foundation

/// What of a mask is taken hold of on the photo, to change its shape.
public enum MaskHandle: Hashable, Sendable {
    /// A linear gradient's two ends, which turn and stretch it, and the line between them, which
    /// moves it. The mask is strongest at its start.
    case start, end, line
    /// A radial one's middle, which moves it, and its edge, which resizes it.
    case center, edge
    /// Where one of its axes meets the edge, to stretch it along that axis: 0 and 2 are the first
    /// one's ends, 1 and 3 the second's.
    case side(Int)
    case rotation
    /// The ring where its soft edge begins.
    case feather
}

/// A gradient mask's shape, and what dragging its handles does to it.
///
/// Points here are in fractions of the photo's long edge, from the top left corner of the photo as
/// decoded, so that a length is the same in every direction.
public enum MaskShape: Equatable, Sendable {
    case linear(LinearGradientModule), radial(RadialGradientModule)

    /// A mask's in an edit. Nil if it isn't there, or not a gradient.
    public init?(of mask: NodeID, in graph: EditGraph) {
        guard let node = graph.nodes[mask], !node.deleted else { return nil }
        if node.tool == .linearGradient { self = .linear(graph.settings(LinearGradientModule.self, of: mask)) }
        else if node.tool == .radialGradient { self = .radial(graph.settings(RadialGradientModule.self, of: mask)) }
        else { return nil }
    }

    /// The one that a drag draws: a linear gradient that's strongest where the drag began, or a
    /// circle around there.
    init(drawing tool: ToolID, from a: SIMD2<Double>, to b: SIMD2<Double>, proportions: SIMD2<Double>) {
        if tool == .linearGradient {
            var linear = LinearGradientModule()
            (linear.start, linear.end) = (SIMD2(a / proportions), SIMD2(b / proportions))
            self = .linear(linear)
        } else {
            var radial = RadialGradientModule()
            (radial.center, radial.radius) = (SIMD2(a / proportions), SIMD2(repeating: max(Float(length(b - a)), Self.smallest)))
            self = .radial(radial)
        }
    }

    /// Sets the mask to it, and adds the mask if it's new.
    public func write(to mask: NodeID, in graph: inout EditGraph) {
        switch self {
        case .linear(let linear): graph.update(linear, of: mask)
        case .radial(let radial): graph.update(radial, of: mask)
        }
    }

    /// The smallest radius a drag makes. One of 0 has no inside, and nothing to take hold of.
    static let smallest: Float = 0.005

    /// After dragging a handle from `a` to `b`.
    func dragged(_ handle: MaskHandle, from a: SIMD2<Double>, to b: SIMD2<Double>, proportions: SIMD2<Double>) -> MaskShape {
        let moved = SIMD2<Float>((b - a) / proportions)
        switch self {
        case .linear(var linear):
            if handle != .end { linear.start += moved }
            if handle != .start { linear.end += moved }
            return .linear(linear)
        case .radial(var radial):
            let ellipse = Ellipse(radial, proportions), from = ellipse.place(a), to = ellipse.place(b)
            switch handle {
            case .center: radial.center += moved
            case .edge: radial.radius *= Float(length(to) / max(length(from), 1e-6))
            case .side(let i):
                let axis = i % 2, sign: Float = i < 2 ? 1 : -1
                radial.radius[axis] += sign * Float(to[axis] - from[axis]) * radial.radius[axis]
            case .rotation:
                func angle(_ p: SIMD2<Double>) -> Double { atan2(ellipse.center.y - p.y, p.x - ellipse.center.x) * 180 / .pi }
                radial.rotation = Float(remainder(Double(radial.rotation) + angle(b) - angle(a), 360))
            case .feather: radial.feather = min(max(radial.feather - Float(length(to) - length(from)), 0), 1)
            case .start, .end, .line: break
            }
            radial.radius = SIMD2(max(radial.radius.x, Self.smallest), max(radial.radius.y, Self.smallest))
            return .radial(radial)
        }
    }
}

/// A radial gradient's ellipse, in fractions of the photo's long edge.
struct Ellipse {
    let center: SIMD2<Double>
    /// From the middle to where each axis meets the edge.
    let axes: (SIMD2<Double>, SIMD2<Double>)

    init(_ radial: RadialGradientModule, _ proportions: SIMD2<Double>) {
        let angle = Double(radial.rotation) * .pi / 180, c = cos(angle), s = sin(angle)
        center = SIMD2<Double>(radial.center) * proportions
        axes = (SIMD2(c, -s) * Double(radial.radius.x), SIMD2(s, c) * Double(radial.radius.y))
    }

    /// A point of it: (0, 0) is its middle, and (1, 0) where its first axis meets the edge.
    func point(_ x: Double, _ y: Double) -> SIMD2<Double> { center + axes.0 * x + axes.1 * y }

    /// The other way round.
    func place(_ point: SIMD2<Double>) -> SIMD2<Double> {
        func along(_ axis: SIMD2<Double>) -> Double { dot(point - center, axis) / max(dot(axis, axis), 1e-12) }
        return SIMD2(along(axes.0), along(axes.1))
    }
}

func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }
func length(_ v: SIMD2<Double>) -> Double { dot(v, v).squareRoot() }

/// A drag on the photo that moves a mask's handle, or draws a new mask. It moves the handle by as
/// much as the pointer moves, so nothing jumps when it's taken hold of beside its middle.
public struct MaskDrag: Sendable {
    public let mask: NodeID
    private enum Kind { case moving(MaskHandle, of: MaskShape), drawing(ToolID) }
    private let kind: Kind
    /// Where the drag began, on the photo and in the view.
    private let start: SIMD2<Double>, press: SIMD2<Double>
    private var hasBegun = false

    /// A press on a handle.
    public init(_ handle: MaskHandle, of mask: NodeID, shape: MaskShape, at press: SIMD2<Double>, on photo: PhotoOnScreen) {
        (self.mask, kind, self.press, start) = (mask, .moving(handle, of: shape), press, photo.onPhoto(press))
    }

    /// A press that will draw a new mask.
    public init(drawing tool: ToolID, at press: SIMD2<Double>, on photo: PhotoOnScreen) {
        (mask, kind, self.press, start) = (.random(tool), .drawing(tool), press, photo.onPhoto(press))
    }

    /// The mask with the pointer at a point of the view. Nil until it has moved a little: a click
    /// changes nothing.
    public mutating func shape(at pointer: SIMD2<Double>, on photo: PhotoOnScreen) -> MaskShape? {
        hasBegun = hasBegun || length(pointer - press) >= 3
        guard hasBegun else { return nil }
        let point = photo.onPhoto(pointer)
        switch kind {
        case .moving(let handle, let shape): return shape.dragged(handle, from: start, to: point, proportions: photo.proportions)
        case .drawing(let tool): return MaskShape(drawing: tool, from: start, to: point, proportions: photo.proportions)
        }
    }
}
