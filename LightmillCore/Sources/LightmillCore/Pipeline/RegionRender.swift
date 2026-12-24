import Foundation

/// A rectangle as fractions of an image's width and height, y down.
public struct NormalizedRect: Equatable, Hashable, Sendable {
    public var x, y, width, height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    /// The part inside 0…1.
    public var clamped: NormalizedRect {
        let x0 = min(max(x, 0), 1), y0 = min(max(y, 0), 1)
        let x1 = min(max(maxX, 0), 1), y1 = min(max(maxY, 0), 1)
        return NormalizedRect(x: x0, y: y0, width: max(0, x1 - x0), height: max(0, y1 - y0))
    }
}

/// Part of a photo, ready to render at a chosen scale: what the editor shows when zoomed in
/// past its preview's resolution ("true zoom").
public struct PreparedRegion: Sendable {
    /// The source pixels needed (in the decoder's orientation), with a margin for filters,
    /// resampled to the render scale. The edit's own geometry makes the region of them.
    public var image: ImageBuffer
    /// Which parts of the photo the edit's steps work on.
    var piece: RegionRender.Piece
    public var graph: EditGraph
    /// The context, with the scale.
    public var context: RenderContext
    /// Where the requested region lies in the rendered result, as fractions (y down).
    public var inner: NormalizedRect
    /// The region rendered, as fractions of the finished photo (clamped to it).
    public var region: NormalizedRect

    /// A render of the whole photo, small, that filters of the region take their coarsest
    /// levels from (`SmallCopy`).
    public struct Small: Sendable {
        public var image: ImageBuffer
        public var graph: EditGraph
        public var context: RenderContext
        /// The whole photo's frames, and how large they are for the filters, in its pixels.
        var frames: [RegionRender.Frame]
        var shrink: Double
        /// The level that those filters' pyramids end at in the region.
        package var level: Int
        package var places: [NodeID: SmallCopy.Place]

        /// Up to the last of the filters: nothing needs the finished photo. In two branches, one
        /// isn't made from the other.
        package func plan(_ planning: Pipeline.Planning) -> PipelinePlan {
            let plan = planning(graph, context).sized(by: frames, scale: shrink)
            var needed = plan
            needed.steps = PipelinePlan.needed(for: Set(places.keys), of: plan.steps)
            return needed
        }
    }
    /// Nil if no filter needs one. If it's there, `image` has too little around the region to
    /// render it without.
    public var small: Small?

    package func plan(_ planning: Pipeline.Planning) -> PipelinePlan { planning(graph, context).of(piece) }
}

/// Renders part of a photo so it looks exactly like that part of a whole render.
///
/// The photo's picture goes through a few frames: as decoded, and after each step that moves its
/// pixels (Lens Correction, Rotate & Perspective, Orientation, Crop), in whatever order the edit
/// has them. The region is given in the last one, the finished photo. From there back to the
/// first, each frame's part is what the next one's is made of, widened by how far the filters
/// in that frame look. The first part is cut out of the full-resolution source and resampled to
/// the requested scale. Then the edit runs as it is, with each of those steps making its frame's
/// part of the one before (`Piece`), and each filter sizing itself from its whole frame.
///
/// A mask is made and moved the same way. A gradient needs to know which part of the photo the
/// first one is (`RenderContext.photoPart`). Only the picture's own geometry is mapped back, not
/// any that's on a mask's branch alone: nothing makes such an edit.
///
/// Local Contrast and Highlights & Shadows look so far that most of the photo would be cut out
/// for them: gigabytes, and a tenth of a second for each frame. In a large photo they take
/// their coarsest levels from a small copy of it instead (`SmallCopy`), and the region needs
/// only a little around it. It's then not exactly as in a whole render, but no eye sees the
/// difference: 0.5 levels of 255 on average at most, and 3 for any area of 32 × 32 pixels
/// (`GPUSmallCopyTests`). In noise as strong as ISO 204,800's it's up to twice that.
public enum RegionRender {
    /// A warp in the chain, with the size of the image it gets.
    public struct WarpStep: Hashable, Sendable {
        public var warp: AnyWarp
        public var inputWidth, inputHeight: Int
        var node: NodeID

