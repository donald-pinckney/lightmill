import CoreGraphics
import Foundation
import Metal
import QuartzCore
import LightmillApple
import LightmillCore

/// The editor's preview, kept on the GPU. Renders land in textures here and
/// `MetalPreview` draws them straight to the screen. Nothing comes back to the CPU.
///
/// - `edited` and `before`: the whole photo, at preview size.
/// - `detail`: when zoomed in past the preview's resolution, the visible part rendered
///   from the full-resolution original at screen resolution ("true zoom"), drawn over
///   `edited` where it belongs.
///
/// Textures are either SDR (8-bit, sRGB-encoded Display P3, exactly what an export holds)
/// or HDR (half-float linear Display P3, up to the screen's headroom). The draw converts
/// when a texture and the layer differ, for the moment after HDR is switched.
///
/// Ordering: renders and draws share one command queue, so work runs in the order it's
/// submitted. A render only ever writes into a texture that isn't on screen, and the lock
/// makes sure any draw of a texture is submitted before a render can pick it to write into.
final class PreviewSurface: @unchecked Sendable {
    enum Slot: Hashable { case edited, before, detail }

    struct Entry {
        let texture: MTLTexture
        /// Linear half floats (HDR) rather than sRGB-encoded bytes.
        let linear: Bool
        /// Which part of the finished photo it shows, and where that is in the texture.
        let region: NormalizedRect
        let inner: NormalizedRect
    }

    let device: MTLDevice
    let queue: MTLCommandQueue
    private var pipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private let sampler: MTLSamplerState
    private let library: MTLLibrary
    private let lock = NSLock()
    private var shown: [Slot: Entry] = [:]
    /// Textures not on screen, ready to render into.
    private var spare: [MTLTexture] = []
    private var changed: (() -> Void)?

    static let sdrFormat = MTLPixelFormat.bgra8Unorm
    static let hdrFormat = MTLPixelFormat.rgba16Float

