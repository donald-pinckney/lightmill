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
    /// resampled to the render scale and not yet warped.
    public var image: ImageBuffer
    /// What makes the region's rectangle of `image`, when the edit warps: the renderers run
    /// it (their `warp` parameter) where the edit's own warps would be.
    public var warp: PixelWarp?
    /// The edit, with Crop switched off: the region is already inside the crop.
    public var graph: EditGraph
    /// The context, with the scale and the whole photo's size for spatial modules.
    public var context: RenderContext
    /// Where the requested region lies in the rendered result, as fractions (y down).
    public var inner: NormalizedRect
    /// The region rendered, as fractions of the finished photo (clamped to it).
    public var region: NormalizedRect

    /// A render of the whole photo, small, that filters of the region take their coarsest
    /// levels from (`SmallCopy`).
    public struct Small: Sendable {
        public var image: ImageBuffer
        /// The whole edit.
        public var graph: EditGraph
        public var context: RenderContext
        /// The level that those filters' pyramids end at in the region.
        package var level: Int
        package var places: [NodeID: SmallCopy.Place]

        /// Up to the last of the filters: nothing needs the finished photo.
        package func plan(_ planning: Pipeline.Planning) -> PipelinePlan {
            let plan = planning(graph, context, nil)
            return plan.steps.last { places[$0.node] != nil }.map { plan.upTo($0.node) } ?? plan
        }
    }
    /// Nil if no filter needs one. If it's there, `image` has too little around the region to
    /// render it without.
    public var small: Small?
}

