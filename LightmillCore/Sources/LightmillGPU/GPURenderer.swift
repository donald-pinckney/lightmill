import Foundation
import LightmillCore

/// The image and scratch buffers for one render size, kept between renders so dragging a
/// slider doesn't reallocate.
public final class GPUFrame {
    public let backend: GPUBackend
    public let width: Int
    public let height: Int
    /// The image, float4 per pixel.
    public let image: GPUBuffer
    private var scratch: [String: GPUBuffer] = [:]
    /// What the "source" scratch buffer holds, for `GPURenderer.renderDisplay`.
    var cachedSource: SourceKey?
    /// The noise measured from it, when the edit denoises and the context had none.
    var cachedNoise: NoiseProfile?

    init(backend: GPUBackend, width: Int, height: Int) throws {
        self.backend = backend
        self.width = width
        self.height = height
        image = try backend.makeBuffer(byteCount: width * height * 16)
    }

    /// A named scratch buffer of `floatsPerPixel` floats per pixel, created on first use.
    public func scratch(_ name: String, floatsPerPixel: Int) throws -> GPUBuffer {
        if let b = scratch[name] { return b }
        let b = try backend.makeBuffer(byteCount: width * height * floatsPerPixel * 4)
        scratch[name] = b
        return b
    }

    /// A named scratch buffer of `floats` floats (for buffers not the frame's size, such
    /// as pyramid levels).
    public func scratch(_ name: String, floats: Int) throws -> GPUBuffer {
        if let b = scratch[name], b.byteCount >= floats * 4 { return b }
        let b = try backend.makeBuffer(byteCount: max(floats, 1) * 4)
        scratch[name] = b
        return b
    }

    /// Queues a kernel over a `width` × `height` grid (a pyramid level, say). They're
    /// prepended to `params`.
    public func run(_ kernel: GPUKernel, _ buffers: [GPUBuffer], _ params: [Float] = [], width: Int, height: Int) throws {
        try backend.encode(kernel, buffers: buffers, params: [Float(width), Float(height)] + params, width: width, height: height)
    }

    /// Queues a kernel over the whole frame. Width and height are prepended to `params`.
    public func run(_ kernel: GPUKernel, _ buffers: [GPUBuffer], _ params: [Float] = []) throws {
        try backend.encode(kernel, buffers: buffers, params: [Float(width), Float(height)] + params,
                           width: width, height: height)
    }
}

/// A module that can run on the GPU.
public protocol GPUModule {
    func encode(on frame: GPUFrame, context: RenderContext) throws
}

/// Renders an edit on the GPU. Modules without a GPU version run on the CPU, with the
/// image moved across only when the location changes, so a run of GPU modules stays
/// on the GPU.
///
/// For the editor's live preview, `renderDisplay` adds two things:
/// - the source image stays on the GPU between renders (keyed by the caller), so a slider
///   drag doesn't upload the photo again for every frame;
/// - the output is encoded to 8-bit on the GPU, so 4 bytes a pixel come back instead of 16,
///   and the CPU does no per-pixel work.
public final class GPURenderer {
    public let backend: GPUBackend
    /// Frames for the last three sizes rendered: the editor alternates between a quick
    /// screen-size preview while dragging and a sharper one after, plus the zoomed-in
    /// detail.
    private var frames: [GPUFrame] = []

    public init(backend: GPUBackend) { self.backend = backend }

    func frame(width: Int, height: Int) throws -> GPUFrame {
        if let i = frames.firstIndex(where: { $0.width == width && $0.height == height }) {
            let f = frames.remove(at: i)
            frames.insert(f, at: 0)
            return f
        }
        let f = try GPUFrame(backend: backend, width: width, height: height)
        frames.insert(f, at: 0)
        if frames.count > 3 { frames.removeLast() }
        return f
    }

    public struct Stats: Sendable {
        public var gpuSteps = 0
        public var cpuSteps = 0
        public var transfers = 0
        /// The source was already on the GPU from an earlier render with the same key.
        public var reusedSource = false
    }

    public private(set) var lastStats = Stats()

    /// How the screen wants its pixels.
    public enum DisplayEncoding: Equatable, Sendable {
        /// 8-bit RGBA, sRGB-encoded, clipped at white.
        case sdr
        /// Half-float RGBA, linear, up to `peak` times SDR white (EDR / HDR screens).
        case extendedLinear(peak: Float)