    init?(device: MTLDevice, queue: MTLCommandQueue) {
        guard let library = try? device.makeLibrary(source: Self.shaders, options: nil) else { return nil }
        let s = MTLSamplerDescriptor()
        s.minFilter = .linear
        s.magFilter = .linear
        s.mipFilter = .linear
        s.sAddressMode = .clampToEdge
        s.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: s) else { return nil }
        self.device = device
        self.queue = queue
        self.library = library
        self.sampler = sampler
        guard pipeline(Self.sdrFormat) != nil, pipeline(Self.hdrFormat) != nil else { return nil }
    }

    private func pipeline(_ format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let p = pipelines[format] { return p }
        guard let vertex = library.makeFunction(name: "preview_vertex"),
              let fragment = library.makeFunction(name: "preview_fragment") else { return nil }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = vertex
        d.fragmentFunction = fragment
        d.colorAttachments[0].pixelFormat = format
        let p = try? device.makeRenderPipelineState(descriptor: d)
        pipelines[format] = p
        return p
    }

    /// Called on the main thread when a slot gets a new image (or loses one).
    func onChange(_ action: (() -> Void)?) {
        lock.withLock { changed = action }
    }

    /// The size of a whole-photo slot's image, in pixels.
    func imageSize(_ slot: Slot) -> SIMD2<Double>? {
        lock.withLock { shown[slot].map { SIMD2(Double($0.texture.width), Double($0.texture.height)) } }
    }

    // MARK: Rendering into it

    /// A texture to render the next image into: never one on screen.
    func nextTexture(width: Int, height: Int, hdr: Bool) throws -> MTLTexture {
        let format: MTLPixelFormat = hdr ? .rgba16Float : .rgba8Unorm
        return try lock.withLock {
            if let i = spare.firstIndex(where: { $0.width == width && $0.height == height && $0.pixelFormat == format }) {
                return spare.remove(at: i)
            }
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: true)
            d.usage = [.shaderRead]
            d.storageMode = .private
            guard let texture = device.makeTexture(descriptor: d) else {
                throw PhotoFileError(errorDescription: String(localized: "Couldn't make the preview texture."))
            }
            return texture
        }
    }

    /// Shows a rendered texture in `slot`. The one it replaces goes back to the pool.
    func present(_ texture: MTLTexture, in slot: Slot, linear: Bool, region: NormalizedRect = .full,
                 inner: NormalizedRect = .full) {
        update(slot, Entry(texture: texture, linear: linear, region: region, inner: inner))
    }

    /// Stops showing `slot` (a detail render that no longer matches the edit).
    func clear(_ slot: Slot) {
        update(slot, nil)
    }

    private func update(_ slot: Slot, _ entry: Entry?) {
        let action: (() -> Void)? = lock.withLock {
            if let old = shown[slot]?.texture {
                spare.append(old)
                // A few spares: the editor alternates a live and a sharp size, plus detail.
                if spare.count > 4 { spare.removeFirst(spare.count - 4) }
            }
            shown[slot] = entry
            return changed
        }
        if let action { DispatchQueue.main.async(execute: action) }
    }

    // MARK: Drawing it

    /// Draws `slot` (or the edit, if it's empty) into `layer`, placed by `viewport`, then
    /// the detail over it when showing the edit. `view` is the layer's size in the
    /// viewport's units (points).
    func draw(_ slot: Slot, in layer: CAMetalLayer, viewport: Viewport, view: SIMD2<Double>) {
        guard layer.drawableSize.width > 0, layer.drawableSize.height > 0,
              let pipeline = pipeline(layer.pixelFormat),
              let drawable = layer.nextDrawable() else { return }
        let layerIsLinear = layer.pixelFormat == Self.hdrFormat
        lock.withLock {
            guard let buffer = queue.makeCommandBuffer() else { return }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = Self.surround(linear: layerIsLinear)
            pass.colorAttachments[0].storeAction = .store
            guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentSamplerState(sampler, index: 0)

            if let base = shown[slot] ?? shown[.edited] {
                let image = SIMD2(Double(base.texture.width), Double(base.texture.height))
                draw(base, image: image, layerIsLinear: layerIsLinear, viewport: viewport, view: view, encoder: encoder)
                if slot == .edited, let detail = shown[.detail] {
                    draw(detail, image: image, layerIsLinear: layerIsLinear, viewport: viewport, view: view, encoder: encoder)
                }
            }
            encoder.endEncoding()
            buffer.present(drawable)
            // Submitted while locked: a render can't pick these textures until it's queued.
            buffer.commit()
        }
    }

    /// The color around the photo (`Theme.surround`). The HDR layer is linear; the SDR one
    /// stores sRGB codes.
    static func surround(linear: Bool) -> MTLClearColor {
        func channel(_ shift: UInt32) -> Double {
            let code = Double((Theme.surroundHex >> shift) & 0xFF) / 255
            return linear ? Double(Transfer.srgbDecode(Float(code))) : code
        }
        return MTLClearColor(red: channel(16), green: channel(8), blue: channel(0), alpha: 1)
    }

    private func draw(_ entry: Entry, image: SIMD2<Double>, layerIsLinear: Bool, viewport: Viewport,
                      view: SIMD2<Double>, encoder: MTLRenderCommandEncoder) {
        var placement = Placement(
            quad: viewport.quad(image: image, view: view, region: entry.region),
            uv: SIMD4(Float(entry.inner.x), Float(entry.inner.y), Float(entry.inner.width), Float(entry.inner.height)))
        // 0: as is; 1: sRGB bytes onto a linear (HDR) layer; 2: linear onto an SDR layer.
        var mode: Int32 = entry.linear == layerIsLinear ? 0 : (layerIsLinear ? 1 : 2)
        encoder.setVertexBytes(&placement, length: MemoryLayout<Placement>.stride, index: 0)
        encoder.setFragmentBytes(&mode, length: MemoryLayout<Int32>.size, index: 0)
        encoder.setFragmentTexture(entry.texture, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    /// Where a texture goes: the quad (scale, offset in device coordinates) and the part
    /// of the texture to show (origin, size).
    struct Placement {
        var quad: SIMD4<Float>
        var uv: SIMD4<Float>
    }

    static let shaders = """
    #include <metal_stdlib>
    using namespace metal;

    struct Placement {
        float4 quad;   // scale.xy, offset.zw
        float4 uv;     // origin.xy, size.zw
    };

    struct Varyings {
        float4 position [[position]];
        float2 uv;
    };

    constant float2 corners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };

    vertex Varyings preview_vertex(uint vid [[vertex_id]], constant Placement &p [[buffer(0)]]) {
        float2 c = corners[vid];
        Varyings out;
        out.position = float4(c * p.quad.xy + p.quad.zw, 0.0, 1.0);
        out.uv = p.uv.xy + float2(c.x * 0.5 + 0.5, 0.5 - c.y * 0.5) * p.uv.zw;
        return out;
    }

    float srgb_decode(float v) { return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4); }
    float srgb_encode(float v) {
        v = clamp(v, 0.0, 1.0);
        return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
    }

    fragment float4 preview_fragment(Varyings in [[stage_in]], texture2d<float> image [[texture(0)]],
                                     sampler s [[sampler(0)]], constant int &mode [[buffer(0)]]) {
        float3 c = image.sample(s, in.uv).rgb;
        if (mode == 1) {
            c = float3(srgb_decode(c.r), srgb_decode(c.g), srgb_decode(c.b));
        } else if (mode == 2) {
            c = float3(srgb_encode(c.r), srgb_encode(c.g), srgb_encode(c.b));
        }
        return float4(c, 1.0);
    }
    """
}
