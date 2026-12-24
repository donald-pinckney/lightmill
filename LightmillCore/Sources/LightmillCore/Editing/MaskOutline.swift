import Foundation

/// Where the points of a photo are in the view that shows it: through its edit's crop,
/// straightening, turns and lens correction, then through the view's zoom.
public struct PhotoOnScreen: Sendable {
    private let map: PointMap
    /// The finished photo in the view.
    private let origin, size: SIMD2<Double>
    /// The photo's width and height in its long edges.
    let proportions: SIMD2<Double>

    /// - Parameter view: the view's size.
    public init(_ map: PointMap, _ viewport: Viewport, in view: SIMD2<Double>) {
        self.map = map
        size = viewport.displayedSize(map.finished, in: view)
        origin = (view - size) / 2 + viewport.pan
        proportions = map.photo / map.photo.max()
    }

    /// The photo's point there, in fractions of its long edge.
    func onPhoto(_ point: SIMD2<Double>) -> SIMD2<Double> {
        // A photo that isn't shown is a point.
        map.onPhoto((point - origin) / SIMD2(max(size.x, 1e-6), max(size.y, 1e-6))) * proportions
    }

    /// Nil for a point that's nowhere on screen, or that only seems to be: far outside of the
    /// photo, a lens's distortion folds over.
    func onScreen(_ point: SIMD2<Double>) -> SIMD2<Double>? {
        guard let finished = map.onFinished(point / proportions), length(map.onPhoto(finished) * proportions - point) < 1e-3 else { return nil }
        return origin + finished * size
    }
}

/// A mask's handles and lines over the photo, in the view's points.
public struct MaskOutline: Equatable, Sendable {
    public struct Knob: Equatable, Sendable {
        public let handle: MaskHandle
        public let point: SIMD2<Double>
    }

    public struct Line: Equatable, Sendable {
        /// What a drag of it moves. Nil for one that only shows where the mask begins or ends.
        public let handle: MaskHandle?
        public let points: [SIMD2<Double>]
    }

    public private(set) var knobs: [Knob] = []
    public private(set) var lines: [Line] = []

    /// How far from the pointer a knob, or a line, can be taken hold of.
    static let reach = (knob: 11.0, line: 6.0)

    public init(_ shape: MaskShape, on photo: PhotoOnScreen) {
        switch shape {
        case .linear(let linear): add(linear, photo)
        case .radial(let radial): add(radial, photo)
        }
    }

    private mutating func add(_ handle: MaskHandle, at point: SIMD2<Double>?) {
        if let point { knobs.append(Knob(handle: handle, point: point)) }
    }

    /// In pieces where some of it is nowhere on screen.
    private mutating func add(_ handle: MaskHandle?, through points: [SIMD2<Double>?]) {
        for piece in points.split(separator: nil) where piece.count > 1 { lines.append(Line(handle: handle, points: piece.map { $0! })) }
    }

    private mutating func add(_ linear: LinearGradientModule, _ photo: PhotoOnScreen) {
        let start = SIMD2<Double>(linear.start) * photo.proportions, end = SIMD2<Double>(linear.end) * photo.proportions
        func points(_ count: Int, _ point: (Double) -> SIMD2<Double>) -> [SIMD2<Double>?] { (0...count).map { photo.onScreen(point(Double($0) / Double(count))) } }
        add(.start, at: photo.onScreen(start))
        add(.end, at: photo.onScreen(end))
        add(.line, at: photo.onScreen((start + end) / 2))
        add(.line, through: points(16) { start + (end - start) * $0 })
        // Across each end, where the mask is all there and where it's gone.
        let distance = length(end - start)
        guard distance > 0 else { return }
        let across = SIMD2(start.y - end.y, end.x - start.x) / distance
        for point in [start, end] { add(nil, through: points(40) { point + across * ($0 * 3 - 1.5) }) }
    }

    private mutating func add(_ radial: RadialGradientModule, _ photo: PhotoOnScreen) {
        let ellipse = Ellipse(radial, photo.proportions), sides = [(1.0, 0.0), (0.0, 1.0), (-1.0, 0.0), (0.0, -1.0)].map { photo.onScreen(ellipse.point($0.0, $0.1)) }
        func ring(_ size: Double) -> [SIMD2<Double>?] {
            (0...72).map { let angle = Double($0) * .pi / 36; return photo.onScreen(ellipse.point(size * cos(angle), size * sin(angle))) }
        }
        let center = photo.onScreen(ellipse.center)
        add(.center, at: center)
        for (i, side) in sides.enumerated() { add(.side(i), at: side) }
        add(.edge, through: ring(1))
        guard let center else { return }
        // The ring stays apart from the middle and from the edge, so that it can always be taken
        // hold of.
        let radius = max(sides.compactMap { $0.map { length($0 - center) } }.min() ?? 0, 1)
        let inner = min(max(1 - Double(radial.feather), min(16 / radius, 0.5)), 1 - min(10 / radius, 0.5))
        add(.feather, at: photo.onScreen(ellipse.point(inner * 0.5.squareRoot(), inner * 0.5.squareRoot())))
        add(.feather, through: ring(inner))
        // The handle that turns it is a little further out than the last side.
        if let top = sides[3], length(top - center) > 0 {
            let knob = top + (top - center) / length(top - center) * 24
            add(.rotation, at: knob)
            add(nil, through: [top, knob])
        }
    }

    /// What a press there takes hold of: the nearest knob within reach, or else the nearest line.
    public func handle(at point: SIMD2<Double>) -> MaskHandle? {
        func nearest(_ all: [(MaskHandle, Double)], _ reach: Double) -> MaskHandle? { all.filter { $0.1 <= reach }.min { $0.1 < $1.1 }?.0 }
        return nearest(knobs.map { ($0.handle, length($0.point - point)) }, Self.reach.knob)
            ?? nearest(lines.compactMap { line in line.handle.map { ($0, Self.distance(from: point, to: line.points)) } }, Self.reach.line)
    }

    private static func distance(from point: SIMD2<Double>, to line: [SIMD2<Double>]) -> Double {
        zip(line, line.dropFirst()).map { a, b in
            let along = b - a, t = dot(point - a, along) / max(dot(along, along), 1e-12)
            return length(a + along * min(max(t, 0), 1) - point)
        }.min() ?? .infinity
    }
}