        public var bytesPerPixel: Int { self == .sdr ? 4 : 8 }
    }

    /// An 8-bit RGBA image for the screen.
    public struct DisplayImage: Sendable {
        public var width: Int
        public var height: Int
        /// R, G, B, A bytes per pixel, gamma-encoded in the requested space.
        public var rgba: [UInt8]
        public var notes: [RenderNote]
    }

    public func render(_ source: ImageBuffer, history: EditHistory, context: RenderContext = RenderContext()) throws -> RenderResult {
        let (location, notes) = try run(source, history: history, context: context, sourceKey: nil)
        switch location {
        case .cpu(let image):
            return RenderResult(image: image, notes: notes)
        case .gpu(let f):
            try backend.flush()
            lastStats.transfers += 1
            return RenderResult(image: ImageBuffer(width: f.width, height: f.height,
                                                   pixels: backend.read(f.image, count: f.width * f.height * 4)),
                                notes: notes)
        }
    }

    /// Renders for the screen: the edit, then 8-bit encoding into `space`, on the GPU.
    ///
    /// - Parameter sourceKey: names `source` (for example the photo and preview size). When
    ///   it and the steps before the first GPU module match an earlier render, the image
    ///   already on the GPU is used instead of uploading `source` again.
    public func renderDisplay(_ source: ImageBuffer, history: EditHistory, context: RenderContext = RenderContext(),
                              space: OutputEncoder.Space, sourceKey: String? = nil) throws -> DisplayImage {
        let (f, encoded, notes) = try encodeDisplay(source, history: history, context: context, space: space,
                                                    encoding: .sdr, sourceKey: sourceKey)
        try backend.flush()
        return DisplayImage(width: f.width, height: f.height,
                            rgba: backend.readBytes(encoded, count: f.width * f.height * 4), notes: notes)
    }

    /// Renders for the screen like `renderDisplay`, but leaves the encoded pixels on the GPU
    /// and hands them to `deliver` before the work is submitted. The editor queues a copy
    /// into the texture it draws from there, so nothing comes back to the CPU at all.
    ///
    /// `deliver` gets the encoded buffer (`encoding.bytesPerPixel` a pixel) and its size.
    /// When this returns, everything, including what `deliver` queued, has finished.
    @discardableResult
    public func renderDisplay(_ source: ImageBuffer, history: EditHistory, context: RenderContext = RenderContext(),
                              space: OutputEncoder.Space, encoding: DisplayEncoding = .sdr, sourceKey: String? = nil,
                              deliver: (_ encoded: GPUBuffer, _ width: Int, _ height: Int) throws -> Void)
        throws -> (width: Int, height: Int, notes: [RenderNote]) {
        let (f, encoded, notes) = try encodeDisplay(source, history: history, context: context, space: space,
                                                    encoding: encoding, sourceKey: sourceKey)
        try deliver(encoded, f.width, f.height)
        try backend.flush()
        return (f.width, f.height, notes)
    }

    /// Queues the render and the 8-bit encoding, without submitting them.
    private func encodeDisplay(_ source: ImageBuffer, history: EditHistory, context: RenderContext,
                               space: OutputEncoder.Space, encoding: DisplayEncoding,
                               sourceKey: String?) throws -> (GPUFrame, GPUBuffer, [RenderNote]) {
        let (location, notes) = try run(source, history: history, context: context, sourceKey: sourceKey)
        let f: GPUFrame
        switch location {
        case .gpu(let frame):
            f = frame
        case .cpu(let image):
            // A CPU step came last: one upload is still cheaper than encoding on the CPU.
            f = try frame(width: image.width, height: image.height)
            backend.write(image.pixels, to: f.image)
            lastStats.transfers += 1
        }
        switch encoding {
        case .sdr:
            let encoded = try f.scratch("encoded", floatsPerPixel: 1)
            try f.run(.encode8, [f.image, encoded], space.encodeParameters)
            return (f, encoded, notes)
        case .extendedLinear(let peak):
            let encoded = try f.scratch("encoded.half", floatsPerPixel: 2)
            try f.run(.encodeHalf, [f.image, encoded], space.encodeParameters + [max(peak, 1)])
            return (f, encoded, notes)
        }
    }

