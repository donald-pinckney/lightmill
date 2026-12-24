import Foundation

/// Something the render couldn't do exactly as darktable would, shown to the user.
public struct RenderNote: Equatable, Sendable, CustomStringConvertible {
    public enum Kind: Equatable, Sendable {
        /// Module isn't in Lightmill yet; skipped.
        case moduleMissing
        /// Module is in Lightmill but these settings couldn't be read; skipped.
        case unreadable
        /// Module rendered, but some of its features aren't supported yet.
        case partial
        /// Lightmill added or swapped something so the image still looks sensible.
        case substituted
    }

    public var instance: ModuleInstanceID
    public var kind: Kind
    public var detail: String

    public var description: String { "\(instance): \(detail)" }
}

public struct RenderResult: Sendable {
    public var image: ImageBuffer
    public var notes: [RenderNote]

    public init(image: ImageBuffer, notes: [RenderNote]) {
        self.image = image
        self.notes = notes
    }
}

/// One step of a render: a tool with its settings, what it works on and how it's mixed in.
public struct PipelineStep: @unchecked Sendable {
    /// The darktable module it is, or was imported from.
    public let instance: ModuleInstanceID
    public internal(set) var module: any EditModule
    /// How much of its change to keep (0…1), or nil for all of it.
    public let opacity: Float?
    /// The node whose result it makes: what later steps know it by.
    public var node = NodeID.output
    /// The node whose result it changes, or the photo.
    public var image = NodeID.photo
    /// For a Mix: the node whose result it mixes in.
    public var over: NodeID?
    /// How much of its change to keep, for each pixel.
    public var mask: MaskInput?
    /// What its result is.
    public var type = PictureType(.color(.scene))
    /// It makes a mask from a picture: with less opacity, or through another mask, there's
    /// less of the mask, and not a bit of the picture in it.
    public var makesMask = false
    /// The long edge of the whole picture it's part of, in a piece of a photo or a small copy.
    var longEdge: Float?
    /// For Denoise: what changed the light since its noise was measured (`PictureType.Noise.through`).
    var light: [ExposureModule] = []

    /// The render's context as this step needs it: `RenderContext.noise` is that of its picture.
    package func context(_ context: RenderContext) -> RenderContext {
        if longEdge == nil && light.isEmpty { return context }
        return context.with {
            $0.wholeImageLongEdge = longEdge ?? $0.wholeImageLongEdge
            $0.noise = $0.noise.map { light.reduce($0) { $1.carry($0, context: context) } }
        }
    }

    /// Its result isn't its tool's, but that mixed with the picture before it.
    package var mixes: Bool { opacity != nil || mask != nil }

    /// A key for its tool's result, before it's mixed in, on the picture with that key.
    fileprivate func key(on image: Int?) -> Int {
        var hasher = Hasher()
        hasher.combine(ObjectIdentifier(Swift.type(of: module)))
        hasher.combine(module)
        hasher.combine(longEdge)
        hasher.combine(light)
        hasher.combine(image)
        return hasher.finalize()
    }

    /// The gradient it makes, which is only drawn where a later step uses it (`PipelinePlan.drawn`).
    /// Nil for any other step, and for a gradient through another mask.
    package var drawn: (any GradientMask)? { mask == nil ? module as? any GradientMask : nil }

    /// A mask a step takes, and how to move it into the frame of the step's picture.
    public struct MaskInput: Sendable {
        /// The node whose result it is.
        public var node: NodeID
        /// The geometry both have been through, what only the mask has been through (last
        /// first), and what only the picture has (`GraphProblem.Kind.maskInAnotherFrame`).
        public var shared: [NodeID], undo: [NodeID], apply: [NodeID]

        package init(node: NodeID, shared: [NodeID] = [], undo: [NodeID] = [], apply: [NodeID] = []) {
            (self.node, self.shared, self.undo, self.apply) = (node, shared, undo, apply)
        }
    }
}

/// What to run for an edit, and what the user should be told about it: worked out from the
/// edit's graph and the photo, for one render. Shared by the CPU and GPU renderers so they
/// make the same decisions. Nothing stores or edits it.
public struct PipelinePlan: Sendable {
    /// Each comes after the steps it takes results from. The last one's result is the
    /// finished photo; with no steps, that's the photo itself.
    public var steps: [PipelineStep]
    public var notes: [RenderNote]
    /// The nodes that move pixels, each on its own, for moving masks between frames.
    public var geometry: [NodeID: PipelineStep] = [:]

