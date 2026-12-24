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

    /// A new one in the middle of what's on screen, to be dragged from there: a linear gradient
    /// that's strongest at the top, or a circle.
    public init(placing tool: ToolID, on photo: PhotoOnScreen) {
        let middle = photo.view / 2, shown = SIMD2(min(photo.size.x, photo.view.x), min(photo.size.y, photo.view.y))
        let half = tool == .linearGradient ? SIMD2(0, shown.y * 0.2) : .zero, reach = tool == .linearGradient ? half : SIMD2(min(shown.x, shown.y) * 0.3, 0)
        self.init(drawing: tool, from: photo.onPhoto(middle - half), to: photo.onPhoto(middle + reach), proportions: photo.proportions)
    }

    /// Whether a point of the view is inside of a radial one.
    func isInside(_ point: SIMD2<Double>, on photo: PhotoOnScreen) -> Bool {
        guard case .radial(let radial) = self else { return false }
        return length(Ellipse(radial, photo.proportions).place(photo.onPhoto(point))) < 1
    }

    /// Whether the view shows nothing but the inside of a radial one.
    func fills(_ photo: PhotoOnScreen) -> Bool {
        [SIMD2(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)].allSatisfy { isInside($0 * photo.view, on: photo) }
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
            case .rotation: radial.turn(by: angle(b - ellipse.center) - angle(a - ellipse.center))
            case .feather: radial.feather = min(max(radial.feather - Float(length(to) - length(from)), 0), 1)
            case .start, .end, .line: break
            }
            return .radial(radial.sized())
        }
    }

    /// After two fingers went from `a` to `b`: a radial one moved, resized and turned with them.
    func pinched(from a: [SIMD2<Double>], to b: [SIMD2<Double>], proportions: SIMD2<Double>) -> MaskShape {
        guard case .radial(var radial) = self else { return self }
        let from = a[1] - a[0], to = b[1] - b[0], scale = length(to) / max(length(from), 1e-6), turn = angle(to) - angle(from)
        let c = cos(turn), s = sin(turn), center = SIMD2<Double>(radial.center) * proportions - (a[0] + a[1]) / 2
        let turned = SIMD2(center.x * c + center.y * s, center.y * c - center.x * s)
        radial.center = SIMD2<Float>(((b[0] + b[1]) / 2 + turned * scale) / proportions)
        radial.radius *= Float(scale)
        radial.turn(by: turn)
        return .radial(radial.sized())
    }
}

private extension RadialGradientModule {
    mutating func turn(by angle: Double) { rotation = Float(remainder(Double(rotation) + angle * 180 / .pi, 360)) }

    /// With something of it left to take hold of.
    func sized() -> Self {
        var sized = self
        sized.radius = SIMD2(max(radius.x, MaskShape.smallest), max(radius.y, MaskShape.smallest))
        return sized
    }
}

/// Counterclockwise from the x axis, as seen: y is down.
private func angle(_ v: SIMD2<Double>) -> Double { atan2(-v.y, v.x) }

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

/// A drag on the photo that moves a mask's handle, or draws a new mask; or two fingers on a mask. It
/// moves the handle by as much as the pointer moves, so nothing jumps when it's taken hold of beside
/// its middle, and a finger beside it doesn't cover it.
public struct MaskDrag: Sendable {
    public let mask: NodeID
    private enum Kind { case moving(MaskHandle, of: MaskShape), pinching(MaskShape), drawing(ToolID) }
    private let kind: Kind
    /// Where the drag began, on the photo and in the view: a point for each finger.
    private let start: [SIMD2<Double>], press: [SIMD2<Double>]
    private var hasBegun = false

    /// A press on a handle.
    init(_ handle: MaskHandle, of mask: NodeID, shape: MaskShape, at press: SIMD2<Double>, on photo: PhotoOnScreen) {
        (self.mask, kind, self.press, start) = (mask, .moving(handle, of: shape), [press], [photo.onPhoto(press)])
    }

    /// A press that will draw a new mask.
    public init(drawing tool: ToolID, at press: SIMD2<Double>, on photo: PhotoOnScreen) {
        (mask, kind, self.press, start) = (.random(tool), .drawing(tool), [press], [photo.onPhoto(press)])
    }

    /// A press on a mask: on the handle that's nearest. A finger also takes a radial mask by its
    /// inside, to move it, and two fingers on it or around it move, resize and turn it. Nil if the
    /// press is for the photo. Fingers are, inside of a mask, when its edge is nowhere to be seen:
    /// the photo has to be moved and zoomed out somehow.
    public init?(_ press: [SIMD2<Double>], of mask: NodeID, shape: MaskShape, on photo: PhotoOnScreen, for pointer: MaskOutline.Pointer) {
        let middle = press.reduce(.zero, +) / Double(max(press.count, 1))
        let isInside = pointer == .finger && shape.isInside(middle, on: photo) && !shape.fills(photo)
        guard let handle = MaskOutline(shape, on: photo, for: pointer).handle(at: middle) ?? (isInside ? .center : nil) else { return nil }
        switch (press.count, shape) {
        case (1, _): kind = .moving(handle, of: shape)
        case (2, .radial) where !shape.fills(photo): kind = .pinching(shape)
        default: return nil
        }
        (self.mask, self.press, start) = (mask, press, press.map(photo.onPhoto))
    }

    /// What it has hold of. Nil for a new mask, and for two fingers, which have all of it.
    public var handle: MaskHandle? { if case .moving(let handle, _) = kind { handle } else { nil } }

    /// The mask with the pointer at a point of the view. Nil until it has moved a little: a click
    /// changes nothing.
    public mutating func shape(at pointer: SIMD2<Double>, on photo: PhotoOnScreen) -> MaskShape? { shape(at: [pointer], on: photo) }

    /// The same with as many fingers as it began with.
    public mutating func shape(at pointers: [SIMD2<Double>], on photo: PhotoOnScreen) -> MaskShape? {
        hasBegun = hasBegun || zip(pointers, press).contains { length($0 - $1) >= 3 }
        guard hasBegun, pointers.count == start.count else { return nil }
        let points = pointers.map(photo.onPhoto)
        switch kind {
        case .moving(let handle, let shape): return shape.dragged(handle, from: start[0], to: points[0], proportions: photo.proportions)
        case .pinching(let shape): return shape.pinched(from: start, to: points, proportions: photo.proportions)
        case .drawing(let tool): return MaskShape(drawing: tool, from: start[0], to: points[0], proportions: photo.proportions)
        }
    }
}
