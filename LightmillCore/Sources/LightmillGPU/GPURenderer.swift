import Foundation
import LightmillCore

/// The image being rendered and its scratch buffers, kept between renders so dragging a
/// slider doesn't reallocate. A frame has room for `capacity` pixels and holds images of
/// any size up to that: straightening changes the picture's size with every step.
public final class GPUFrame {
    public let backend: GPUBackend
    public private(set) var width: Int
    public private(set) var height: Int
    let capacity: Int
    /// The image, float4 per pixel.
    public private(set) var image: GPUBuffer
    private var scratch: [String: GPUBuffer] = [:]
    /// Free between a module's kernels: modules use it for whole images in between, and
    /// geometry (which can't run in place) swaps it with `image`.
    static let swap = "swap"

    init(backend: GPUBackend, width: Int, height: Int) throws {
        self.backend = backend
        self.width = width
        self.height = height
        // Rounded up, so a picture growing a little doesn't need new buffers every time.
        let step = 1 << 18
        capacity = (width * height + step - 1) / step * step
        image = try backend.makeBuffer(byteCount: capacity * 16)
    }

    /// Makes the frame hold an image of another size (within `capacity`). What's in its
    /// buffers doesn't mean anything afterwards.
    func resize(width: Int, height: Int) {
        precondition(width * height <= capacity, "larger than the frame")
        self.width = width
        self.height = height
    }

    /// Puts what `image` holds aside as the input of a pass that writes the next image, of
    /// another size perhaps, into `image`.
    func beginMove(toWidth w: Int, height h: Int) throws -> GPUBuffer {
        let input = image
        image = try scratch(Self.swap, floats: max(w * h, capacity) * 4)
        scratch[Self.swap] = input
        width = w
        height = h
        return input
    }

    /// A named scratch buffer of `floatsPerPixel` floats per pixel, created on first use.
    public func scratch(_ name: String, floatsPerPixel: Int) throws -> GPUBuffer {
        if let b = scratch[name], b.byteCount >= width * height * floatsPerPixel * 4 { return b }
        return try scratch(name, floats: max(capacity, width * height) * floatsPerPixel)
    }

    /// A named scratch buffer of `floats` floats (for buffers not the frame's size, such
    /// as pyramid levels).
    public func scratch(_ name: String, floats: Int) throws -> GPUBuffer {
        if let b = scratch[name], b.byteCount >= floats * 4 { return b }
        let b = try backend.makeBuffer(byteCount: max(floats, 1) * 4)
        scratch[name] = b
        return b
    }