    /// The node whose result is the finished photo.
    package var result: NodeID { steps.last?.node ?? .photo }

    /// Whether the render needs `RenderContext.noise`.
    public var measuresNoise: Bool { steps.contains { ($0.module as? DenoiseModule)?.isActive == true } }

    /// The steps the finished photo itself goes through, without its branches and those that make
    /// masks. All of its geometry is there: a branch has none of its own.
    var path: [PipelineStep] {
        var path: [PipelineStep] = [], at = steps.last?.node
        for step in steps.reversed() where step.node == at {
            path.append(step)
            at = step.image
        }
        return path.reversed()
    }

    /// What the GPU renderer keeps while other steps change, each with its key. That's what
    /// Denoise makes, before it's mixed in: it takes most of a render's time there. It's only kept
    /// if it comes before the photo's geometry, and only of the last two, also in branches. And
    /// it's the photo, if what's left to run needs it. So there are at most three.
    ///
    /// - Parameter photo: as for `keys`.
    package func kept(photo: Int) -> [NodeID: Int] {
        let denoised = Self.needed(for: [result], of: steps, masks: false).filter { $0.type.frame.isEmpty && $0.module is DenoiseModule }.suffix(2)
        let keys = keys(photo: photo)
        var kept = Dictionary(uniqueKeysWithValues: denoised.map { ($0.node, $0.key(on: keys[$0.image])) })
        if kept.isEmpty || Self.lastUse(in: Self.needed(for: [result], of: steps, knowing: Set(kept.keys)))[.photo] != nil { kept[.photo] = photo }
        return kept
    }

    /// The last of the steps that takes each result: there it can be changed in place. A gradient
    /// takes nothing from the photo it's drawn on.
    package static func lastUse(in steps: [PipelineStep]) -> [NodeID: Int] {
        var lastUse: [NodeID: Int] = [:]
        for (i, step) in steps.enumerated() {
            if !(step.module is any GradientMask) { lastUse[step.image] = i }
            if let over = step.over { lastUse[over] = i }
            if let mask = step.mask { lastUse[mask.node] = i }
        }
        return lastUse
    }

    /// The steps up to a node, whose result is then this plan's.
    func upTo(_ node: NodeID) -> PipelinePlan {
        var plan = self
        plan.steps = Self.needed(for: [node], of: steps)
        return plan
    }

    /// The steps that these nodes' results need, if what the tools of `known` make is there
    /// already. One of those is still needed if that has to be mixed in.
    ///
    /// - Parameter masks: also those that only make masks.
    package static func needed(for nodes: Set<NodeID>, of steps: [PipelineStep], knowing known: Set<NodeID> = [], masks: Bool = true) -> [PipelineStep] {
        var needed = nodes, result: [PipelineStep] = []
        for step in steps.reversed() where needed.contains(step.node) && (step.mixes || !known.contains(step.node)) {
            result.append(step)
            needed.insert(step.image)
            if let over = step.over { needed.insert(over) }
            if masks, let mask = step.mask { needed.insert(mask.node) }
        }
        return result.reversed()
    }

    /// A key for each result: two with the same key are the same picture. It's a hash of the
    /// tool that makes it, its settings, how much of its change is kept, and the keys of what
    /// it takes. So a setting changes the keys of its own step and those after it.
    ///
    /// - Parameter photo: the photo's own key, which has to cover everything about it that a
    ///   tool can use (`RenderContext`). Keys are only good while the app runs: `Hasher`
    ///   gives others the next time.
    package func keys(photo: Int) -> [NodeID: Int] {
        var keys: [NodeID: Int] = [.photo: photo]
        for step in steps {
            var hasher = Hasher()
            hasher.combine(step.key(on: keys[step.image]))
            hasher.combine(step.opacity)
            hasher.combine(step.over.map { keys[$0] })
            if let mask = step.mask {
                hasher.combine(keys[mask.node])
                hasher.combine(mask.undo.count)
                hasher.combine(mask.apply.count)
            }
            keys[step.node] = hasher.finalize()
        }
        return keys
    }
}

