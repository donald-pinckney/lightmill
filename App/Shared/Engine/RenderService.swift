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
    func render(_ photo: DecodedPhoto, history: EditHistory) throws -> RenderResult {
        if let gpu {
            return try gpu.render(photo.image, history: history, context: photo.context)
        }
        return Pipeline.render(photo.image, history: history, context: photo.context)
    }

    /// Renders for the screen, in Display P3.
    ///
    /// On the GPU the image is encoded to 8-bit there, so little comes back. Pass the same
    /// `sourceKey` for repeated renders of one image (a slider drag): the photo then stays
    /// on the GPU instead of being uploaded for every frame. The key must change whenever
    /// the image does (another photo, another size).
    func renderImage(_ photo: DecodedPhoto, history: EditHistory, sourceKey: String? = nil) throws -> (CGImage, [RenderNote]) {
        if let gpu {
            let out = try gpu.renderDisplay(photo.image, history: history, context: photo.context,
                                            space: .displayP3, sourceKey: sourceKey)
            return (try Self.cgImage(rgba: out.rgba, width: out.width, height: out.height, space: .displayP3), out.notes)
        }
        let result = Pipeline.render(photo.image, history: history, context: photo.context)
        return (try Self.cgImage(result.image, space: .displayP3), result.notes)
    }

    /// Renders the editor's preview straight into `surface`'s `slot`, which `MetalPreview`
    /// draws: the edit runs on the GPU, is encoded for the screen there, and is copied into
    /// a texture without leaving it.
    ///
    /// - Parameter id: names the photo, for telling whether a zoomed-in piece belongs to it.
    func renderToSurface(_ photo: DecodedPhoto, id: String, history: EditHistory, sourceKey: String?,
                         surface: PreviewSurface, slot: PreviewSurface.Slot) throws -> [RenderNote] {
        let subject = PreviewSurface.Slots.Subject(photo: id, shape: RegionRender.shape(history, context: photo.context))
        return try renderToSurface(photo.image, graph: Pipeline.graph(history, isRaw: photo.context.sceneReferred), context: photo.context,
                                   sourceKey: sourceKey, surface: surface) { texture in
            surface.present(texture, in: slot, of: subject)
        }
    }

    /// The cut-out source for the last detail layout, so moving a slider while zoomed in
    /// doesn't cut it out of the full-resolution photo again.
    private var detailSource: (key: String, layout: RegionRender.Layout, cutOut: RegionRender.CutOut)?

    /// Renders the visible part of the photo from the full-resolution original into the
    /// surface's detail slot ("true zoom"): `piece` of the finished photo, at `scale`
    /// output pixels per original pixel. It's only shown if it's still wanted when it's done.
    ///
    /// - Parameters:
    ///   - full: the original at full resolution, held compactly; only the cut-out comes
    ///     back as floats.
    ///   - sourceID: names `full` (photo and decode), for reusing its cut-outs.
    func renderDetail(_ full: CompactImage, context: RenderContext, sourceID: String, history: EditHistory,
                      piece: PreviewSurface.Slots.Piece, scale: Double, surface: PreviewSurface) throws {
        guard surface.wanted == piece else { return }
        guard let layout = RegionRender.layout(sourceWidth: full.width, sourceHeight: full.height,
                                               history: history, context: context, region: piece.region, scale: scale) else { return }
        let cutOut: RegionRender.CutOut
        if let cached = detailSource, cached.key == sourceID, cached.layout == layout {
            cutOut = cached.cutOut
        } else {
            cutOut = RegionRender.cutOut(full, layout)
            detailSource = (sourceID, layout, cutOut)
        }
        let prepared = RegionRender.prepare(cutOut: cutOut, layout: layout, history: history, context: context)
        // Keyed by the layout too, so the cut-out stays on the GPU while sliders move.
        _ = try renderToSurface(prepared.image, warp: prepared.warp, graph: prepared.graph, context: prepared.context,
                                sourceKey: "\(sourceID)|\(layout.hashValue)", surface: surface) { texture in
            surface.present(texture, region: prepared.region, inner: prepared.inner, for: piece)
        }
    }

    private func renderToSurface(_ image: ImageBuffer, warp: PixelWarp? = nil, graph: EditGraph,
                                 context: RenderContext, sourceKey: String?,
                                 surface: PreviewSurface, present: (MTLTexture) -> Void) throws -> [RenderNote] {
        guard let gpu, let metal = gpu.backend as? MetalBackend else {
            throw PhotoFileError(errorDescription: String(localized: "The preview needs Metal."))
        }
        var target: MTLTexture?
        let result = try gpu.renderDisplay(image, warp: warp, graph: graph, context: context, space: .displayP3,
                                           sourceKey: sourceKey) { encoded, width, height in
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
