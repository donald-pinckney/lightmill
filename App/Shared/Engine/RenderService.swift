import CoreGraphics
import Foundation
import Metal
import LightmillApple
import LightmillCore
import LightmillGPU

/// Renders edits off the main thread. Uses the GPU (Metal) when available and falls back
/// to the CPU reference pipeline otherwise.
actor RenderService {
    private let gpu: GPURenderer?

    init(backend: GPUBackend? = GPUBackends.makeDefault()) {
        gpu = backend.map(GPURenderer.init(backend:))
    }

    var usesGPU: Bool { gpu != nil }

    /// A full-precision render, for export.
    func render(_ photo: DecodedPhoto, graph: EditGraph) throws -> RenderResult {
        if let gpu {
            return try gpu.render(photo.image, graph: graph, context: photo.context)
        }
        return Pipeline.render(photo.image, graph: graph, context: photo.context)
    }

    /// Renders for the screen, in Display P3.
    ///
    /// On the GPU the image is encoded to 8-bit there, so little comes back. Pass the same
    /// `sourceKey` for repeated renders of one image (a slider drag): the photo then stays
    /// on the GPU instead of being uploaded for every frame. The key must change whenever
    /// the image does (another photo, another size).
    func renderImage(_ photo: DecodedPhoto, graph: EditGraph, sourceKey: String? = nil) throws -> (CGImage, [RenderNote]) {
        if let gpu {
            let out = try gpu.renderDisplay(photo.image, graph: graph, context: photo.context,
                                            space: .displayP3, sourceKey: sourceKey)
            return (try Self.cgImage(rgba: out.rgba, width: out.width, height: out.height, space: .displayP3), out.notes)
        }
        let result = Pipeline.render(photo.image, graph: graph, context: photo.context)
        return (try Self.cgImage(result.image, space: .displayP3), result.notes)
    }

    /// Renders the editor's preview straight into `surface`'s `slot`, which `MetalPreview`
    /// draws: the edit runs on the GPU, is encoded for the screen there, and is copied into
    /// a texture without leaving it.
    ///
    /// - Parameter id: names the photo, for telling whether a zoomed-in piece belongs to it.
    func renderToSurface(_ photo: DecodedPhoto, id: String, graph: EditGraph, sourceKey: String?,
                         surface: PreviewSurface, slot: PreviewSurface.Slot) throws -> [RenderNote] {
        let subject = PreviewSurface.Slots.Subject(photo: id, shape: RegionRender.shape(graph, context: photo.context))
        return try renderToSurface(photo.image, graph: graph, context: photo.context,
                                   sourceKey: sourceKey, surface: surface) { texture in
            surface.present(texture, in: slot, of: subject)
        }
    }

    /// Renders the red picture of where a mask is into the surface's overlay slot, at the size of
    /// the preview: gradients are smooth, so it looks the same zoomed in. A mask that's off has
    /// none.
    func renderOverlay(of mask: NodeID, _ photo: DecodedPhoto, id: String, graph: EditGraph, surface: PreviewSurface) throws {
        let subject = PreviewSurface.Slots.Subject(photo: id, shape: RegionRender.shape(graph, context: photo.context))
        var isShown = false
        try render(to: surface, present: { surface.present($0, in: .overlay, of: subject); isShown = true }) { gpu, deliver in
            let size = try gpu.renderMaskOverlay(of: mask, photo: photo.image, graph: graph, context: photo.context, deliver: deliver)
            return (size?.width ?? 0, size?.height ?? 0, [])
        }
        if !isShown { surface.hide(.overlay) }
    }

    /// The cut-out source for the last detail layout, so moving a slider while zoomed in
    /// doesn't cut it out of the full-resolution photo again. The small copy of the photo in it,
    /// if the edit needs one, is used again for other layouts too, as long as the zoom stays.
    private var detailSource: (key: String, layout: RegionRender.Layout, cutOut: RegionRender.CutOut)?

    /// Renders the visible part of the photo from the full-resolution original into the
    /// surface's detail slot ("true zoom"): `piece` of the finished photo, at `scale`
    /// output pixels per original pixel. It's only shown if it's still wanted when it's done.
    ///
    /// - Parameters:
    ///   - full: the original at full resolution, held compactly; only the cut-out comes
    ///     back as floats.
    ///   - sourceID: names `full` (photo and decode), for reusing its cut-outs.
    func renderDetail(_ full: CompactImage, context: RenderContext, sourceID: String, graph: EditGraph,
                      piece: PreviewSurface.Slots.Piece, scale: Double, surface: PreviewSurface) throws {
        guard surface.wanted == piece else { return }
        guard let layout = RegionRender.layout(sourceWidth: full.width, sourceHeight: full.height,
                                               graph: graph, context: context, region: piece.region, scale: scale) else { return }
        let cutOut: RegionRender.CutOut
        let cached = detailSource?.key == sourceID ? detailSource : nil
        if let cached, cached.layout == layout {
            cutOut = cached.cutOut
        } else {
            cutOut = RegionRender.cutOut(full, layout, small: cached?.cutOut.small)
            detailSource = (sourceID, layout, cutOut)
        }
        let prepared = RegionRender.prepare(cutOut: cutOut, layout: layout, graph: graph, context: context)
        try render(to: surface, present: { surface.present($0, region: prepared.region, inner: prepared.inner, for: piece) }) { gpu, deliver in
            // Keyed by the layout too, so the cut-out stays on the GPU while sliders move.
            try gpu.renderDisplay(prepared, space: .displayP3, sourceKey: Self.detailKey(sourceID, layout), smallKey: Self.smallKey(sourceID), deliver: deliver)
        }
    }

    private static func detailKey(_ sourceID: String, _ layout: RegionRender.Layout) -> String { "\(sourceID)|\(layout.hashValue)" }
    private static func smallKey(_ sourceID: String) -> String { "\(sourceID)|small" }

    /// Lets go of what `renderDetail` keeps, when the photo closes. The next detail makes it
    /// again.
    func closeDetail(sourceID: String) {
        guard let detail = detailSource, detail.key == sourceID else { return }
        for key in [Self.detailKey(sourceID, detail.layout), Self.smallKey(sourceID)] { gpu?.forget(sourceKey: key) }
        detailSource = nil
    }

    private func renderToSurface(_ image: ImageBuffer, graph: EditGraph, context: RenderContext, sourceKey: String?,
                                 surface: PreviewSurface, present: (MTLTexture) -> Void) throws -> [RenderNote] {
        try render(to: surface, present: present) { gpu, deliver in
            try gpu.renderDisplay(image, graph: graph, context: context, space: .displayP3, sourceKey: sourceKey, deliver: deliver)
        }
    }

    /// Runs a render that ends in one of the surface's textures.
    @discardableResult
    private func render(to surface: PreviewSurface, present: (MTLTexture) -> Void,
                        _ run: (GPURenderer, (GPUBuffer, Int, Int) throws -> Void) throws -> (width: Int, height: Int, notes: [RenderNote])) throws -> [RenderNote] {
        guard let gpu, let metal = gpu.backend as? MetalBackend else {
            throw PhotoFileError(errorDescription: String(localized: "The preview needs Metal."))
        }
        var target: MTLTexture?
        let result = try run(gpu) { encoded, width, height in
            let texture = try surface.nextTexture(width: width, height: height)
            try metal.copy(encoded, width: width, height: height, to: texture)
            target = texture
        }
        if let target { present(target) }
        return result.notes
    }

    static func cgImage(_ image: ImageBuffer, space: OutputEncoder.Space) throws -> CGImage {
        try PhotoWriter.cgImage(image, space: space)
    }

    static func cgImage(rgba bytes: [UInt8], width: Int, height: Int, space: OutputEncoder.Space) throws -> CGImage {
        try PhotoWriter.cgImage(rgba: bytes, width: width, height: height, space: space)
    }
}