/// Renders an edit of a decoded, scene-referred image.
public enum Pipeline {
    /// What to run for a graph (`PipelinePlan.init`), one that has been resolved.
    ///
    /// - Parameters:
    ///   - sceneReferred: whether the photo is a raw (`RenderContext.sceneReferred`).
    ///   - isGray: whether the photo is gray (`RenderContext.isGray`).
    ///   - camera: the photo's camera and lens, for a Lens Correction that leaves them to the
    ///     photo (`LensModule.hasBeenSet`).
    public static func plan(_ graph: EditGraph, sceneReferred: Bool = true, isGray: Bool = false, camera: CameraInfo? = nil) -> PipelinePlan {
        let key = PlanKey(graph: graph, sceneReferred: sceneReferred, isGray: isGray, camera: camera, lensProfiles: LensProfiles.shared.revision)
        return plans.value(for: key) { PipelinePlan(graph, sceneReferred: sceneReferred, isGray: isGray, camera: camera) }
    }

    /// The same, with all that a plan takes from the photo.
    public static func plan(_ graph: EditGraph, for context: RenderContext) -> PipelinePlan {
        plan(graph, sceneReferred: context.sceneReferred, isGray: context.isGray, camera: context.camera)
    }

    /// Everything a plan depends on. Each frame of a drag asks for the same plan several times:
    /// for the picture's size, its shape and the render.
    private struct PlanKey: Equatable {
        var graph: EditGraph
        var sceneReferred: Bool
        var isGray: Bool
        var camera: CameraInfo?
        var lensProfiles: Int
    }
    private static let plans = Recent<PlanKey, PipelinePlan>(limit: 4)

    /// Renders on the CPU. This is the reference implementation.
    public static func render(_ source: ImageBuffer, graph: EditGraph,
                              context: RenderContext = RenderContext()) -> RenderResult {
        render(source, plan: plan(graph, for: context), context: context)
    }

    /// Renders a piece of a photo.
    ///
    /// - Parameter planning: what makes the plans for the piece and for the small copy.
    public static func render(_ region: PreparedRegion, planning: Planning = { plan($0, for: $1) }) -> RenderResult {
        var coarse: [NodeID: CoarseLevels] = [:]
        if let small = region.small {
            var changes: [NodeID: Plane] = [:]
            _ = render(small.image, plan: small.plan(planning), context: small.context,
                       coarse: small.places.mapValues { _ in .tell(level: SmallCopy.unusedLevels) }, changes: &changes)
            for (node, change) in changes { coarse[node] = .take(change, at: small.places[node]!, level: small.level) }
        }
        var none: [NodeID: Plane] = [:]
        return render(region.image, plan: region.plan(planning), context: region.context, coarse: coarse, changes: &none)
    }

    public typealias Planning = (EditGraph, RenderContext) -> PipelinePlan

    package static func render(_ source: ImageBuffer, plan: PipelinePlan, context: RenderContext) -> RenderResult {
        var none: [NodeID: Plane] = [:]
        return render(source, plan: plan, context: context, coarse: [:], changes: &none)
    }

    /// - Parameters:
    ///   - coarse: how the nodes' pyramids end, if not as in a whole render.
    ///   - changes: gets what the filters did that `coarse` asks for.
    private static func render(_ source: ImageBuffer, plan: PipelinePlan, context: RenderContext, coarse: [NodeID: CoarseLevels],
                               changes: inout [NodeID: Plane]) -> RenderResult {
        var context = context
        if context.noise == nil, plan.measuresNoise { context.noise = DenoiseModule.estimate(source, scale: context.pixelScale ?? context.scale) }
        // Each result is kept until its last use, and there it's changed in place: an edit
        // without masks works in one buffer.
        let lastUse = PipelinePlan.lastUse(in: plan.steps)
        var results: [NodeID: ImageBuffer] = [.photo: source]
        let photo = (source.width, source.height)
        func take(_ node: NodeID, for i: Int) -> ImageBuffer {
            (lastUse[node] == i ? results.removeValue(forKey: node) : results[node]) ?? plan.drawn(PipelineStep.MaskInput(node: node), photo: photo, context: context)!.image()
        }
        for (i, step) in plan.steps.enumerated() where step.drawn == nil {
            let mask = step.mask.map { plan.drawn($0, photo: photo, context: context)?.image() ?? plan.moved(take($0.node, for: i), $0, photo: photo, context: context) }
            // A branch with nothing in it is the picture itself.
            let over = step.over.map { $0 == step.image ? results[$0]! : take($0, for: i) }
            var image = step.module is any GradientMask ? ImageBuffer(width: source.width, height: source.height) : take(step.image, for: i)
            if let change = run(step, on: &image, over: over, mask: mask, context: context, coarse: coarse[step.node]) { changes[step.node] = change }
            results[step.node] = image
        }
        return RenderResult(image: results[plan.result]!, notes: plan.notes)
    }