        func map() -> @Sendable (WarpSample) -> WarpSample { warp.map(inputWidth: inputWidth, inputHeight: inputHeight) }
    }

    /// Output pixel of the last warp → where each channel comes from in the source.
    static func chain(_ warps: [WarpStep]) -> @Sendable (Double, Double) -> WarpSample {
        // One closure around the other rather than a list of them: going through a list
        // counts references, which every core would do to the same ones for every pixel.
        let map = warps.reversed().map { $0.map() }.reduce(nil as (@Sendable (WarpSample) -> WarpSample)?) { inner, next in
            guard let inner else { return next }
            return { next(inner($0)) }
        }
        guard let map else { return { x, y in WarpSample((x, y)) } }
        return { x, y in map(WarpSample((x, y))) }
    }

    /// The photo's picture as decoded, or after a step that moves its pixels.
    struct Frame: Hashable, Sendable {
        enum Origin: Hashable, Sendable { case photo, pixels(PixelMove), warp(WarpStep) }

        /// The step that makes it, and how it does from the frame before.
        var node: NodeID, origin: Origin
        var width, height: Int
        /// How far the filters look in it: the most that any way from the photo to the output needs.
        var reach = 0
        /// Pyramid filters sample the same grid as in a whole render if the part starts at a
        /// multiple of this.
        var alignment = 1
        /// What a region needs of it.
        var part = PixelRect(x0: 0, y0: 0, x1: 0, y1: 0)

        var longEdge: Int { max(width, height) }

        /// The part, for pixels that the next frame needs.
        mutating func include(_ needed: PixelRect) {
            func span(_ from: Int, _ to: Int, _ size: Int) -> (Int, Int) {
                let start = clamp(from - reach, 0, size - 1) / alignment * alignment
                return (start, max(clamp(to + reach, 1, size), start + 1))
            }
            (part.x0, part.x1) = span(needed.x0, needed.x1, width)
            (part.y0, part.y1) = span(needed.y0, needed.y1, height)
        }

        /// Makes the part all that there is of it in the part before, if it's whole pixels moved.
        mutating func takeAll(of before: Frame) {
            guard case .pixels(let move) = origin else { return }
            let all = move.output(before.part)
            part = PixelRect(x0: max(all.x0, 0), y0: max(all.y0, 0), x1: min(all.x1, width), y1: min(all.y1, height))
        }

        /// The pixels of the frame before that the part is made of.
        var needs: PixelRect {
            switch origin {
            case .photo: return part
            case .pixels(let move): return move.input(part)
            case .warp(let step):
                // Those that the part's edge samples, and the reach of the interpolation.
                var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
                let n = 24, map = step.map()
                for i in 0...n {
                    let t = Double(i) / Double(n)
                    let ax = Double(part.x0) + t * Double(part.x1 - 1 - part.x0), ay = Double(part.y0) + t * Double(part.y1 - 1 - part.y0)
                    for p in [(ax, Double(part.y0)), (ax, Double(part.y1 - 1)), (Double(part.x0), ay), (Double(part.x1 - 1), ay)] {
                        let s = map(WarpSample(p))
                        for p in [s.red, s.green, s.blue] {
                            x0 = min(x0, p.x); y0 = min(y0, p.y); x1 = max(x1, p.x); y1 = max(y1, p.y)
                        }
                    }
                }
                func pixel(_ v: Double, _ size: Int) -> Int { clamp(Int(clamping: v), -4, size + 4) }
                return PixelRect(x0: pixel(x0.rounded(.down), step.inputWidth) - 3, y0: pixel(y0.rounded(.down), step.inputHeight) - 3,
                                 x1: pixel(x1.rounded(.up), step.inputWidth) + 4, y1: pixel(y1.rounded(.up), step.inputHeight) + 4)
            }
        }
    }

