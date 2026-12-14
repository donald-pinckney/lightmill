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
    /// - Parameter hdrPeak: the screen's headroom for an HDR preview (tone mapping lets
    ///   highlights go up to it), or nil for SDR.
    func renderToSurface(_ photo: DecodedPhoto, history: EditHistory, sourceKey: String?,
                         surface: PreviewSurface, slot: PreviewSurface.Slot, hdrPeak: Float? = nil) throws -> [RenderNote] {
        var context = photo.context
        context.displayPeak = hdrPeak ?? 1
        return try renderToSurface(photo.image, history: history, context: context, sourceKey: sourceKey,
                                   surface: surface, slot: slot, hdrPeak: hdrPeak, region: .full, inner: .full)
    }

    /// The cut-out source for the last detail layout, so moving a slider while zoomed in
    /// doesn't cut it out of the full-resolution photo again.
    private var detailSource: (key: String, layout: RegionRender.Layout, image: ImageBuffer)?

    /// Renders the visible part of the photo from the full-resolution original into the
    /// surface's detail slot ("true zoom"): `region` of the finished photo, at `scale`
    /// output pixels per original pixel.
    ///
    /// - Parameters:
    ///   - full: the original at full resolution, held compactly; only the cut-out comes
    ///     back as floats.
    ///   - sourceID: names `full` (photo and decode), for reusing its cut-outs.
    func renderDetail(_ full: CompactImage, context: RenderContext, sourceID: String, history: EditHistory,
                      region: NormalizedRect, scale: Double, surface: PreviewSurface, hdrPeak: Float?) throws {
        var context = context
        context.displayPeak = hdrPeak ?? 1
        guard let layout = RegionRender.layout(sourceWidth: full.width, sourceHeight: full.height,
                                               history: history, context: context, region: region, scale: scale) else {
            surface.clear(.detail)
            return
        }
        let image: ImageBuffer
        if let cached = detailSource, cached.key == sourceID, cached.layout == layout {
            image = cached.image
        } else {
            image = RegionRender.cutOut(full, layout)
            detailSource = (sourceID, layout, image)
        }
        let prepared = RegionRender.prepare(cutOut: image, layout: layout, history: history, context: context)
        // Keyed by the layout too, so the cut-out stays on the GPU while sliders move.
        _ = try renderToSurface(prepared.image, history: prepared.history, context: prepared.context,
                                sourceKey: "\(sourceID)|\(layout.hashValue)", surface: surface, slot: .detail,
                                hdrPeak: hdrPeak, region: prepared.region, inner: prepared.inner)
    }

    private func renderToSurface(_ image: ImageBuffer, history: EditHistory, context: RenderContext, sourceKey: String?,
                                 surface: PreviewSurface, slot: PreviewSurface.Slot, hdrPeak: Float?,
                                 region: NormalizedRect, inner: NormalizedRect) throws -> [RenderNote] {
        guard let gpu, let metal = gpu.backend as? MetalBackend else {
            throw RawDecoder.Failure(errorDescription: String(localized: "The preview needs Metal."))
        }
        let encoding: GPURenderer.DisplayEncoding = hdrPeak.map { .extendedLinear(peak: $0) } ?? .sdr
        var target: MTLTexture?
        let result = try gpu.renderDisplay(image, history: history, context: context, space: .displayP3,
                                           encoding: encoding, sourceKey: sourceKey) { encoded, width, height in
            let texture = try surface.nextTexture(width: width, height: height, hdr: hdrPeak != nil)
            try metal.copy(encoded, width: width, height: height, bytesPerPixel: encoding.bytesPerPixel, to: texture)
            target = texture
        }
        if let target { surface.present(target, in: slot, linear: hdrPeak != nil, region: region, inner: inner) }
        return result.notes
    }

    static func cgImage(_ image: ImageBuffer, space: OutputEncoder.Space) throws -> CGImage {
        try PhotoWriter.cgImage(image, space: space)
    }

    static func cgImage(rgba bytes: [UInt8], width: Int, height: Int, space: OutputEncoder.Space) throws -> CGImage {
        try PhotoWriter.cgImage(rgba: bytes, width: width, height: height, space: space)
    }
}
