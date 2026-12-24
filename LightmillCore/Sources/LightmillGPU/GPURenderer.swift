import Foundation
import LightmillCore

/// What a render works in: buffers for its pictures, and scratch buffers for the modules. It's
/// kept between renders, so dragging a slider doesn't reallocate. A frame has room for pictures of
/// `capacity` pixels, and one that comes out larger gets a buffer of its own.
public final class GPUFrame {
    /// Out of the modules' reach. Kernels run later than they're queued, so what the CPU writes
    /// to a buffer that's used twice in a render replaces what the first use still needs: a
    /// second Color Mixer's curves were used for the first too (#118). A module can only put
    /// numbers in a buffer of its own (`table`).
    private let backend: GPUBackend
    let capacity: Int
    /// The size of the picture being worked on.
    public private(set) var width: Int
    public private(set) var height: Int
    /// The picture a module changes, float4 per pixel.
    public private(set) var image: GPUBuffer
    /// Buffers for pictures that nothing needs now.
    private var free: [GPUBuffer]
    /// The scratch buffers in use, by name, and those that aren't.
    private var scratch: [String: GPUBuffer] = [:]
    private var freeScratch: [GPUBuffer] = []

    /// `CoarseLevels`, on the GPU.
    enum Coarse {
        case tell(level: Int, Change, andNothingElse: Bool)
        case take(Change, at: SmallCopy.Place, level: Int)
    }
    /// What a filter did to one level of its pyramid.
    struct Change {
        let buffer: GPUBuffer
        let width, height: Int
    }
    /// How the module's pyramid ends, if not as in a whole render.
    fileprivate(set) var coarse: Coarse?
    /// What the filters told, for each node: kept until a render needs larger ones.
    private var changes: [NodeID: GPUBuffer] = [:]

    /// Where a filter tells what it did to `level` of the picture.
    fileprivate func change(of node: NodeID, level: Int) throws -> Change {
        // As the levels of a pyramid are: halved and rounded up.
        let w = (width - 1) >> level + 1, h = (height - 1) >> level + 1
        if (changes[node]?.byteCount ?? 0) < w * h * 4 { changes[node] = try backend.makeBuffer(byteCount: w * h * 4) }
        return Change(buffer: changes[node]!, width: w, height: h)
    }

    init(backend: GPUBackend, width: Int, height: Int) throws {
        self.backend = backend
        self.width = width
        self.height = height
        // Rounded up, so a picture growing a little doesn't need new buffers every time.
        let step = 1 << 18
        capacity = (width * height + step - 1) / step * step
        image = try backend.makeBuffer(byteCount: capacity * 16)
        free = [image]
    }