    /// The filters of a region that take their coarsest levels from a small copy.
    struct Coarse {
        var size: SmallCopy.Size
        /// The region's own pyramids end at this level.
        var level: Int
        var nodes: Set<NodeID>
        /// How far each pyramid filter still looks, also one that needs no copy.
        var reaches: [NodeID: Int]

        /// Nil if none needs one, or it can't serve this edit. That one's region is cut out with
        /// all that its filters look at, as a small photo's is.
        ///
        /// - Parameter frames: the region's without a copy.
        init?(_ plan: PipelinePlan, _ frames: [Frame], sourceWidth: Int, sourceHeight: Int, scale: Double, longest: Int) {
            guard let size = SmallCopy.Size(sourceWidth: sourceWidth, sourceHeight: sourceHeight, scale: scale, longest: longest) else { return nil }
            (self.size, level, nodes, reaches) = (size, size.halvings + SmallCopy.unusedLevels, [], [:])
            // The copy goes through the photo's own geometry, and what its filters did is found
            // again in the region by one map (`Place`). That map takes it that the picture is
            // warped, then turned, then cropped, once each...
            let path = plan.path, kinds = path.compactMap { step -> Int? in
                step.module is CropModule ? 2 : step.module is FlipModule ? 1 : WarpChain.parts(step).isEmpty ? nil : 0
            }
            guard kinds == kinds.sorted(), kinds.filter({ $0 == 1 }).count < 2, kinds.filter({ $0 == 2 }).count < 2 else { return nil }
            let geometry = Set(path.filter { $0.module is FlipModule || !WarpChain.parts($0).isEmpty }.map(\.node))
            let pictures = Set(PipelinePlan.needed(for: [plan.result], of: plan.steps, masks: false).map(\.node))
            for step in plan.steps {
                guard let tool = step.module as? any PyramidTool, tool.reach(longEdge: 1000) > 0 else { continue }
                // ...and that its filters come after the first two. An edit from darktable can
                // have another order. A filter that only a mask needs may be anywhere.
                guard pictures.contains(step.node), geometry.isSubset(of: step.type.frame) else { return nil }
                let long = frames[plan.frame(of: step, in: frames)].longEdge
                let spacing = type(of: tool).filter.spacing(longEdge: Float(Double(long) * scale))
                // In a very tight crop, Local Contrast's pyramid may end before this level.
                if spacing > 1 << level {
                    nodes.insert(step.node)
                } else {
                    reaches[step.node] = Int((Double(4 * spacing) / scale).rounded(.up))
                }
            }
            if nodes.isEmpty { return nil }
            // Near the region's edge its own coarse levels are off. With one sample of the coarsest
            // around what's shown, a few pixels change by up to 4 levels of 255 when the view moves
            // over the photo, and with two by 1. The last filter has two, and those before it one
            // more each, as they work on what it needs.
            let last = plan.steps.last { nodes.contains($0.node) }?.node
            for node in nodes { reaches[node] = Int((Double((node == last ? 2 : 1) << level) / scale).rounded(.up)) }
        }
    }