    /// Runs one step on the CPU, and mixes the picture before and after it by its opacity and
    /// its mask. A picture that changed size can't be mixed.
    public static func run(_ step: PipelineStep, on image: inout ImageBuffer, mask: ImageBuffer? = nil, context: RenderContext) {
        _ = run(step, on: &image, over: nil, mask: mask, context: context, coarse: nil)
    }

    /// The same, with `coarse` for a step that's a `PyramidTool`.
    private static func run(_ step: PipelineStep, on image: inout ImageBuffer, over: ImageBuffer?, mask: ImageBuffer?, context: RenderContext,
                            coarse: CoarseLevels?) -> Plane? {
        guard step.opacity != nil || mask != nil else { return process(step, &image, over: over, context: context, coarse: coarse) }
        let before = step.makesMask ? ImageBuffer(width: image.width, height: image.height) : image
        let change = process(step, &image, over: over, context: context, coarse: coarse)
        guard before.width == image.width && before.height == image.height else { return change }
        if let mask {
            guard mask.width == image.width && mask.height == image.height else {
                image = before
                return change
            }
            blendInPlace(&image, under: before, mask: mask, opacity: step.opacity ?? 1)
        } else if let opacity = step.opacity {
            blendInPlace(&image, under: before, opacity: opacity)
        }
        return change
    }

    private static func process(_ step: PipelineStep, _ image: inout ImageBuffer, over: ImageBuffer?, context: RenderContext, coarse: CoarseLevels?) -> Plane? {
        if let over, let mix = step.module as? MixModule {
            mix.process(&image, over: over)
            return nil
        }
        let context = step.context(context)
        if let coarse, let tool = step.module as? any PyramidTool { return tool.process(&image, context: context, coarse: coarse) }
        if context.pixelScale != nil, case .warp(let warp) = step.geometry(inputWidth: image.width, inputHeight: image.height, context: context) {
            image = image.warpedToNearest(warp)
        } else {
            step.module.process(&image, context: context)
        }
        return nil
    }

    /// result = before + (after − before) · opacity
    package static func blendInPlace(_ after: inout ImageBuffer, under before: ImageBuffer, opacity: Float) {
        let n = after.pixels.count
        after.pixels.withUnsafeMutableBufferPointer { a in
            before.pixels.withUnsafeBufferPointer { b in
                let ap = a.baseAddress!, bp = b.baseAddress!
                Parallel.forChunks(count: n) { range in
                    for i in range { ap[i] = bp[i] + (ap[i] - bp[i]) * opacity }
                }
            }
        }
    }

    /// result = before + (after − before) · mask · opacity. They have the same size.
    package static func blendInPlace(_ after: inout ImageBuffer, under before: ImageBuffer, mask: ImageBuffer, opacity: Float) {
        let n = after.pixels.count
        after.pixels.withUnsafeMutableBufferPointer { a in
            before.pixels.withUnsafeBufferPointer { b in
                mask.pixels.withUnsafeBufferPointer { m in
                    let ap = a.baseAddress!, bp = b.baseAddress!, mp = m.baseAddress!
                    Parallel.forChunks(count: n) { range in
                        // A mask is the first of a pixel's four numbers.
                        for i in range { ap[i] = bp[i] + (ap[i] - bp[i]) * clamp(mp[i & ~3], 0, 1) * opacity }
                    }
                }
            }
        }
    }
}

/// The last few values worked out, by what they were worked out from.
final class Recent<Key: Equatable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(key: Key, value: Value)] = []
    private let limit: Int

    init(limit: Int) { self.limit = limit }

    func value(for key: Key, _ make: () -> Value) -> Value {
        if let known = lock.withLock({ entries.first { $0.key == key } }) { return known.value }
        let value = make()
        lock.withLock { entries = [(key, value)] + entries.prefix(limit - 1) }
        return value
    }
}
