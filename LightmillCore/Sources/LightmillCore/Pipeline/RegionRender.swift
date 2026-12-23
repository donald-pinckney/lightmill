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

    /// `graph` as darktable's history, for the GPU renderer (until #131).
    public var history: EditHistory { changedHistory ?? EditHistory(graph) }
    /// The one the region was prepared from, with the same changes: much quicker.
    var changedHistory: EditHistory?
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
/// through the region's warp. Only the picture's own geometry is mapped back, not any that's
/// on a mask's branch alone: nothing makes such an edit.
///
/// A filter that sizes itself from the whole photo has to run where this expects it, before
/// or after Crop (`misplaced`).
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
        /// The region's oriented origin snaps to multiples of this, so pyramid filters
        /// (local contrast) sample the same grid as in a whole render.
        var alignment: Int
    }

    static func geometry(sourceWidth w: Int, sourceHeight h: Int, plan: PipelinePlan, context: RenderContext) -> Geometry {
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
            let reach = step.module.reach(longEdge: Float(max(ow, oh)))
            // A mask made before the warps can be from the cut-out or, if the edit has its own
            // order, from what the region's warp gives: with both margins it's right either way.
            if i < split || !warps.isEmpty && !onPath.contains(step.node) && step.type.frame.isEmpty { margin.before += reach }
            if i >= split { margin.after += reach }
            margins[step.node] = margin
        }
        let margin = plan.steps.last.flatMap { margins[$0.node] } ?? (0, 0)
        // Local contrast runs after Crop: its grid starts at the crop's corner, and its
        // depth comes from the cropped photo.
        let alignment = plan.steps.contains { $0.module is LocalContrastModule }
            ? 1 << (LocalContrastModule.levels(longEdge: Float(max(crop.x1 - crop.x0, crop.y1 - crop.y0))) - 1) : 1
        return Geometry(warps: warps, warped: (ww, wh), orientation: orientation, oriented: (ow, oh), crop: crop,
                        cropNode: cropNode, reach: margin.after, sourceReach: margin.before, alignment: alignment)
    }

    /// The filters that a region doesn't show quite as a whole render does, because of where
    /// they are in this edit. Local Contrast takes its size and its grid from the cropped
    /// photo, Tone Equalizer its size from the whole one: true in Lightmill's order, but an
    /// edit from darktable can have its own. Sharpen and Denoise look equally far in any
    /// photo. A new tool whose `reach` isn't 0 is reported until it's added here.
    static func misplaced(_ plan: PipelinePlan) -> [NodeID] {
        let crops = Set(plan.steps.filter { $0.module is CropModule }.map(\.node))
        return plan.steps.filter { step in
            guard step.module.reach(longEdge: 1000) > 0, !crops.isEmpty else { return false }
            let isAfterCrop = !crops.isDisjoint(with: step.type.frame)
            switch step.module {
            case is SharpenModule, is DenoiseModule: return false
            case is LocalContrastModule: return !isAfterCrop
            case is ToneEqualizerModule: return isAfterCrop
            default: return true
            }
        }.map(\.node)
    }

    private static func plan(_ graph: EditGraph, _ context: RenderContext) -> PipelinePlan {
        Pipeline.plan(graph, sceneReferred: context.sceneReferred, camera: context.camera)
    }

    /// The finished photo's size for a source of this size: after orientation and crop.
    public static func outputSize(sourceWidth: Int, sourceHeight: Int, graph: EditGraph,
                                  context: RenderContext) -> (width: Int, height: Int) {
        let g = geometry(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: plan(graph, context), context: context)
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
        for step in plan(graph, context).path {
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
    }

    /// The layout for `region` of the finished photo at `scale` output pixels per source
    /// pixel (at most 1), or nil for an empty region.
    public static func layout(sourceWidth: Int, sourceHeight: Int, graph: EditGraph, context: RenderContext,
                              region: NormalizedRect, scale: Double) -> Layout? {
        layout(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: plan(graph, context), context: context, region: region, scale: scale)
    }

    static func layout(sourceWidth: Int, sourceHeight: Int, plan: PipelinePlan, context: RenderContext,
                       region requested: NormalizedRect, scale: Double) -> Layout? {
        let g = geometry(sourceWidth: sourceWidth, sourceHeight: sourceHeight, plan: plan, context: context)
        let r = requested.clamped
        guard !r.isEmpty else { return nil }
        let cw = Double(g.crop.x1 - g.crop.x0), ch = Double(g.crop.y1 - g.crop.y0)

        // The region in oriented source pixels, then widened by the filters' reach.
        let fx0 = Double(g.crop.x0) + r.x * cw, fy0 = Double(g.crop.y0) + r.y * ch
        let fx1 = Double(g.crop.x0) + r.maxX * cw, fy1 = Double(g.crop.y0) + r.maxY * ch
        // The origin on the alignment grid that starts at the crop's corner (the nearest
        // grid line inside the photo if the margin would reach past its edge).
        func snapped(_ v: Int, _ origin: Int) -> Int {
            let a = g.alignment
            let k = Int((Double(v - g.reach - origin) / Double(a)).rounded(.down))
            return max(origin + k * a, origin % a)
        }
        let ex0 = snapped(Int(fx0.rounded(.down)), g.crop.x0), ey0 = snapped(Int(fy0.rounded(.down)), g.crop.y0)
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
            sx = (clamp(Int(x0.rounded(.down)) - margin, 0, sourceWidth - 1), clamp(Int(x1.rounded(.up)) + margin + 1, 1, sourceWidth))
            sy = (clamp(Int(y0.rounded(.down)) - margin, 0, sourceHeight - 1), clamp(Int(y1.rounded(.up)) + margin + 1, 1, sourceHeight))
            if sx.1 <= sx.0 { sx.1 = min(sx.0 + 1, sourceWidth) }
            if sy.1 <= sy.0 { sy.1 = min(sy.0 + 1, sourceHeight) }
        }

        let longEdge = max(rx.1 - rx.0, ry.1 - ry.0)
        let s = min(max(scale, 1e-4), 1)
        let ew = Double(ex1 - ex0), eh = Double(ey1 - ey0)
        // The part of the rectangle inside the crop (oriented pixels).
        let ix0 = Double(max(g.crop.x0, ex0)), iy0 = Double(max(g.crop.y0, ey0))
        let ix1 = Double(min(g.crop.x1, ex1)), iy1 = Double(min(g.crop.y1, ey1))
        let iw = ix1 - ix0, ih = iy1 - iy0
        let regionCrop: NormalizedRect? = (iw == ew && ih == eh) ? nil
            : NormalizedRect(x: (ix0 - Double(ex0)) / ew, y: (iy0 - Double(ey0)) / eh, width: iw / ew, height: ih / eh)
        return Layout(sourceX: sx.0, sourceY: sy.0, sourceWidth: sx.1 - sx.0, sourceHeight: sy.1 - sy.0,
                      regionX: rx.0, regionY: ry.0, regionWidth: rx.1 - rx.0, regionHeight: ry.1 - ry.0, warps: g.warps,
                      renderedLongEdge: s < 1 ? max(1, Int((Double(longEdge) * s).rounded())) : longEdge,
                      wholeLongEdge: max(g.oriented.w, g.oriented.h),
                      croppedLongEdge: max(g.crop.x1 - g.crop.x0, g.crop.y1 - g.crop.y0),
                      inner: NormalizedRect(x: (fx0 - ix0) / iw, y: (fy0 - iy0) / ih,
                                            width: (fx1 - fx0) / iw, height: (fy1 - fy0) / ih),
                      region: r, cropNode: g.cropNode, regionCrop: regionCrop)
    }

    /// The source pixels a layout needs, resampled, and the warp that makes the region's
    /// rectangle of them, if any.
    public struct CutOut: Sendable {
        public var image: ImageBuffer
        public var warp: PixelWarp?
        /// The rectangle's width once warped.
        var width: Int { warp?.width ?? image.width }
    }

    public static func cutOut(_ source: ImageBuffer, _ layout: Layout) -> CutOut {
        resample(source.cropped(x: layout.sourceX, y: layout.sourceY, width: layout.sourceWidth, height: layout.sourceHeight), layout)
    }

    /// The same, from a compactly held source (the editor keeps its full-resolution
    /// original this way): only the cut-out comes back as floats.
    public static func cutOut(_ source: CompactImage, _ layout: Layout) -> CutOut {
        resample(source.cropped(x: layout.sourceX, y: layout.sourceY, width: layout.sourceWidth, height: layout.sourceHeight), layout)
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
        var context = context
        context.scale *= Float(actual)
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
        return PreparedRegion(image: cutOut.image, warp: cutOut.warp, graph: graph, context: context, inner: layout.inner, region: layout.region)
    }

    /// Prepares `region` of the finished photo for rendering at `scale` output pixels per
    /// pixel of `source` (at most 1). Returns nil for an empty region.
    public static func prepare(source: ImageBuffer, graph: EditGraph, context: RenderContext,
                               region: NormalizedRect, scale: Double) -> PreparedRegion? {
        guard let layout = layout(sourceWidth: source.width, sourceHeight: source.height, graph: graph,
                                  context: context, region: region, scale: scale) else { return nil }
        return prepare(cutOut: cutOut(source, layout), layout: layout, graph: graph, context: context)
    }
}