    /// The frames that the photo's picture goes through, without a region's parts.
    static func frames(sourceWidth: Int, sourceHeight: Int, plan: PipelinePlan, context: RenderContext, coarse: Coarse? = nil) -> [Frame] {
        var frames = [Frame(node: .photo, origin: .photo, width: sourceWidth, height: sourceHeight)]
        for node in plan.steps.last?.type.frame ?? [] {
            guard let step = plan.geometry[node] else { continue }
            let (w, h) = (frames.last!.width, frames.last!.height)
            if let warp = WarpChain.parts(step).first?.warp {
                let size = warp.outputSize(inputWidth: w, inputHeight: h)
                frames.append(Frame(node: node, origin: .warp(WarpStep(warp: warp, inputWidth: w, inputHeight: h, node: node)), width: size.width, height: size.height))
            } else {
                var move = PixelMove(width: w, height: h)
                if case .move(let own)? = step.geometry(inputWidth: w, inputHeight: h, context: context) { move = own }
                frames.append(Frame(node: node, origin: .pixels(move), width: move.width, height: move.height))
            }
        }
        // How far each way through the graph looks in each frame.
        var reaches: [NodeID: [Int]] = [:]
        for step in plan.steps {
            let inputs = [step.image, step.over, step.mask?.node].compactMap { $0.flatMap { reaches[$0] } }, at = plan.frame(of: step, in: frames)
            var reach = frames.indices.map { i in inputs.map { $0[i] }.max() ?? 0 }
            reach[at] += coarse?.reaches[step.node] ?? step.module.reach(longEdge: Float(frames[at].longEdge))
            reaches[step.node] = reach
            // At a reduced scale a pyramid's spacing isn't a whole number of the photo's pixels,
            // and any start will do. One that ends sooner has a finer grid.
            if let tool = step.module as? any PyramidTool {
                let spacing = type(of: tool).filter.spacing(longEdge: Float(frames[at].longEdge))
                frames[at].alignment = max(frames[at].alignment, coarse.map { $0.size.scale == 1 ? min(spacing, 1 << $0.level) : 1 } ?? spacing)
            }
        }
        if let last = plan.steps.last { for (i, reach) in reaches[last.node]!.enumerated() { frames[i].reach = reach } }
        return frames
    }

    /// The finished photo's size for a source of this size: after orientation and crop.
    public static func outputSize(sourceWidth: Int, sourceHeight: Int, graph: EditGraph,
                                  context: RenderContext) -> (width: Int, height: Int) {
        let last = frames(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: Pipeline.plan(graph, for: context), context: context).last!
        return (last.width, last.height)
    }

    /// An edit's geometry: what moves its pixels, in order, at any size. Two renders of a photo
    /// with the same shape have the same things in the same places.
    public struct Shape: Hashable, Sendable {
        enum Step: Hashable, Sendable { case warp(AnyWarp), turn(Int32), crop([Float]) }
        var steps: [Step] = []
    }

    public static func shape(_ graph: EditGraph, context: RenderContext) -> Shape {
        Shape(steps: Pipeline.plan(graph, for: context).path.flatMap { step -> [Shape.Step] in
            switch step.module {
            case let flip as FlipModule: return flip.effective(context) > 0 ? [.turn(flip.effective(context))] : []
            case let crop as CropModule:
                let edges = [crop.left, crop.top, crop.right, crop.bottom]
                return edges == [0, 0, 1, 1] ? [] : [.crop(edges)]
            default: return WarpChain.parts(step).map { .warp($0.warp) }
            }
        })
    }

    /// Where a region comes from and how it's scaled: everything about it that doesn't
    /// depend on the edit's settings (only on orientation, crop and filter reach). A
    /// caller can keep the cut-out source for a layout and reuse it while sliders move.
    public struct Layout: Hashable, Sendable {
        /// The photo's frames, with the region's part of each.
        var frames: [Frame]
        /// The long edge after resampling of the last part that a warp makes, or of the source's.
        /// The scale is what that comes to.
        var renderedLongEdge: Int
        public var inner: NormalizedRect
        public var region: NormalizedRect

        /// The source pixels to cut out (decoder orientation).
        var source: PixelRect { frames[0].part }
        var scaled: PixelRect { (frames.last { if case .warp = $0.origin { true } else { false } } ?? frames[0]).part }
        var scale: Double { Double(renderedLongEdge) / Double(scaled.longEdge) }

        /// The small copy of the photo it's rendered with.
        struct Small: Hashable, Sendable {
            var size: SmallCopy.Size
            /// As in `PreparedRegion.Small`.
            var level: Int
            var places: [NodeID: SmallCopy.Place]
        }
        var small: Small?
    }

    /// The layout for `region` of the finished photo at `scale` output pixels per source
    /// pixel (at most 1), or nil for an empty region.
    public static func layout(sourceWidth: Int, sourceHeight: Int, graph: EditGraph, context: RenderContext,
                              region: NormalizedRect, scale: Double) -> Layout? {
        layout(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: Pipeline.plan(graph, for: context), context: context, region: region, scale: scale)
    }