    /// Sets the size kernels run over, and scratch buffers are for.
    func resize(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// Makes this the picture that modules change.
    func work(on buffer: GPUBuffer, width: Int, height: Int) {
        resize(width: width, height: height)
        image = buffer
    }

    /// A buffer for a picture of this size, until it's given back.
    func takeBuffer(width: Int, height: Int) throws -> GPUBuffer {
        let bytes = width * height * 16
        if let i = free.lastIndex(where: { $0.byteCount >= bytes }) { return free.remove(at: i) }
        _ = free.popLast() // It's too small, so the new one replaces it.
        return try backend.makeBuffer(byteCount: max(capacity * 16, bytes))
    }

    func giveBack(_ buffer: GPUBuffer) { free.append(buffer) }

    /// A buffer the size of the picture for use between a module's kernels: the same one each
    /// time, and only until the module is done.
    public func spare() throws -> GPUBuffer {
        let buffer = try takeBuffer(width: width, height: height)
        free.append(buffer)
        return buffer
    }

    /// Lets the next module use every scratch buffer: a module's are only good until then.
    /// Kernels run in the order they're queued, so it can already write to them.
    func releaseScratch() {
        // By name, so that the same render takes the same buffers again.
        freeScratch += scratch.sorted { $0.key < $1.key }.map(\.value)
        scratch = [:]
    }

    /// A named scratch buffer of `floatsPerPixel` floats per pixel, until the module is done.
    public func scratch(_ name: String, floatsPerPixel: Int) throws -> GPUBuffer {
        if let b = scratch[name], b.byteCount >= width * height * floatsPerPixel * 4 { return b }
        return try scratch(name, floats: max(capacity, width * height) * floatsPerPixel)
    }

    /// A named scratch buffer of `floats` floats (for buffers not the frame's size, such
    /// as pyramid levels), until the module is done.
    ///
    /// It takes the smallest free buffer that's large enough, but not one more than four times
    /// too large, which something else will need. If one is just too small, the new one
    /// replaces it.
    public func scratch(_ name: String, floats: Int) throws -> GPUBuffer {
        if let b = scratch[name], b.byteCount >= floats * 4 { return b }
        let bytes = max(floats, 1) * 4
        func free(_ sizes: ClosedRange<Int>, _ better: (Int, Int) -> Bool) -> GPUBuffer? {
            freeScratch.indices.filter { sizes.contains(freeScratch[$0].byteCount) }.min { better(freeScratch[$0].byteCount, freeScratch[$1].byteCount) }
                .map { freeScratch.remove(at: $0) }
        }
        let b: GPUBuffer
        if let fits = free(bytes...4 * bytes, <) {
            b = fits
        } else {
            _ = free(bytes / 2...bytes, >)
            b = try backend.makeBuffer(byteCount: bytes)
        }
        scratch[name] = b
        return b
    }

    /// A new buffer holding `values`, for what's worked out on the CPU (a curve, a warp's grid).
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

/// A step's result: on the GPU, on the CPU, or both. Its buffer goes back to the frame when
/// nothing needs the picture any more.
private final class Picture {
    let width, height: Int
    var onCPU: ImageBuffer?
    /// Four floats per pixel, or one for a mask.
    var onGPU: GPUBuffer?
    /// The frame that the buffer is from.
    var frame: GPUFrame?

    init(_ image: ImageBuffer) { (width, height, onCPU) = (image.width, image.height, image) }

    init(_ buffer: GPUBuffer, width: Int, height: Int, from frame: GPUFrame? = nil) {
        (self.width, self.height, onGPU, self.frame) = (width, height, buffer, frame)
    }

    deinit { if let onGPU { frame?.giveBack(onGPU) } }
}

/// A mask for a step.
private enum Mask {
    case drawn(DrawnMask)
    /// Another step's result, and how to move it.
    case made(Picture, PipelineStep.MaskInput)
}

/// A module that can run on the GPU.
public protocol GPUModule {
    func encode(on frame: GPUFrame, context: RenderContext) throws
}

/// Renders an edit on the GPU, by the same steps as the CPU (`PipelinePlan`). Modules without a
/// GPU version run on the CPU, with the picture moved across only when it isn't there already, so
/// a run of GPU modules stays on the GPU. That goes for everything that makes a mask, but for the
/// gradients, which are drawn on the GPU where they're used (`DrawnMask`).
///
/// Each result is kept until its last use, and there it's changed in place: an edit without
/// masks works in one buffer.
///
/// Geometry (Orientation, Crop, Lens Correction, Rotate & Perspective) runs on the GPU too,
/// from one image into another (`PipelineStep.geometry`). The maps themselves come from the
/// CPU's code, as a coarse grid (`WarpGrid`).
///
/// For the editor's live preview, `renderDisplay` adds two things:
/// - the photo stays on the GPU between renders, denoised (`PipelinePlan.kept`), so dragging a
///   slider, the Straighten dial or a mask's handle doesn't upload the photo and denoise it again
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
    /// What's kept of the last photos, latest first: for the editor's quick and sharp previews,
    /// the zoomed-in detail, and the small copy of the photo that it's rendered with.
    private var kept: [Kept] = []
    /// The pictures to keep that the render under way is making, by their keys.
    private var made: [Int: Picture] = [:]
    /// Buffers of pictures that the render under way let go of.
    private var dropped: [GPUBuffer] = []
    /// What's kept takes at most this many bytes. Then the oldest photo's goes, but not that of
    /// the last two: a zoomed-in piece and its small copy take turns, and need all of theirs.
    private let limit: Int

    public convenience init(backend: GPUBackend) { self.init(backend: backend, keeping: 512 << 20) }

    /// - Parameter limit: how many bytes of pictures to keep.
    init(backend: GPUBackend, keeping limit: Int) { (self.backend, self.limit) = (backend, limit) }

    /// What stays on the GPU of a photo, for its next renders.
    private struct Kept {
        /// What the caller calls the photo.
        let source: String
        /// Its key (`PipelinePlan.keys`).
        var photo: Int
        var noise: NoiseProfile?
        /// `PipelinePlan.kept`, by key.
        var pictures: [Int: Picture] = [:]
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

    /// What's kept of a photo, which is the latest from now on. Its pictures that a render with
    /// these keys has no use for go.
    private func kept(of source: String, photo: Int, keys: Set<Int>) -> Kept {
        var latest = kept.firstIndex { $0.source == source }.map { kept.remove(at: $0) } ?? Kept(source: source, photo: photo)
        if latest.photo != photo { (latest.photo, latest.noise) = (photo, nil) }
        drop(latest.pictures.filter { !keys.contains($0.key) })
        latest.pictures = latest.pictures.filter { keys.contains($0.key) }
        kept.insert(latest, at: 0)
        return latest
    }

    private func drop(_ pictures: [Int: Picture]) { dropped += pictures.values.compactMap(\.onGPU) }

    /// A buffer for another picture to keep: a dropped one's if it fits.
    private func bufferToKeep(byteCount: Int) throws -> GPUBuffer {
        func fitting() -> GPUBuffer? {
            dropped.firstIndex { $0.byteCount >= byteCount && $0.byteCount <= 4 * byteCount }.map { dropped.remove(at: $0) }
        }
        if let buffer = fitting() { return buffer }
        while kept.count > 2, keptBytes + byteCount > limit { drop(kept.removeLast().pictures) }
        let buffer = fitting()
        dropped = []
        return try buffer ?? backend.makeBuffer(byteCount: byteCount)
    }

    /// Lets go of what's kept of a photo, by the `sourceKey` it was rendered with.
    public func forget(sourceKey: String) { kept.removeAll { $0.source == sourceKey } }

    /// The photos something is kept of, latest first.
    var keptSources: [String] { kept.map(\.source) }

    /// What's kept takes this many bytes.
    var keptBytes: Int { (kept.map(\.pictures) + [made]).joined().reduce(0) { $0 + ($1.value.onGPU?.byteCount ?? 0) } }

    /// Waits for the render. Only then are the pictures it kept there for the next one: a render
    /// that failed may never have made them.
    private func finish() throws {
        try backend.flush()
        if !made.isEmpty { kept[0].pictures.merge(made) { $1 } }
        (made, dropped) = ([:], [])
    }

    public struct Stats: Sendable {
        public var gpuSteps = 0
        public var cpuSteps = 0
        public var transfers = 0
        /// How many pictures it used that an earlier render kept.
        public var reused = 0
        public var reusedSource: Bool { reused > 0 }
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

    public func render(_ source: ImageBuffer, graph: EditGraph, context: RenderContext = RenderContext()) throws -> RenderResult {
        try render(source, plan: Pipeline.plan(graph, for: context), context: context)
    }

    func render(_ source: ImageBuffer, plan: PipelinePlan, context: RenderContext) throws -> RenderResult {
        let job = Job(renderer: self, source: source, plan: plan, context: context)
        let image = try job.onCPU(job.run(sourceKey: nil))
        lastStats = job.stats
        return RenderResult(image: image, notes: plan.notes)
    }

    /// Renders a piece of a photo, as `Pipeline.render` does.
    public func render(_ region: PreparedRegion, planning: Pipeline.Planning = { Pipeline.plan($0, for: $1) }) throws -> RenderResult {
        let job = try job(for: region, planning: planning, smallKey: nil), image = try job.onCPU(job.run(sourceKey: nil))
        lastStats = job.stats
        return RenderResult(image: image, notes: job.plan.notes)
    }

    /// A piece's render, once that of the small copy it takes its coarse levels from is done.
    private func job(for region: PreparedRegion, planning: Pipeline.Planning, smallKey: String?) throws -> Job {
        let job = Job(renderer: self, source: region.image, plan: region.plan(planning), context: region.context)
        guard let small = region.small else { return job }
        // They share a frame: the small one fits in the piece's, and isn't larger by much if
        // the piece is tiny.
        let first = Job(renderer: self, source: small.image, plan: small.plan(planning), context: small.context, frame: try job.frame())
        first.tells = Set(small.places.keys)
        _ = try first.run(sourceKey: smallKey)
        try finish()
        for (node, change) in first.changes { job.takes[node] = .take(change, at: small.places[node]!, level: small.level) }
        return job
    }

    /// Renders for the screen: the edit, then 8-bit encoding into `space`, on the GPU.
    ///
    /// - Parameters:
    ///   - sourceKey: names `source` (for example the photo and preview size). When an
    ///     earlier render had the same one, the picture already on the GPU is used instead of
    ///     uploading `source` again, so it must change whenever the photo or its size does.
    public func renderDisplay(_ source: ImageBuffer, graph: EditGraph,
                              context: RenderContext = RenderContext(),
                              space: OutputEncoder.Space, sourceKey: String? = nil) throws -> DisplayImage {
        let plan = Pipeline.plan(graph, for: context)
        return try renderDisplay(source, plan: plan, context: context, space: space, sourceKey: sourceKey)
    }

    func renderDisplay(_ source: ImageBuffer, plan: PipelinePlan, context: RenderContext, space: OutputEncoder.Space, sourceKey: String?) throws -> DisplayImage {
        let encoded = try encodeDisplay(source, plan: plan, context: context, space: space, sourceKey: sourceKey)
        try finish()
        return DisplayImage(width: encoded.width, height: encoded.height,
                            rgba: backend.readBytes(encoded.buffer, count: encoded.width * encoded.height * 4), notes: plan.notes)
    }

    /// Renders for the screen like `renderDisplay`, but leaves the encoded pixels on the GPU
    /// and hands them to `deliver` before the work is submitted. The editor queues a copy
    /// into the texture it draws from there, so nothing comes back to the CPU at all.
    ///
    /// `deliver` gets the encoded buffer (RGBA8, 4 bytes a pixel) and its size.
    /// When this returns, everything, including what `deliver` queued, has finished.
    @discardableResult
    public func renderDisplay(_ source: ImageBuffer, graph: EditGraph,
                              context: RenderContext = RenderContext(),
                              space: OutputEncoder.Space, sourceKey: String? = nil,
                              deliver: (_ encoded: GPUBuffer, _ width: Int, _ height: Int) throws -> Void)
        throws -> (width: Int, height: Int, notes: [RenderNote]) {
        let plan = Pipeline.plan(graph, for: context)
        let encoded = try encodeDisplay(source, plan: plan, context: context, space: space, sourceKey: sourceKey)
        try deliver(encoded.buffer, encoded.width, encoded.height)
        try finish()
        return (encoded.width, encoded.height, plan.notes)
    }

    /// The same for a piece of a photo.
    ///
    /// - Parameters:
    ///   - sourceKey: names the piece's `image`: the photo and where the piece is.
    ///   - smallKey: names the photo, for the small copy that the piece may come with. That one
    ///     doesn't change while the view moves over the photo.
    @discardableResult
    public func renderDisplay(_ region: PreparedRegion, space: OutputEncoder.Space, sourceKey: String? = nil, smallKey: String? = nil,
                              planning: Pipeline.Planning = { Pipeline.plan($0, for: $1) },
                              deliver: (_ encoded: GPUBuffer, _ width: Int, _ height: Int) throws -> Void)
        throws -> (width: Int, height: Int, notes: [RenderNote]) {
        let job = try job(for: region, planning: planning, smallKey: smallKey)
        let encoded = try encodeDisplay(job, space: space, sourceKey: sourceKey)
        try deliver(encoded.buffer, encoded.width, encoded.height)
        try finish()
        return (encoded.width, encoded.height, job.plan.notes)
    }

    /// A node's mask as it lies on the finished photo (`Pipeline.mask`), for showing where it is.
    /// It stays on the GPU, as with `renderDisplay`: `deliver` gets one float per pixel, 0…1.
    /// Nil, and nothing is delivered, if the node gives no mask.
    @discardableResult
    public func renderMask(of node: NodeID, photo source: ImageBuffer, graph: EditGraph, context: RenderContext = RenderContext(),
                           planning: Pipeline.Planning = { Pipeline.plan($0, for: $1) },
                           deliver: (_ mask: GPUBuffer, _ width: Int, _ height: Int) throws -> Void) throws -> (width: Int, height: Int)? {
        try Pipeline.plan(maskOf: node, graph, context: context, planning: planning).map { try renderMask($0, $1, photo: source, context: context, deliver: deliver) }
    }

    /// The same for a piece of a photo.
    @discardableResult
    public func renderMask(of node: NodeID, in region: PreparedRegion, planning: Pipeline.Planning = { Pipeline.plan($0, for: $1) },
                           deliver: (_ mask: GPUBuffer, _ width: Int, _ height: Int) throws -> Void) throws -> (width: Int, height: Int)? {
        try Pipeline.plan(maskOf: node, in: region, planning: planning).map { try renderMask($0, $1, photo: region.image, context: region.context, deliver: deliver) }
    }

    private func renderMask(_ plan: PipelinePlan, _ input: PipelineStep.MaskInput, photo source: ImageBuffer, context: RenderContext,
                            deliver: (_ mask: GPUBuffer, _ width: Int, _ height: Int) throws -> Void) throws -> (width: Int, height: Int) {
        let job = Job(renderer: self, source: source, plan: plan, context: context), photo = (source.width, source.height)
        let mask: Mask, size: (width: Int, height: Int)
        if let drawn = plan.drawn(input, photo: photo, context: context) {
            (mask, size) = (.drawn(drawn), (drawn.width, drawn.height))
        } else {
            let made = try job.run(sourceKey: nil), moved = plan.move(input, photo: photo, context: context)
            (mask, size) = (.made(made, input), (moved?.width ?? made.width, moved?.height ?? made.height))
        }
        made = [:] // A render that failed can have left some.
        let f = try job.frame()
        f.resize(width: size.width, height: size.height)
        f.releaseScratch()
        try deliver(job.buffer(mask), size.width, size.height)
        try finish()
        lastStats = job.stats
        return size
    }

    private func encodeDisplay(_ source: ImageBuffer, plan: PipelinePlan, context: RenderContext, space: OutputEncoder.Space,
                               sourceKey: String?) throws -> (buffer: GPUBuffer, width: Int, height: Int) {
        try encodeDisplay(Job(renderer: self, source: source, plan: plan, context: context), space: space, sourceKey: sourceKey)
    }

    /// Queues the render and the 8-bit encoding, without submitting them.
    private func encodeDisplay(_ job: Job, space: OutputEncoder.Space, sourceKey: String?) throws -> (buffer: GPUBuffer, width: Int, height: Int) {
        let picture = try job.run(sourceKey: sourceKey), f = try job.frame()
        f.resize(width: picture.width, height: picture.height)
        f.releaseScratch()
        // If a CPU step came last, one upload is still cheaper than encoding on the CPU.
        let encoded = try f.scratch("encoded", floatsPerPixel: 1)
        try f.run(.encode8, [job.onGPU(picture), encoded], space.encodeParameters)
        lastStats = job.stats
        return (encoded, picture.width, picture.height)
    }

    /// A render under way.
    private final class Job {
        let renderer: GPURenderer
        let source: ImageBuffer
        let plan: PipelinePlan
        var context: RenderContext
        var stats = Stats()
        var backend: GPUBackend { renderer.backend }
        private var ownFrame: GPUFrame?
        private let sharesFrame: Bool
        /// The nodes whose filters tell what they do, and what they told.
        var tells: Set<NodeID> = []
        private(set) var changes: [NodeID: GPUFrame.Change] = [:]
        /// The nodes whose filters take their coarsest levels from there.
        var takes: [NodeID: GPUFrame.Coarse] = [:]
        /// The keys of what to keep, and those of it that are there: what the tools made, before
        /// it's mixed in.
        private var keys: [NodeID: Int] = [:]
        private var known: [NodeID: Picture] = [:]

        /// - Parameter frame: another render's, to work in.
        init(renderer: GPURenderer, source: ImageBuffer, plan: PipelinePlan, context: RenderContext, frame: GPUFrame? = nil) {
            (self.renderer, self.source, self.plan, self.context) = (renderer, source, plan, context)
            (ownFrame, sharesFrame) = (frame, frame != nil)
        }

        /// The frame it works in, if anything runs on the GPU.
        func frame() throws -> GPUFrame {
            if let ownFrame { return ownFrame }
            let f = try renderer.frame(width: source.width, height: source.height)
            ownFrame = f
            return f
        }

        /// Runs the steps, and gives the finished photo wherever the last one put it.
        func run(sourceKey: String?) throws -> Picture {
            // Whatever a render that failed left behind mustn't run into this one.
            renderer.made = [:]
            try? backend.flush()

            var steps = plan.steps, results: [NodeID: Picture] = [.photo: Picture(source)]
            if let sourceKey {
                // What an export of the whole photo needed isn't kept while editing goes on.
                if !sharesFrame { renderer.frames.removeAll { $0.capacity > 8 * max(source.width * source.height, 1 << 18) } }
                let photo = photoKey(sourceKey)
                keys = plan.kept(photo: photo)
                let kept = renderer.kept(of: sourceKey, photo: photo, keys: Set(keys.values))
                known = keys.compactMapValues { kept.pictures[$0] }
                stats.reused = known.count
                steps = PipelinePlan.needed(for: [plan.result], of: steps, knowing: Set(known.keys))
                for (node, picture) in known where !steps.contains(where: { $0.node == node }) { results[node] = picture }
                if context.noise == nil { context.noise = kept.noise }
            }
            // Denoise needs the photo's noise. The decoder's measurement normally comes in the
            // context; without one it's measured here, once per photo kept.
            if context.noise == nil, plan.measuresNoise {
                context.noise = DenoiseModule.estimate(source, scale: context.pixelScale ?? context.scale)
                if sourceKey != nil { renderer.kept[0].noise = context.noise }
            }

            let lastUse = PipelinePlan.lastUse(in: steps)
            func take(_ node: NodeID, for i: Int) -> Picture {
                (lastUse[node] == i ? results.removeValue(forKey: node) : results[node])
                    ?? Picture(plan.drawn(PipelineStep.MaskInput(node: node), photo: (source.width, source.height), context: context)!.image())
            }
            // The renderer has it too, so no step changes it in place.
            if let photo = try keep(results[.photo]!, of: .photo) { results[.photo] = photo }
            for (i, step) in steps.enumerated() where step.drawn == nil {
                let mask = step.mask.map { input in
                    plan.drawn(input, photo: (source.width, source.height), context: context).map(Mask.drawn) ?? .made(take(input.node, for: i), input)
                }
                // A branch with nothing in it is the picture itself.
                let over = step.over.map { $0 == step.image ? results[$0]! : take($0, for: i) }
                var picture = step.module is any GradientMask ? Picture(ImageBuffer(width: source.width, height: source.height)) : take(step.image, for: i)
                if let over, let mix = step.module as? MixModule {
                    try self.mix(over, into: &picture, mix.mode, step.opacity, mask)
                } else {
                    try run(step, on: &picture, mask: mask)
                }
                results[step.node] = picture
            }
            return results[plan.result]!
        }

        /// A copy of what a node's tool made that stays for the next renders, if it's to be kept
        /// and isn't yet.
        private func keep(_ picture: Picture, of node: NodeID) throws -> Picture? {
            guard let key = keys[node], known[node] == nil else { return nil }
            let copy = try copy(picture, into: renderer.bufferToKeep(byteCount: source.pixelCount * 16))
            renderer.made[key] = copy
            return copy
        }

        /// The photo's key (`PipelinePlan.keys`): its name, and all that the tools get from it.
        private func photoKey(_ sourceKey: String) -> Int {
            var hasher = Hasher()
            hasher.combine(sourceKey)
            hasher.combine(source.width)
            hasher.combine(source.height)
            hasher.combine(context)
            hasher.combine(LensProfiles.shared.revision)
            return hasher.finalize()
        }

        /// Runs a step on a picture, which becomes its result.
        private func run(_ step: PipelineStep, on picture: inout Picture, mask: Mask?) throws {
            if let geometry = step.geometry(inputWidth: picture.width, inputHeight: picture.height, context: context) {
                picture = try moved(picture, geometry)
            } else if let module = step.module as? GPUModule, step.type.pixels != .mask {
                let f = try frame(), known = known[step.node]
                _ = try onGPU(picture)
                var before: Picture?
                if step.mixes || !isKnownUniquelyReferenced(&picture) {
                    before = picture
                    picture = try copy(known ?? picture, into: f.takeBuffer(width: picture.width, height: picture.height), from: f)
                }
                picture.onCPU = nil
                f.releaseScratch()
                f.work(on: picture.onGPU!, width: picture.width, height: picture.height)
                f.coarse = takes[step.node]
                if tells.contains(step.node) {
                    let level = SmallCopy.unusedLevels, change = try f.change(of: step.node, level: level)
                    changes[step.node] = change
                    // Nothing needs the picture that the last one makes.
                    f.coarse = .tell(level: level, change, andNothingElse: step.node == plan.result)
                }
                if known == nil { try module.encode(on: f, context: step.context(context)) }
                f.coarse = nil
                _ = try keep(picture, of: step.node)
                if step.mixes, let before {
                    let maskBuffer = try mask.map { try self.buffer($0) }
                    try f.run(.mix4, [picture.onGPU!, before.onGPU!, maskBuffer ?? before.onGPU!], [step.opacity ?? 1, mask == nil ? 0 : 1])
                }
                stats.gpuSteps += 1
            } else {
                var image = try onCPU(picture)
                let mask = try mask.map { mask in
                    switch mask {
                    case .drawn(let drawn): drawn.image()
                    case .made(let made, let input): plan.moved(try onCPU(made), input, photo: (source.width, source.height), context: context)
                    }
                }
                Pipeline.run(step, on: &image, mask: mask, context: context)
                picture = Picture(image)
                stats.cpuSteps += 1
            }
        }

        /// Mixes a branch into the picture under it.
        private func mix(_ over: Picture, into picture: inout Picture, _ mode: MixModule.Mode, _ opacity: Float?, _ mask: Mask?) throws {
            if mode == .normal, opacity == nil, mask == nil { return picture = over }
            let f = try frame(), under = try onGPU(picture), branch = try onGPU(over), (width, height) = (picture.width, picture.height)
            if isKnownUniquelyReferenced(&picture) {
                picture.onCPU = nil
            } else {
                picture = Picture(try f.takeBuffer(width: width, height: height), width: width, height: height, from: f)
            }
            f.releaseScratch()
            f.work(on: picture.onGPU!, width: width, height: height)
            try f.run(.mixOver, [picture.onGPU!, under, branch, mask.map { try buffer($0) } ?? under], [opacity ?? 1, mask == nil ? 0 : 1, Float(mode.rawValue)])
            stats.gpuSteps += 1
        }

        // MARK: Where a picture is

        /// The picture's buffer, after moving it there if it's only on the CPU.
        func onGPU(_ picture: Picture) throws -> GPUBuffer {
            if let buffer = picture.onGPU { return buffer }
            let f = try frame(), buffer = try f.takeBuffer(width: picture.width, height: picture.height)
            (picture.onGPU, picture.frame) = (buffer, f)
            // Kernels that are queued may still need what the buffer had before.
            try backend.flush()
            backend.write(picture.onCPU!.pixels, to: buffer)
            stats.transfers += 1
            return buffer
        }

        func onCPU(_ picture: Picture) throws -> ImageBuffer {
            if let image = picture.onCPU { return image }
            try backend.flush()
            stats.transfers += 1
            let image = ImageBuffer(width: picture.width, height: picture.height,
                                    pixels: backend.read(picture.onGPU!, count: picture.width * picture.height * 4))
            picture.onCPU = image
            return image
        }

        /// A mask's buffer, one float per pixel, in the frame of the picture that the frame works on.
        func buffer(_ mask: Mask) throws -> GPUBuffer {
            let f = try frame()
            switch mask {
            case .drawn(let drawn):
                precondition(drawn.width == f.width && drawn.height == f.height, "a mask of another size than its picture")
                let buffer = try f.scratch("mask", floatsPerPixel: 1), g = drawn.gradient, grid = drawn.warp.map(WarpGrid.init)
                try f.run(.gradient, [buffer, grid.map { try f.table($0.values) } ?? buffer],
                          [g.origin.x, g.origin.y, g.right.x, g.right.y, g.down.x, g.down.y, g.softness, g.isRadial ? 1 : 0, g.isInverted ? 1 : 0, g.opacity,
                           Float(grid?.spacing ?? 0), Float(grid?.columns ?? 0)])
                return buffer
            case .made(let made, let input):
                // It comes from the CPU, where only the first of a pixel's four numbers is the mask.
                if made.onGPU == nil {
                    let pixels = made.onCPU!.pixels
                    made.onGPU = try f.table(stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] })
                    stats.transfers += 1
                }
                guard let warp = plan.move(input, photo: (source.width, source.height), context: context) else { return made.onGPU! }
                precondition(warp.width == f.width && warp.height == f.height, "a mask of another size than its picture")
                let moved = try f.scratch("mask", floatsPerPixel: 1), grid = WarpGrid(warp)
                try f.run(.warpMask, [made.onGPU!, f.table(grid.values), moved],
                          [Float(made.width), Float(made.height), Float(grid.spacing), Float(grid.columns), Float(ImageBuffer.warpEdge)])
                return moved
            }
        }

        /// The same picture in this buffer too.
        private func copy(_ picture: Picture, into buffer: GPUBuffer, from frame: GPUFrame? = nil) throws -> Picture {
            if picture.onGPU == nil, let image = picture.onCPU {
                backend.write(image.pixels, to: buffer)
                stats.transfers += 1
            } else {
                let f = try self.frame()
                f.resize(width: picture.width, height: picture.height)
                try f.run(.copy4, [picture.onGPU!, buffer])
            }
            return Picture(buffer, width: picture.width, height: picture.height, from: frame)
        }

        private func moved(_ picture: Picture, _ geometry: PixelGeometry) throws -> Picture {
            guard let to = geometry.outputSize else { return picture }
            let f = try frame(), input = try onGPU(picture)
            let result = Picture(try f.takeBuffer(width: to.width, height: to.height), width: to.width, height: to.height, from: f)
            f.resize(width: to.width, height: to.height)
            switch geometry {
            case .nothing: break
            case .move(let m):
                try f.run(.move4, [input, result.onGPU!],
                          [picture.width, m.origin.x, m.origin.y, m.right.x, m.right.y, m.down.x, m.down.y].map(Float.init))
            case .warp(let w):
                let grid = WarpGrid(w)
                try f.run(.warp, [input, f.table(grid.values), result.onGPU!],
                          [Float(picture.width), Float(picture.height), Float(grid.spacing), Float(grid.columns),
                           Float(ImageBuffer.warpEdge), grid.splitsColors ? 1 : 0, context.pixelScale == nil ? 0 : 1])
            }
            stats.gpuSteps += 1
            return result
        }
    }
}