/// The same for an edit that's still darktable's history, until the apps hold graphs (#132).
public extension RegionRender {
    private static func graph(_ history: EditHistory, _ context: RenderContext) -> EditGraph {
        Pipeline.graph(history, isRaw: context.sceneReferred)
    }

    static func outputSize(sourceWidth: Int, sourceHeight: Int, history: EditHistory, context: RenderContext) -> (width: Int, height: Int) {
        outputSize(sourceWidth: sourceWidth, sourceHeight: sourceHeight, graph: graph(history, context), context: context)
    }

    static func shape(_ history: EditHistory, context: RenderContext) -> Shape { shape(graph(history, context), context: context) }

    static func layout(sourceWidth: Int, sourceHeight: Int, history: EditHistory, context: RenderContext,
                       region: NormalizedRect, scale: Double) -> Layout? {
        layout(sourceWidth: sourceWidth, sourceHeight: sourceHeight, graph: graph(history, context), context: context, region: region, scale: scale)
    }

    static func prepare(cutOut: CutOut, layout: Layout, history: EditHistory, context: RenderContext) -> PreparedRegion {
        let graph = graph(history, context), instances = graph.darktableInstances(graph.path())
        var region = prepare(cutOut: cutOut, layout: layout, graph: graph, context: context), history = history
        for id in layout.warps.map(\.node) + [layout.cropNode].compactMap({ $0 }) {
            guard let node = region.graph.nodes[id], let instance = instances[id] else { continue }
            if node.enabled, let crop = try? CropModule(settings: node.settings) {
                history.update(crop, multiPriority: instance.multiPriority)
            } else {
                history.setEnabled(false, for: instance)
            }
        }
        region.changedHistory = history
        return region
    }

    static func prepare(source: ImageBuffer, history: EditHistory, context: RenderContext,
                        region: NormalizedRect, scale: Double) -> PreparedRegion? {
        guard let layout = layout(sourceWidth: source.width, sourceHeight: source.height, history: history,
                                  context: context, region: region, scale: scale) else { return nil }
        return prepare(cutOut: cutOut(source, layout), layout: layout, history: history, context: context)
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