    /// - Parameter longest: the small copy's long edge, at most.
    static func layout(sourceWidth: Int, sourceHeight: Int, plan: PipelinePlan, context: RenderContext,
                       region requested: NormalizedRect, scale: Double, longest: Int = SmallCopy.longest) -> Layout? {
        let s = min(max(scale, 1e-4), 1)
        var frames = frames(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: plan, context: context)
        let coarse = Coarse(plan, frames, sourceWidth: sourceWidth, sourceHeight: sourceHeight, scale: s, longest: longest)
        if coarse != nil { frames = self.frames(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: plan, context: context, coarse: coarse) }
        let r = requested.clamped
        guard !r.isEmpty else { return nil }

        // The region in the finished photo's pixels, and from there back what each frame's part
        // is made of.
        let end = frames.count - 1, w = Double(frames[end].width), h = Double(frames[end].height)
        let x0 = r.x * w, y0 = r.y * h, x1 = r.maxX * w, y1 = r.maxY * h
        frames[end].include(PixelRect(x0: Int(x0.rounded(.down)), y0: Int(y0.rounded(.down)), x1: Int(x1.rounded(.up)), y1: Int(y1.rounded(.up))))
        for i in stride(from: end, to: 0, by: -1) { frames[i - 1].include(frames[i].needs) }
        // At a reduced scale, what's cut off isn't a whole number of rendered pixels, and the
        // picture would shift. So there only the edit's own Crop cuts.
        if s < 1 { for i in 1..<frames.count { frames[i].takeAll(of: frames[i - 1]) } }

        let part = frames[end].part, pw = Double(part.width), ph = Double(part.height)
        var layout = Layout(frames: frames, renderedLongEdge: 0,
                            inner: NormalizedRect(x: (x0 - Double(part.x0)) / pw, y: (y0 - Double(part.y0)) / ph, width: (x1 - x0) / pw, height: (y1 - y0) / ph),
                            region: r)
        let long = layout.scaled.longEdge
        layout.renderedLongEdge = s < 1 ? max(1, Int((Double(long) * s).rounded())) : long
        layout.small = coarse.map { coarse in
            let whole = self.frames(sourceWidth: coarse.size.width, sourceHeight: coarse.size.height, plan: plan, context: context), actual = layout.scale
            /// From a sample of the region's coarsest level to the region's pixels, the photo's,
            /// the copy's, and to a sample of the copy's level.
            func place(_ start: Int, _ size: Int, _ copy: Int, _ copyStart: Int) -> (step: Float, first: Float) {
                let k = Double(copy) / Double(size), sample = Double(1 << SmallCopy.unusedLevels)
                return (Float(Double(1 << coarse.level) / actual * k / sample),
                        Float(((Double(start) + 0.5 / actual) * k - 0.5 - Double(copyStart)) / sample))
            }
            /// Where the frame's corner is, in the frame that it was cropped from, and that one.
            func corner(_ frames: [Frame], _ i: Int) -> (x: Int, y: Int, of: Frame) {
                guard case .pixels(let move) = frames[i].origin, plan.geometry[frames[i].node]?.module is CropModule else { return (0, 0, frames[i]) }
                return (move.origin.x, move.origin.y, frames[i - 1])
            }
            var places: [NodeID: SmallCopy.Place] = [:]
            for step in plan.steps where coarse.nodes.contains(step.node) {
                let i = plan.frame(of: step, in: frames), a = corner(frames, i), b = corner(whole, i)
                let x = place(a.x + frames[i].part.x0, a.of.width, b.of.width, b.x), y = place(a.y + frames[i].part.y0, a.of.height, b.of.height, b.y)
                places[step.node] = SmallCopy.Place(stepX: x.step, firstX: x.first, stepY: y.step, firstY: y.first)
            }
            return Layout.Small(size: coarse.size, level: coarse.level, places: places)
        }
        return layout
    }