    private enum Location {
        case cpu(ImageBuffer)
        case gpu(GPUFrame)
    }

    /// Runs the plan and leaves the result wherever the last step put it.
    private func run(_ source: ImageBuffer, history: EditHistory, context: RenderContext,
                     sourceKey: String?) throws -> (Location, [RenderNote]) {
        let plan = Pipeline.plan(history, sceneReferred: context.sceneReferred, camera: context.camera)
        // Denoise needs the photo's noise. The decoder's measurement normally comes in the
        // context; without one it's measured on the CPU from the image denoise receives,
        // once per cached source while a slider is dragged.
        var context = context
        let measuresNoise = context.noise == nil && plan.steps.contains { ($0.module as? DenoiseModule)?.isActive == true }
        var stats = Stats()
        var cpuImage: ImageBuffer? = source
        var gpu: GPUFrame?
        var start = 0

        if let sourceKey {
            // The steps before the first GPU module (orientation, typically) run on the
            // CPU once; their output is what stays on the GPU.
            let firstGPU = plan.steps.firstIndex { $0.module is GPUModule } ?? plan.steps.count
            let key = SourceKey(key: sourceKey, prefix: plan.steps[..<firstGPU].map(StepSignature.init))
            if let f = frames.first(where: { $0.cachedSource == key }) {
                try f.run(.copy4, [try f.scratch("source", floatsPerPixel: 4), f.image])
                stats.reusedSource = true
                gpu = f
                if measuresNoise { context.noise = f.cachedNoise }
            } else {
                var image = source
                for step in plan.steps[..<firstGPU] {
                    Pipeline.run(step, on: &image, context: context)
                    stats.cpuSteps += 1
                }
                if measuresNoise { context.noise = DenoiseModule.estimate(image, scale: context.scale) }
                let f = try frame(width: image.width, height: image.height)
                let stored = try f.scratch("source", floatsPerPixel: 4)
                backend.write(image.pixels, to: stored)
                try f.run(.copy4, [stored, f.image])
                f.cachedSource = key
                f.cachedNoise = context.noise
                stats.transfers += 1
                gpu = f
            }
            cpuImage = nil
            start = firstGPU
        }

        func toGPU() throws -> GPUFrame {
            if let gpu { return gpu }
            let img = cpuImage!
            let f = try frame(width: img.width, height: img.height)
            backend.write(img.pixels, to: f.image)
            cpuImage = nil
            gpu = f
            stats.transfers += 1
            return f
        }

        func toCPU() throws -> ImageBuffer {
            if let cpuImage { return cpuImage }
            let f = gpu!
            try backend.flush()
            let img = ImageBuffer(width: f.width, height: f.height, pixels: backend.read(f.image, count: f.width * f.height * 4))
            gpu = nil
            cpuImage = img
            stats.transfers += 1
            return img
        }

        for step in plan.steps[start...] {
            if measuresNoise, context.noise == nil, step.module is DenoiseModule {
                context.noise = DenoiseModule.estimate(try toCPU(), scale: context.scale)
            }
            if let module = step.module as? GPUModule {
                let f = try toGPU()
                if let opacity = step.opacity {
                    let before = try f.scratch("before", floatsPerPixel: 4)
                    try f.run(.copy4, [f.image, before])
                    try module.encode(on: f, context: context)
                    try f.run(.mix4, [f.image, before], [opacity])
                } else {
                    try module.encode(on: f, context: context)
                }
                stats.gpuSteps += 1
            } else {
                var img = try toCPU()
                Pipeline.run(step, on: &img, context: context)
                cpuImage = img
                stats.cpuSteps += 1
            }
        }
        lastStats = stats
        if let gpu { return (.gpu(gpu), plan.notes) }
        return (.cpu(cpuImage!), plan.notes)
    }
}

/// What's on a frame's "source" buffer: which image, after which CPU steps.
struct SourceKey: Equatable {
    let key: String
    let prefix: [StepSignature]
}

struct StepSignature: Equatable {
    let instance: ModuleInstanceID
    let params: Data
    let opacity: Float?

    init(_ step: PipelineStep) {
        instance = step.instance
        params = step.module.darktableBlob()
        opacity = step.opacity
    }
}