/// Renders part of a photo so it looks exactly like that part of a whole render.
///
/// The region is given in the finished photo (after orientation and crop). It's mapped
/// back through Crop and Orientation, widened by how far spatial modules look (the tone
/// equalizer's guided filter), then through the warps (Rotate & Perspective) to the
/// source, and widened there by Denoise's reach, which runs before them. That part of the
/// full-resolution source is cut out and resampled to the requested scale. The edit then
/// runs with Crop and the warps off, and one warp (`PreparedRegion.warp`) that makes a plain
/// rectangle; the spatial modules size their filters from the whole photo
/// (`wholeImageLongEdge`).
///
/// A mask made from the photo as decoded is made from the cut-out, and follows the picture
/// through the region's warp. A gradient needs to know which part of the photo that is
/// (`RenderContext.photoPart`). Only the picture's own geometry is mapped back, not any that's
/// on a mask's branch alone: nothing makes such an edit.
///
/// A filter that sizes itself from the whole photo has to run where this expects it, before
/// or after Crop (`misplaced`).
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

    struct Geometry {
        /// The warps, in order, and the size after them (before Orientation).
        var warps: [WarpStep]
        var warped: (w: Int, h: Int)
        var orientation: Int32
        var swap: Bool { orientation > 0 && (orientation & FlipModule.swapXY) != 0 }
        var flipX: Bool { orientation > 0 && (orientation & FlipModule.flipX) != 0 }
        var flipY: Bool { orientation > 0 && (orientation & FlipModule.flipY) != 0 }
        /// The source after orientation.
        var oriented: (w: Int, h: Int)
        /// The crop in oriented pixels: x0, y0, x1, y1.
        var crop: (x0: Int, y0: Int, x1: Int, y1: Int)
        /// The Crop node, if there's one.
        var cropNode: NodeID?
        /// How far the filters look after the warps, and before them (Denoise): the most that
        /// any way from the photo to the output needs.
        var reach: Int, sourceReach: Int
        /// Pyramid filters sample the same grid as in a whole render if the picture they get
        /// starts at a multiple of this: from the crop's corner for those after Crop (Local
        /// Contrast), and from the photo's for those before it (Highlights & Shadows).
        var cropAlignment: Int, photoAlignment: Int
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
        /// - Parameter g: the region's geometry without a copy.
        init?(_ plan: PipelinePlan, _ g: Geometry, sourceWidth: Int, sourceHeight: Int, scale: Double, longest: Int) {
            guard let size = SmallCopy.Size(sourceWidth: sourceWidth, sourceHeight: sourceHeight, scale: scale, longest: longest) else { return nil }
            (self.size, level, nodes, reaches) = (size, size.halvings + SmallCopy.unusedLevels, [], [:])
            // The copy goes through the photo's own geometry, and what its filters did is found
            // again in the region by one map (`Place`). That map takes it that the picture is
            // warped, then turned, then cropped, once each...
            let path = plan.path, kinds = path.compactMap { step -> Int? in
                step.module is CropModule ? 2 : step.module is FlipModule ? 1 : WarpChain.parts(step).isEmpty ? nil : 0
            }
            guard kinds == kinds.sorted(), kinds.filter({ $0 == 1 }).count < 2, kinds.filter({ $0 == 2 }).count < 2 else { return nil }
            let geometry = Set(g.warps.map(\.node) + path.filter { $0.module is FlipModule }.map(\.node)), onPath = Set(path.map(\.node)), misplaced = Set(misplaced(plan))
            for step in plan.steps {
                guard let tool = step.module as? any PyramidTool, tool.reach(longEdge: 1000) > 0 else { continue }
                // ...and that its filters come after that, on the side of Crop where they
                // belong. An edit from darktable can have another order. A filter that only a
                // mask needs may be anywhere.
                guard onPath.contains(step.node), geometry.isSubset(of: step.type.frame), !misplaced.contains(step.node) else { return nil }
                let isCropped = g.cropNode.map(step.type.frame.contains) ?? false
                let long = isCropped ? max(g.crop.x1 - g.crop.x0, g.crop.y1 - g.crop.y0) : max(g.oriented.w, g.oriented.h)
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
            // over the photo, and with two by 1. Two filters have a sample each.
            for node in nodes { reaches[node] = Int((Double((nodes.count == 1 ? 2 : 1) << level) / scale).rounded(.up)) }
        }
    }

    static func geometry(sourceWidth w: Int, sourceHeight h: Int, plan: PipelinePlan, context: RenderContext, coarse: Coarse? = nil) -> Geometry {
        var warps: [WarpStep] = []
        var ww = w, wh = h
        let path = plan.path
        for part in path.flatMap(WarpChain.parts) {
            warps.append(WarpStep(warp: part.warp, inputWidth: ww, inputHeight: wh, node: part.node))
            (ww, wh) = part.warp.outputSize(inputWidth: ww, inputHeight: wh)
        }
        let flip = path.lazy.compactMap { $0.module as? FlipModule }.first
        let orientation = flip?.effective(context) ?? 0
        let swap = orientation > 0 && (orientation & FlipModule.swapXY) != 0
        let ow = swap ? wh : ww, oh = swap ? ww : wh

        var crop = (x0: 0, y0: 0, x1: ow, y1: oh)
        var cropNode: NodeID?
        if let step = path.first(where: { $0.module is CropModule }), let c = step.module as? CropModule {
            crop = c.bounds(width: ow, height: oh)
            cropNode = step.node
        }
        // Without warps the two are one margin.
        let split = warps.isEmpty ? 0 : plan.leading, onPath = Set(path.map(\.node))
        var margins: [NodeID: (before: Int, after: Int)] = [:]
        for (i, step) in plan.steps.enumerated() {
            let inputs = [step.image, step.mask?.node].compactMap { $0.flatMap { margins[$0] } }
            var margin = (before: inputs.map(\.before).max() ?? 0, after: inputs.map(\.after).max() ?? 0)
            let reach = coarse?.reaches[step.node] ?? step.module.reach(longEdge: Float(max(ow, oh)))
            // A mask made before the warps can be from the cut-out or, if the edit has its own
            // order, from what the region's warp gives: with both margins it's right either way.
            if i < split || !warps.isEmpty && !onPath.contains(step.node) && step.type.frame.isEmpty { margin.before += reach }
            if i >= split { margin.after += reach }
            margins[step.node] = margin
        }
        let margin = plan.steps.last.flatMap { margins[$0.node] } ?? (0, 0)
        // Local contrast runs after Crop: its grid starts at the crop's corner, and its
        // depth comes from the cropped photo.
        let cropAlignment = plan.steps.contains { $0.module is LocalContrastModule }
            ? LocalContrastModule.filter.spacing(longEdge: Float(max(crop.x1 - crop.x0, crop.y1 - crop.y0))) : 1
        // Highlights & Shadows runs before it, on the whole photo.
        let photoAlignment = plan.steps.contains { $0.module is HighlightsShadowsModule }
            ? HighlightsShadowsModule.filter.spacing(longEdge: Float(max(ow, oh))) : 1
        /// A pyramid that ends sooner has a finer grid. At a reduced scale its spacing isn't a
        /// whole number of the photo's pixels, and any start will do.
        func aligned(_ whole: Int) -> Int { coarse.map { $0.size.scale == 1 ? min(whole, 1 << $0.level) : 1 } ?? whole }
        return Geometry(warps: warps, warped: (ww, wh), orientation: orientation, oriented: (ow, oh), crop: crop,
                        cropNode: cropNode, reach: margin.after, sourceReach: margin.before,
                        cropAlignment: aligned(cropAlignment), photoAlignment: aligned(photoAlignment))
    }

    /// The filters that a region doesn't show quite as a whole render does, because of where
    /// they are in this edit. Local Contrast takes its size and its grid from the cropped
    /// photo, Highlights & Shadows both from the whole one, and Tone Equalizer its size: true
    /// in Lightmill's order, but an edit from darktable can have its own. Sharpen and Denoise
    /// look equally far in any photo. A new tool whose `reach` isn't 0 is reported until it's
    /// added here.
    static func misplaced(_ plan: PipelinePlan) -> [NodeID] {
        let crops = Set(plan.steps.filter { $0.module is CropModule }.map(\.node))
        return plan.steps.filter { step in
            guard step.module.reach(longEdge: 1000) > 0, !crops.isEmpty else { return false }
            let isAfterCrop = !crops.isDisjoint(with: step.type.frame)
            switch step.module {
            case is SharpenModule, is DenoiseModule: return false
            case is LocalContrastModule: return !isAfterCrop
            case is ToneEqualizerModule, is HighlightsShadowsModule: return isAfterCrop
            default: return true
            }
        }.map(\.node)
    }

    /// The finished photo's size for a source of this size: after orientation and crop.
    public static func outputSize(sourceWidth: Int, sourceHeight: Int, graph: EditGraph,
                                  context: RenderContext) -> (width: Int, height: Int) {
        let g = geometry(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: Pipeline.plan(graph, for: context), context: context)
        return (g.crop.x1 - g.crop.x0, g.crop.y1 - g.crop.y0)
    }

    /// An edit's geometry: the warps, the orientation and the crop, at any size. Two renders
    /// of a photo with the same shape have the same things in the same places.
    public struct Shape: Hashable, Sendable {
        var warps: [AnyWarp] = []
        var orientation: Int32 = 0
        var crop: [Float] = []
    }

    public static func shape(_ graph: EditGraph, context: RenderContext) -> Shape {
        var shape = Shape()
        for step in Pipeline.plan(graph, for: context).path {
            switch step.module {
            case let flip as FlipModule: shape.orientation = max(flip.effective(context), 0)
            case let crop as CropModule: shape.crop = [crop.left, crop.top, crop.right, crop.bottom]
            default: shape.warps += WarpChain.parts(step).map(\.warp)
            }
        }
        // The same as no crop.
        if shape.crop == [0, 0, 1, 1] { shape.crop = [] }
        return shape
    }

    /// Where a region comes from and how it's scaled: everything about it that doesn't
    /// depend on the edit's settings (only on orientation, crop and filter reach). A
    /// caller can keep the cut-out source for a layout and reuse it while sliders move.
    public struct Layout: Hashable, Sendable {
        /// The source pixels to cut out (decoder orientation).
        public var sourceX, sourceY, sourceWidth, sourceHeight: Int
        /// The same as fractions of the source.
        var sourcePart: NormalizedRect
        /// The rectangle the edit runs on, after the warps (before Orientation): the
        /// source rectangle itself when nothing warps.
        public var regionX, regionY, regionWidth, regionHeight: Int
        /// The warps the cut-out goes through, if any.
        public var warps: [WarpStep]
        /// The rectangle's long edge after resampling (its own size when not resampled).
        public var renderedLongEdge: Int
        /// The whole photo's long edge, oriented, in source pixels.
        public var wholeLongEdge: Int
        /// The same after Crop.
        public var croppedLongEdge: Int
        public var inner: NormalizedRect
        public var region: NormalizedRect
        var cropNode: NodeID?
        /// Where the photo's crop cuts into the rectangle (fractions of it), if it does: the
        /// region render crops there too, so filters after Crop (local contrast,
        /// sharpening) meet the crop's edge as they do in a whole render.
        var regionCrop: NormalizedRect?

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
        var g = geometry(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: plan, context: context)
        let coarse = Coarse(plan, g, sourceWidth: sourceWidth, sourceHeight: sourceHeight, scale: s, longest: longest)
        if coarse != nil { g = geometry(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: plan, context: context, coarse: coarse) }
        let r = requested.clamped
        guard !r.isEmpty else { return nil }
        let cw = Double(g.crop.x1 - g.crop.x0), ch = Double(g.crop.y1 - g.crop.y0)

        // The region in oriented source pixels, then widened by the filters' reach.
        let fx0 = Double(g.crop.x0) + r.x * cw, fy0 = Double(g.crop.y0) + r.y * ch
        let fx1 = Double(g.crop.x0) + r.maxX * cw, fy1 = Double(g.crop.y0) + r.maxY * ch
        // Where the picture after Crop starts: on the grid from the crop's corner (the nearest
        // grid line inside the photo if the margin would reach past its edge). What's cut out
        // starts there too, or before it, on the grid from the photo's corner; then the
        // region's Crop takes off the rest.
        func starts(_ v: Int, _ origin: Int) -> (cut: Int, crop: Int) {
            let a = g.cropAlignment
            let k = Int((Double(v - g.reach - origin) / Double(a)).rounded(.down))
            let crop = max(origin + k * a, origin % a), cut = crop / g.photoAlignment * g.photoAlignment
            return (cut, g.cropNode == nil ? cut : max(crop, origin))
        }
        let (ex0, cx0) = starts(Int(fx0.rounded(.down)), g.crop.x0), (ey0, cy0) = starts(Int(fy0.rounded(.down)), g.crop.y0)
        let ex1 = min(g.oriented.w, Int(fx1.rounded(.up)) + g.reach)
        let ey1 = min(g.oriented.h, Int(fy1.rounded(.up)) + g.reach)
        guard ex1 > ex0, ey1 > ey0 else { return nil }

        // Back to before Orientation: undo the transpose, then the flips (the inverse of
        // FlipModule.process's mapping).
        var rx = g.swap ? (ey0, ey1) : (ex0, ex1)
        var ry = g.swap ? (ex0, ex1) : (ey0, ey1)
        if g.flipX { rx = (g.warped.w - rx.1, g.warped.w - rx.0) }
        if g.flipY { ry = (g.warped.h - ry.1, g.warped.h - ry.0) }

        // Then back through the warps: the source pixels the rectangle samples, plus the
        // reach of the interpolation and of the filters before the warps.
        var sx = rx, sy = ry
        if !g.warps.isEmpty {
            var x0 = Double.infinity, y0 = Double.infinity, x1 = -Double.infinity, y1 = -Double.infinity
            let n = 24
            let toSource = chain(g.warps)
            for i in 0...n {
                let t = Double(i) / Double(n)
                let ax = Double(rx.0) + t * Double(rx.1 - 1 - rx.0), ay = Double(ry.0) + t * Double(ry.1 - 1 - ry.0)
                for (px, py) in [(ax, Double(ry.0)), (ax, Double(ry.1 - 1)), (Double(rx.0), ay), (Double(rx.1 - 1), ay)] {
                    let s = toSource(px, py)
                    for p in [s.red, s.green, s.blue] {
                        x0 = min(x0, p.x); y0 = min(y0, p.y); x1 = max(x1, p.x); y1 = max(y1, p.y)
                    }
                }
            }
            let margin = 3 + g.sourceReach
            sx = (clamp(Int(clamping: x0.rounded(.down)) - margin, 0, sourceWidth - 1), clamp(Int(clamping: x1.rounded(.up)) + margin + 1, 1, sourceWidth))
            sy = (clamp(Int(clamping: y0.rounded(.down)) - margin, 0, sourceHeight - 1), clamp(Int(clamping: y1.rounded(.up)) + margin + 1, 1, sourceHeight))
            if sx.1 <= sx.0 { sx.1 = min(sx.0 + 1, sourceWidth) }
            if sy.1 <= sy.0 { sy.1 = min(sy.0 + 1, sourceHeight) }
        }

        let longEdge = max(rx.1 - rx.0, ry.1 - ry.0)
        let renderedLongEdge = s < 1 ? max(1, Int((Double(longEdge) * s).rounded())) : longEdge
        let ew = Double(ex1 - ex0), eh = Double(ey1 - ey0)
        // The part of the rectangle inside the crop (oriented pixels).
        let ix0 = Double(cx0), iy0 = Double(cy0)
        let ix1 = Double(min(g.crop.x1, ex1)), iy1 = Double(min(g.crop.y1, ey1))
        let iw = ix1 - ix0, ih = iy1 - iy0
        let regionCrop: NormalizedRect? = (iw == ew && ih == eh) ? nil
            : NormalizedRect(x: (ix0 - Double(ex0)) / ew, y: (iy0 - Double(ey0)) / eh, width: iw / ew, height: ih / eh)
        let small = coarse.map { coarse in
            let whole = geometry(sourceWidth: coarse.size.width, sourceHeight: coarse.size.height, plan: plan, context: context)
            let actual = Double(renderedLongEdge) / Double(longEdge)
            /// From a sample of the region's coarsest level to the region's pixels, the photo's,
            /// the copy's, and to a sample of the copy's level.
            func place(_ start: Int, _ size: Int, _ copy: Int, _ copyStart: Int) -> (step: Float, first: Float) {
                let k = Double(copy) / Double(size), sample = Double(1 << SmallCopy.unusedLevels)
                return (Float(Double(1 << coarse.level) / actual * k / sample),
                        Float(((Double(start) + 0.5 / actual) * k - 0.5 - Double(copyStart)) / sample))
            }
            var places: [NodeID: SmallCopy.Place] = [:]
            for step in plan.steps where coarse.nodes.contains(step.node) {
                let isCropped = g.cropNode.map(step.type.frame.contains) ?? false
                let x = place(isCropped ? cx0 : ex0, g.oriented.w, whole.oriented.w, isCropped ? whole.crop.x0 : 0)
                let y = place(isCropped ? cy0 : ey0, g.oriented.h, whole.oriented.h, isCropped ? whole.crop.y0 : 0)
                places[step.node] = SmallCopy.Place(stepX: x.step, firstX: x.first, stepY: y.step, firstY: y.first)
            }
            return Layout.Small(size: coarse.size, level: coarse.level, places: places)
        }
        return Layout(sourceX: sx.0, sourceY: sy.0, sourceWidth: sx.1 - sx.0, sourceHeight: sy.1 - sy.0,
                      sourcePart: NormalizedRect(x: Double(sx.0) / Double(sourceWidth), y: Double(sy.0) / Double(sourceHeight),
                                                 width: Double(sx.1 - sx.0) / Double(sourceWidth), height: Double(sy.1 - sy.0) / Double(sourceHeight)),
                      regionX: rx.0, regionY: ry.0, regionWidth: rx.1 - rx.0, regionHeight: ry.1 - ry.0, warps: g.warps,
                      renderedLongEdge: renderedLongEdge,
                      wholeLongEdge: max(g.oriented.w, g.oriented.h),
                      croppedLongEdge: max(g.crop.x1 - g.crop.x0, g.crop.y1 - g.crop.y0),
                      inner: NormalizedRect(x: (fx0 - ix0) / iw, y: (fy0 - iy0) / ih,
                                            width: (fx1 - fx0) / iw, height: (fy1 - fy0) / ih),
                      region: r, cropNode: g.cropNode, regionCrop: regionCrop, small: small)
    }

    /// The source pixels a layout needs, resampled, and the warp that makes the region's
    /// rectangle of them, if any.
    public struct CutOut: Sendable {
        public var image: ImageBuffer
        public var warp: PixelWarp?
        /// The small copy of the whole photo, if the layout needs one.
        public var small: SmallCopy?
        /// The rectangle's width once warped.
        var width: Int { warp?.width ?? image.width }
    }

    /// - Parameter small: the copy from another cut-out of the same photo. It's used again if
    ///   it still fits, as it does wherever the region is.
    public static func cutOut(_ source: ImageBuffer, _ layout: Layout, small: SmallCopy? = nil) -> CutOut {
        var cutOut = resample(source.cropped(x: layout.sourceX, y: layout.sourceY, width: layout.sourceWidth, height: layout.sourceHeight), layout)
        cutOut.small = layout.small.map { small?.size == $0.size ? small! : SmallCopy(of: source, size: $0.size) }
        return cutOut
    }

    /// The same, from a compactly held source (the editor keeps its full-resolution
    /// original this way): only the cut-out and the small copy come back as floats.
    public static func cutOut(_ source: CompactImage, _ layout: Layout, small: SmallCopy? = nil) -> CutOut {
        var cutOut = resample(source.cropped(x: layout.sourceX, y: layout.sourceY, width: layout.sourceWidth, height: layout.sourceHeight), layout)
        cutOut.small = layout.small.map { small?.size == $0.size ? small! : SmallCopy(of: source, size: $0.size) }
        return cutOut
    }

    /// Resamples a cut-out to the layout's scale.
    static func resample(_ cut: ImageBuffer, _ layout: Layout) -> CutOut {
        let regionLong = max(layout.regionWidth, layout.regionHeight)
        guard !layout.warps.isEmpty else {
            return CutOut(image: layout.renderedLongEdge < regionLong ? cut.resampled(maxEdge: layout.renderedLongEdge) : cut)
        }
        // Scale the source first (area-averaged, as unwarped regions are), then sample it
        // through the warps at that scale.
        let s = Double(layout.renderedLongEdge) / Double(regionLong)
        let scaled = s < 1 ? cut.resampled(maxEdge: max(1, Int((Double(max(cut.width, cut.height)) * s).rounded()))) : cut
        let sx = Double(scaled.width) / Double(cut.width), sy = Double(scaled.height) / Double(cut.height)
        let ow = s < 1 ? max(1, Int((Double(layout.regionWidth) * s).rounded())) : layout.regionWidth
        let oh = s < 1 ? max(1, Int((Double(layout.regionHeight) * s).rounded())) : layout.regionHeight
        let kx = Double(layout.regionWidth) / Double(ow), ky = Double(layout.regionHeight) / Double(oh)
        let toSource = chain(layout.warps), rx = Double(layout.regionX), ry = Double(layout.regionY)
        let cx = Double(layout.sourceX), cy = Double(layout.sourceY)
        return CutOut(image: scaled, warp: PixelWarp(width: ow, height: oh) { x, y in
            // Output pixel → full-resolution warped coordinates → source → scaled cut-out.
            let s = toSource(rx + (x + 0.5) * kx - 0.5, ry + (y + 0.5) * ky - 0.5)
            func local(_ p: (x: Double, y: Double)) -> (x: Double, y: Double) { ((p.x - cx + 0.5) * sx - 0.5, (p.y - cy + 0.5) * sy - 0.5) }
            return WarpSample(red: local(s.red), green: local(s.green), blue: local(s.blue), gain: s.gain)
        })
    }

    /// Prepares an already cut-out region for the current edit.
    public static func prepare(cutOut: CutOut, layout: Layout, graph: EditGraph,
                               context: RenderContext) -> PreparedRegion {
        let actual = Double(cutOut.width) / Double(layout.regionWidth)
        let small = layout.small.map { small in
            // Its filters are as deep as the photo's, whatever its own size was rounded to.
            let shrink = Float(small.size.scale / Double(1 << small.size.halvings))
            return PreparedRegion.Small(image: cutOut.small!.image, graph: graph, context: context.with {
                $0.pixelScale = $0.scale * Float(small.size.scale)
                $0.scale *= shrink
                $0.wholeImageLongEdge = Float(layout.wholeLongEdge) * shrink
                $0.wholeCroppedLongEdge = Float(layout.croppedLongEdge) * shrink
            }, level: small.level, places: small.places)
        }
        var context = context
        context.scale *= Float(actual)
        context.photoPart = layout.sourcePart
        context.wholeImageLongEdge = Float(Double(layout.wholeLongEdge) * actual)
        context.wholeCroppedLongEdge = Float(Double(layout.croppedLongEdge) * actual)
        var graph = graph
        if let crop = layout.cropNode {
            if let c = layout.regionCrop {
                // Crop the region where the photo's crop cuts into it.
                var m = CropModule()
                (m.left, m.top) = (Float(c.x), Float(c.y))
                (m.right, m.bottom) = (Float(c.maxX), Float(c.maxY))
                graph.nodes[crop]?.settings = m.settings
            } else {
                graph.nodes[crop]?.enabled = false
            }
        }
        // The cut-out's own warp does their work.
        for w in layout.warps { graph.nodes[w.node]?.enabled = false }
        return PreparedRegion(image: cutOut.image, warp: cutOut.warp, graph: graph, context: context, inner: layout.inner, region: layout.region, small: small)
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