    /// The frames' parts as they're rendered, and what makes each of the one before.
    struct Piece: Sendable {
        var frames: [Frame]
        /// Rendered pixels per pixel of the photo.
        var scale: Double
        private var made: [(width: Int, height: Int, geometry: PixelGeometry)]

        /// - Parameter image: the first part, resampled.
        init(_ layout: Layout, image: ImageBuffer) {
            (frames, scale) = (layout.frames, layout.scale)
            made = [(image.width, image.height, .nothing)]
            for (i, frame) in frames.enumerated().dropFirst() {
                let (w, h) = (made[i - 1].width, made[i - 1].height)
                switch frame.origin {
                case .photo: break
                case .pixels(let move):
                    let from = frames[i - 1].part, needs = frame.needs
                    func span(_ a: Int, _ b: Int, _ size: Int, _ rendered: Int) -> Range<Int> {
                        let k = Double(rendered) / Double(size), start = clamp(Int((Double(a) * k).rounded()), 0, rendered - 1)
                        return start..<clamp(Int((Double(b) * k).rounded()), start + 1, rendered)
                    }
                    let own = move.on(x: span(needs.x0 - from.x0, needs.x1 - from.x0, from.width, w), y: span(needs.y0 - from.y0, needs.y1 - from.y0, from.height, h))
                    made.append((own.width, own.height, own == PixelMove(width: w, height: h) ? .nothing : .move(own)))
                case .warp:
                    func size(_ length: Int) -> Int { scale < 1 ? max(1, Int((Double(length) * scale).rounded())) : length }
                    made.append((size(frame.part.width), size(frame.part.height), .nothing))
                    made[i].geometry = .warp(warp(from: i, to: i))
                }
            }
        }

        /// What a step does: one of the frames', or several warps as one. Nil for any other step.
        func geometry(_ nodes: [NodeID]) -> PixelGeometry? {
            guard let first = nodes.first, let last = nodes.last, let from = frames.firstIndex(where: { $0.node == first }),
                  let to = frames.firstIndex(where: { $0.node == last }), from > 0 else { return nil }
            return from < to ? .warp(warp(from: from, to: to)) : made[from].geometry
        }

        /// The warps that make these frames, one after the other.
        private func warp(from first: Int, to last: Int) -> PixelWarp {
            let toSource = chain(frames[first...last].compactMap { if case .warp(let step) = $0.origin { step } else { nil } })
            let source = frames[first - 1].part, part = frames[last].part, (w, h) = (made[last].width, made[last].height)
            let sx = Double(made[first - 1].width) / Double(source.width), sy = Double(made[first - 1].height) / Double(source.height)
            let kx = Double(part.width) / Double(w), ky = Double(part.height) / Double(h)
            let x0 = Double(part.x0), y0 = Double(part.y0), cx = Double(source.x0), cy = Double(source.y0)
            return PixelWarp(width: w, height: h) { x, y in
                // Rendered pixel → its place in the frame → in the first one's input → rendered there.
                let s = toSource(x0 + (x + 0.5) * kx - 0.5, y0 + (y + 0.5) * ky - 0.5)
                func local(_ p: (x: Double, y: Double)) -> (x: Double, y: Double) { ((p.x - cx + 0.5) * sx - 0.5, (p.y - cy + 0.5) * sy - 0.5) }
                return WarpSample(red: local(s.red), green: local(s.green), blue: local(s.blue), gain: s.gain)
            }
        }
    }

    /// The source pixels a layout needs, resampled.
    public struct CutOut: Sendable {
        public var image: ImageBuffer
        /// The small copy of the whole photo, if the layout needs one.
        public var small: SmallCopy?
    }

    /// - Parameter small: the copy from another cut-out of the same photo. It's used again if
    ///   it still fits, as it does wherever the region is.
    public static func cutOut(_ source: ImageBuffer, _ layout: Layout, small: SmallCopy? = nil) -> CutOut {
        cutOut(layout, small, copy: { SmallCopy(of: source, size: $0) }) { source.cropped(x: $0.x0, y: $0.y0, width: $0.width, height: $0.height) }
    }