    /// A new buffer holding `values`, for a table worked out on the CPU (a curve, a warp's
    /// grid). Never a named scratch buffer: queued kernels run later, so a second use of the
    /// name in one render would replace the first's values before its kernels had run (#118).
    public func table(_ values: [Float]) throws -> GPUBuffer {
        let b = try backend.makeBuffer(byteCount: max(values.count, 1) * 4)
        backend.write(values, to: b)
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
/// Geometry (Orientation, Crop, Lens Correction, Rotate & Perspective) runs on the GPU too,
/// from one image into another (`PipelineStep.geometry`). The maps themselves come from the
/// CPU's code, as a coarse grid (`WarpGrid`).
///
/// For the editor's live preview, `renderDisplay` adds two things:
/// - the source image stays on the GPU between renders (keyed by the caller), denoised, so
///   dragging a slider or the Straighten dial doesn't upload the photo and denoise it again
///   for every frame;
/// - the output is encoded to 8-bit on the GPU, so 4 bytes a pixel come back instead of 16,
///   and the CPU does no per-pixel work.
public final class GPURenderer {
    public let backend: GPUBackend
    /// The last frames used, latest first. One serves every size up to its own, down to a
    /// quarter of it (the editor alternates between a quick screen-size preview while
    /// dragging, a sharper one after, and the zoomed-in detail); a much smaller picture,
    /// like a thumbnail, gets its own.
    private var frames: [GPUFrame] = []
    /// The last sources rendered with a key, latest first: the editor's quick and sharp
    /// previews, and the zoomed-in detail.
    private var sources: [Source] = []
    /// The source the render under way is making.
    private var made: Source?

    public init(backend: GPUBackend) { self.backend = backend }

    /// A photo kept on the GPU, after the edit's leading steps (Denoise).
    final class Source {
        let key: String
        let leading: [StepSignature]
        let buffer: GPUBuffer
        let width, height: Int
        let noise: NoiseProfile?

        init(key: String, leading: [StepSignature], buffer: GPUBuffer, width: Int, height: Int, noise: NoiseProfile?) {
            self.key = key; self.leading = leading; self.buffer = buffer
            self.width = width; self.height = height; self.noise = noise
        }
    }

    func frame(width: Int, height: Int) throws -> GPUFrame {
        let n = width * height
        if let i = frames.firstIndex(where: { $0.capacity >= n && $0.capacity <= max(4 * n, 1 << 18) }) {
            let f = frames.remove(at: i)
            f.resize(width: width, height: height)
            frames.insert(f, at: 0)
            return f
        }
        let f = try GPUFrame(backend: backend, width: width, height: height)
        frames.insert(f, at: 0)
        if frames.count > 3 { frames.removeLast() }
        return f
    }

    /// The source kept by a render with the same key and leading steps, if there is one.
    private func kept(_ key: String, _ leading: [StepSignature], width: Int, height: Int) -> Source? {
        guard let i = sources.firstIndex(where: { $0.key == key && $0.leading == leading && $0.width == width && $0.height == height })
        else { return nil }
        let s = sources.remove(at: i)
        sources.insert(s, at: 0)
        return s
    }

    /// A buffer for a new source with this key: a dropped one's if it fits.
    private func bufferForSource(_ key: String, byteCount: Int) throws -> GPUBuffer {
        var dropped: GPUBuffer?
        if let i = sources.firstIndex(where: { $0.key == key }) {
            dropped = sources.remove(at: i).buffer
        } else if sources.count >= 3 {
            dropped = sources.removeLast().buffer
        }
        if let dropped, dropped.byteCount >= byteCount, dropped.byteCount <= 4 * byteCount { return dropped }
        return try backend.makeBuffer(byteCount: byteCount)
    }

    /// Waits for the render. Only then is a source it made there for the next one: a render
    /// that failed may never have made it.
    private func finish() throws {
        try backend.flush()
        if let made { sources.insert(made, at: 0) }
        made = nil
    }

    public struct Stats: Sendable {
        public var gpuSteps = 0
        public var cpuSteps = 0
        public var transfers = 0
        /// The source, leading steps done, was already on the GPU from an earlier render with
        /// the same key.
        public var reusedSource = false
    }

    public private(set) var lastStats = Stats()

    /// An 8-bit RGBA image for the screen.
    public struct DisplayImage: Sendable {
        public var width: Int
        public var height: Int
        /// R, G, B, A bytes per pixel, gamma-encoded in the requested space.
        public var rgba: [UInt8]
        public var notes: [RenderNote]
    }

    public func render(_ source: ImageBuffer, history: EditHistory, context: RenderContext = RenderContext()) throws -> RenderResult {
        let (location, notes) = try run(source, warp: nil, history: history, context: context, sourceKey: nil)
        switch location {
        case .cpu(let image):
            return RenderResult(image: image, notes: notes)
        case .gpu(let f):
            try finish()
            lastStats.transfers += 1
            return RenderResult(image: ImageBuffer(width: f.width, height: f.height,
                                                   pixels: backend.read(f.image, count: f.width * f.height * 4)),
                                notes: notes)
        }
    }

    /// Renders for the screen: the edit, then 8-bit encoding into `space`, on the GPU.
    ///
    /// - Parameters:
    ///   - warp: a region's (`PreparedRegion.warp`), in place of the edit's own warps.
    ///   - sourceKey: names `source` (for example the photo and preview size). When an
    ///     earlier render had the same one, the image already on the GPU is used instead of
    ///     uploading `source` again, so it must change whenever the photo or its size does.
    public func renderDisplay(_ source: ImageBuffer, warp: PixelWarp? = nil, history: EditHistory,
                              context: RenderContext = RenderContext(),
                              space: OutputEncoder.Space, sourceKey: String? = nil) throws -> DisplayImage {
        let (f, encoded, notes) = try encodeDisplay(source, warp: warp, history: history, context: context, space: space,
                                                    sourceKey: sourceKey)
        try finish()
        return DisplayImage(width: f.width, height: f.height,
                            rgba: backend.readBytes(encoded, count: f.width * f.height * 4), notes: notes)
    }

    /// Renders for the screen like `renderDisplay`, but leaves the encoded pixels on the GPU
    /// and hands them to `deliver` before the work is submitted. The editor queues a copy
    /// into the texture it draws from there, so nothing comes back to the CPU at all.
    ///
    /// `deliver` gets the encoded buffer (RGBA8, 4 bytes a pixel) and its size.
    /// When this returns, everything, including what `deliver` queued, has finished.
    @discardableResult
    public func renderDisplay(_ source: ImageBuffer, warp: PixelWarp? = nil, history: EditHistory,
                              context: RenderContext = RenderContext(),
                              space: OutputEncoder.Space, sourceKey: String? = nil,
                              deliver: (_ encoded: GPUBuffer, _ width: Int, _ height: Int) throws -> Void)
        throws -> (width: Int, height: Int, notes: [RenderNote]) {
        let (f, encoded, notes) = try encodeDisplay(source, warp: warp, history: history, context: context, space: space,
                                                    sourceKey: sourceKey)
        try deliver(encoded, f.width, f.height)
        try finish()
        return (f.width, f.height, notes)
    }

    /// Queues the render and the 8-bit encoding, without submitting them.
    private func encodeDisplay(_ source: ImageBuffer, warp: PixelWarp?, history: EditHistory, context: RenderContext,
                               space: OutputEncoder.Space,
                               sourceKey: String?) throws -> (GPUFrame, GPUBuffer, [RenderNote]) {
        let (location, notes) = try run(source, warp: warp, history: history, context: context, sourceKey: sourceKey)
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
        let encoded = try f.scratch("encoded", floatsPerPixel: 1)
        try f.run(.encode8, [f.image, encoded], space.encodeParameters)
        return (f, encoded, notes)
    }

    private enum Location {
        case cpu(ImageBuffer)
        case gpu(GPUFrame)
    }

    /// Runs the plan and leaves the result wherever the last step put it.
    private func run(_ source: ImageBuffer, warp: PixelWarp?, history: EditHistory, context: RenderContext,
                     sourceKey: String?) throws -> (Location, [RenderNote]) {
        let plan = Pipeline.plan(history, sceneReferred: context.sceneReferred, camera: context.camera)
        let leading = plan.steps[..<plan.leading]
        // Whatever a render that failed left behind mustn't run into this one.
        made = nil
        try? backend.flush()
        var job = Job(renderer: self, at: .cpu(source), context: context)

        if let sourceKey {
            // What an export of the whole photo needed isn't kept while editing goes on.
            frames.removeAll { $0.capacity > 8 * max(source.width * source.height, 1 << 18) }
            let signature = leading.map(StepSignature.init)
            if let s = kept(sourceKey, signature, width: source.width, height: source.height) {
                job.stats.reusedSource = true
                if context.noise == nil { job.context.noise = s.noise }
                job.at = .kept(s)
            } else {
                let bytes = source.width * source.height * 16
                let buffer = try bufferForSource(sourceKey, byteCount: bytes)
                if leading.isEmpty {
                    backend.write(source.pixels, to: buffer)
                    job.stats.transfers += 1
                } else {
                    if context.noise == nil, plan.measuresNoise { job.context.noise = DenoiseModule.estimate(source, scale: context.scale) }
                    for step in leading { try job.run(step) }
                    let f = try job.toGPU()
                    try f.run(.copy4, [f.image, buffer])
                }
                let s = Source(key: sourceKey, leading: signature, buffer: buffer, width: source.width, height: source.height,
                               noise: job.context.noise)
                made = s
                job.at = .kept(s)
            }
        }
        // Denoise needs the photo's noise. The decoder's measurement normally comes in the
        // context; without one it's measured here, once per source kept.
        if job.context.noise == nil, plan.measuresNoise { job.context.noise = DenoiseModule.estimate(source, scale: context.scale) }
        if sourceKey == nil { for step in leading { try job.run(step) } }
        if let warp { try job.move(.warp(warp)) }
        for step in plan.steps[plan.leading...] { try job.run(step) }

        if case .kept = job.at { _ = try job.toGPU() }
        lastStats = job.stats
        if case .cpu(let image) = job.at { return (.cpu(image), plan.notes) }
        return (.gpu(try job.toGPU()), plan.notes)
    }

    /// A render under way: where the image is, and the steps that move it on.
    private struct Job {
        enum Place {
            case cpu(ImageBuffer)
            case kept(Source)
            case gpu(GPUFrame)
        }

        let renderer: GPURenderer
        var at: Place
        var context: RenderContext
        var stats = Stats()
        var backend: GPUBackend { renderer.backend }

        var size: (width: Int, height: Int) {
            switch at {
            case .cpu(let image): (image.width, image.height)
            case .kept(let s): (s.width, s.height)
            case .gpu(let f): (f.width, f.height)
            }
        }

        mutating func toGPU() throws -> GPUFrame {
            if case .gpu(let f) = at { return f }
            let f = try renderer.frame(width: size.width, height: size.height)
            switch at {
            case .cpu(let image):
                backend.write(image.pixels, to: f.image)
                stats.transfers += 1
            case .kept(let s): try f.run(.copy4, [s.buffer, f.image])
            case .gpu: break
            }
            at = .gpu(f)
            return f
        }

        mutating func toCPU() throws -> ImageBuffer {
            let buffer: GPUBuffer
            switch at {
            case .cpu(let image): return image
            case .kept(let s): buffer = s.buffer
            case .gpu(let f): buffer = f.image
            }
            try backend.flush()
            stats.transfers += 1
            let (w, h) = size
            return ImageBuffer(width: w, height: h, pixels: backend.read(buffer, count: w * h * 4))
        }

        /// Runs geometry, from wherever the image is into a frame.
        mutating func move(_ geometry: PixelGeometry) throws {
            let from = size, to: (width: Int, height: Int)
            switch geometry {
            case .nothing: return
            case .move(let m): to = (m.width, m.height)
            case .warp(let w): to = (w.width, w.height)
            }
            let f: GPUFrame, input: GPUBuffer
            switch at {
            case .gpu(let current):
                f = current
                input = try f.beginMove(toWidth: to.width, height: to.height)
            case .kept(let s):
                f = try renderer.frame(width: to.width, height: to.height)
                input = s.buffer
            case .cpu(let image):
                f = try renderer.frame(width: to.width, height: to.height)
                input = try f.scratch(GPUFrame.swap, floats: image.pixels.count)
                backend.write(image.pixels, to: input)
                stats.transfers += 1
            }
            switch geometry {
            case .nothing: break
            case .move(let m):
                try f.run(.move4, [input, f.image],
                          [from.width, m.origin.x, m.origin.y, m.right.x, m.right.y, m.down.x, m.down.y].map(Float.init))
            case .warp(let w):
                let grid = WarpGrid(w)
                let nodes = try f.table(grid.values)
                try f.run(.warp, [input, nodes, f.image],
                          [Float(from.width), Float(from.height), Float(grid.spacing), Float(grid.columns),
                           Float(ImageBuffer.warpEdge), grid.splitsColors ? 1 : 0])
            }
            at = .gpu(f)
            stats.gpuSteps += 1
        }

        mutating func run(_ step: PipelineStep) throws {
            if let geometry = step.geometry(inputWidth: size.width, inputHeight: size.height, context: context) {
                try move(geometry)
            } else if let module = step.module as? GPUModule {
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
                var image = try toCPU()
                Pipeline.run(step, on: &image, context: context)
                at = .cpu(image)
                stats.cpuSteps += 1
            }
        }
    }
}

/// A step and its settings, for telling whether a kept source still fits the edit.
struct StepSignature: Equatable {
    let instance: ModuleInstanceID
    let module: any EditModule
    let opacity: Float?

    init(_ step: PipelineStep) {
        instance = step.instance
        module = step.module
        opacity = step.opacity
    }

    static func == (a: StepSignature, b: StepSignature) -> Bool {
        a.instance == b.instance && a.opacity == b.opacity && a.module.isEqual(to: b.module)
    }
}