    /// The same, from a compactly held source (the editor keeps its full-resolution
    /// original this way): only the cut-out and the small copy come back as floats.
    public static func cutOut(_ source: CompactImage, _ layout: Layout, small: SmallCopy? = nil) -> CutOut {
        cutOut(layout, small, copy: { SmallCopy(of: source, size: $0) }) { source.cropped(x: $0.x0, y: $0.y0, width: $0.width, height: $0.height) }
    }

    private static func cutOut(_ layout: Layout, _ small: SmallCopy?, copy: (SmallCopy.Size) -> SmallCopy, cropped: (PixelRect) -> ImageBuffer) -> CutOut {
        var image = cropped(layout.source)
        if layout.scale < 1 { image = image.resampled(maxEdge: max(1, Int((Double(layout.source.longEdge) * layout.scale).rounded()))) }
        return CutOut(image: image, small: layout.small.map { small?.size == $0.size ? small! : copy($0.size) })
    }

    /// Prepares an already cut-out region for the current edit.
    public static func prepare(cutOut: CutOut, layout: Layout, graph: EditGraph,
                               context: RenderContext) -> PreparedRegion {
        let small = layout.small.map { small in
            // Its filters are as deep as the photo's, whatever its own size was rounded to.
            let shrink = small.size.scale / Double(1 << small.size.halvings)
            return PreparedRegion.Small(image: cutOut.small!.image, graph: graph, context: context.with {
                $0.pixelScale = $0.scale * Float(small.size.scale)
                $0.scale *= Float(shrink)
            }, frames: layout.frames, shrink: shrink, level: small.level, places: small.places)
        }
        let photo = layout.frames[0], part = photo.part
        let context = context.with {
            $0.scale *= Float(layout.scale)
            $0.photoPart = NormalizedRect(x: Double(part.x0) / Double(photo.width), y: Double(part.y0) / Double(photo.height),
                                          width: Double(part.width) / Double(photo.width), height: Double(part.height) / Double(photo.height))
        }
        return PreparedRegion(image: cutOut.image, piece: Piece(layout, image: cutOut.image), graph: graph, context: context,
                              inner: layout.inner, region: layout.region, small: small)
    }

    /// Prepares `region` of the finished photo for rendering at `scale` output pixels per
    /// pixel of `source` (at most 1). Returns nil for an empty region.
    public static func prepare(source: ImageBuffer, graph: EditGraph, context: RenderContext,
                               region: NormalizedRect, scale: Double) -> PreparedRegion? {
        prepare(source: source, graph: graph, plan: Pipeline.plan(graph, for: context), context: context, region: region, scale: scale)
    }

    /// - Parameter longest: the small copy's long edge, at most.
    package static func prepare(source: ImageBuffer, graph: EditGraph, plan: PipelinePlan, context: RenderContext,
                                region: NormalizedRect, scale: Double, longest: Int = SmallCopy.longest) -> PreparedRegion? {
        guard let layout = layout(sourceWidth: source.width, sourceHeight: source.height, plan: plan,
                                  context: context, region: region, scale: scale, longest: longest) else { return nil }
        return prepare(cutOut: cutOut(source, layout), layout: layout, graph: graph, context: context)
    }
}

public extension ImageBuffer {
    /// A rectangle of the image, as its own buffer.
    func cropped(x: Int, y: Int, width w: Int, height h: Int) -> ImageBuffer {
        var out = [Float](repeating: 0, count: w * h * 4)
        out.withUnsafeMutableBufferPointer { dst in
            pixels.withUnsafeBufferPointer { src in
                for row in 0..<h {
                    let from = src.baseAddress! + 4 * ((y + row) * width + x)
                    (dst.baseAddress! + 4 * row * w).update(from: from, count: 4 * w)
                }
            }
        }
        return ImageBuffer(width: w, height: h, pixels: out)
    }
}
