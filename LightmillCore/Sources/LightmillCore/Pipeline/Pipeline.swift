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
    /// How much of its change to keep, for each pixel.
    public var mask: MaskInput?
    /// What its result is.
    public var type = PictureType(.color(.scene))
    /// It makes a mask from a picture: with less opacity, or through another mask, there's
    /// less of the mask, and not a bit of the picture in it.
    public var makesMask = false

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

    /// How many steps, up to and including Denoise, come before the photo's geometry. They
    /// see the photo as decoded, whatever is straightened, cropped or adjusted after them.
    var leading: Int {
        steps.prefix { $0.type.frame.isEmpty }.lastIndex { $0.module is DenoiseModule }.map { $0 + 1 } ?? 0
    }

    /// The steps the finished photo itself goes through, without those that make masks.
    var path: [PipelineStep] {
        var path: [PipelineStep] = [], at = steps.last?.node
        for step in steps.reversed() where step.node == at {
            path.append(step)
            at = step.image
        }
        return path.reversed()
    }

    /// The node whose result the GPU renderer keeps while later steps change: Denoise, which
    /// takes most of a render's time there, if it comes before the photo's geometry. If not,
    /// the photo.
    package var kept: NodeID {
        path.prefix { $0.type.frame.isEmpty }.last { $0.module is DenoiseModule }?.node ?? .photo
    }

    /// The last of the steps that takes each result: there it can be changed in place. A gradient
    /// takes nothing from the photo it's drawn on.
    package static func lastUse(in steps: [PipelineStep]) -> [NodeID: Int] {
        var lastUse: [NodeID: Int] = [:]
        for (i, step) in steps.enumerated() {
            if !(step.module is any GradientMask) { lastUse[step.image] = i }
            if let mask = step.mask { lastUse[mask.node] = i }
        }
        return lastUse
    }

    /// The steps up to a node, whose result is then this plan's.
    func upTo(_ node: NodeID) -> PipelinePlan {
        var plan = self
        plan.steps = Self.needed(for: node, of: steps)
        return plan
    }

    /// The steps that `node`'s result needs, if `known`'s is there already.
    package static func needed(for node: NodeID, of steps: [PipelineStep], knowing known: NodeID = .photo) -> [PipelineStep] {
        var needed: Set = [node], result: [PipelineStep] = []
        for step in steps.reversed() where needed.contains(step.node) && step.node != known {
            result.append(step)
            needed.insert(step.image)
            if let mask = step.mask { needed.insert(mask.node) }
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
            hasher.combine(ObjectIdentifier(type(of: step.module)))
            hasher.combine(step.module)
            hasher.combine(step.opacity)
            hasher.combine(keys[step.image])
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
    ///   - warp: a region's (`PreparedRegion.warp`), in place of the edit's own warps.
    public static func plan(_ graph: EditGraph, sceneReferred: Bool = true, isGray: Bool = false, camera: CameraInfo? = nil,
                            warp: PixelWarp? = nil) -> PipelinePlan {
        // A warp can't be compared with the last one's.
        if let warp { return PipelinePlan(graph, sceneReferred: sceneReferred, isGray: isGray, camera: camera, warp: warp) }
        let key = PlanKey(graph: graph, sceneReferred: sceneReferred, isGray: isGray, camera: camera, lensProfiles: LensProfiles.shared.revision)
        return plans.value(for: key) { PipelinePlan(graph, sceneReferred: sceneReferred, isGray: isGray, camera: camera) }
    }

    /// The same, with all that a plan takes from the photo.
    public static func plan(_ graph: EditGraph, for context: RenderContext, warp: PixelWarp? = nil) -> PipelinePlan {
        plan(graph, sceneReferred: context.sceneReferred, isGray: context.isGray, camera: context.camera, warp: warp)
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
    ///
    /// - Parameter warp: a region's (`PreparedRegion.warp`), in place of the edit's own warps.
    public static func render(_ source: ImageBuffer, warp: PixelWarp? = nil, graph: EditGraph,
                              context: RenderContext = RenderContext()) -> RenderResult {
        render(source, plan: plan(graph, for: context, warp: warp), context: context)
    }

    /// Renders a piece of a photo.
    ///
    /// - Parameter planning: what makes the plans for the piece and for the small copy.
    public static func render(_ region: PreparedRegion, planning: Planning = { plan($0, for: $1, warp: $2) }) -> RenderResult {
        var coarse: [NodeID: CoarseLevels] = [:]
        if let small = region.small {
            var changes: [NodeID: Plane] = [:]
            _ = render(small.image, plan: small.plan(planning), context: small.context,
                       coarse: small.places.mapValues { _ in .tell(level: SmallCopy.unusedLevels) }, changes: &changes)
            for (node, change) in changes { coarse[node] = .take(change, at: small.places[node]!, level: small.level) }
        }
        var none: [NodeID: Plane] = [:]
        return render(region.image, plan: planning(region.graph, region.context, region.warp), context: region.context, coarse: coarse, changes: &none)
    }

    public typealias Planning = (EditGraph, RenderContext, PixelWarp?) -> PipelinePlan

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
            var image = step.module is any GradientMask ? ImageBuffer(width: source.width, height: source.height) : take(step.image, for: i)
            if let change = run(step, on: &image, mask: mask, context: context, coarse: coarse[step.node]) { changes[step.node] = change }
            results[step.node] = image
        }
        return RenderResult(image: results[plan.result]!, notes: plan.notes)
    }

    /// Runs one step on the CPU, and mixes the picture before and after it by its opacity and
    /// its mask. A picture that changed size can't be mixed.
    public static func run(_ step: PipelineStep, on image: inout ImageBuffer, mask: ImageBuffer? = nil, context: RenderContext) {
        _ = run(step, on: &image, mask: mask, context: context, coarse: nil)
    }

    /// The same, with `coarse` for a step that's a `PyramidTool`.
    private static func run(_ step: PipelineStep, on image: inout ImageBuffer, mask: ImageBuffer?, context: RenderContext, coarse: CoarseLevels?) -> Plane? {
        guard step.opacity != nil || mask != nil else { return process(step, &image, context: context, coarse: coarse) }
        let before = step.makesMask ? ImageBuffer(width: image.width, height: image.height) : image
        let change = process(step, &image, context: context, coarse: coarse)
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

    private static func process(_ step: PipelineStep, _ image: inout ImageBuffer, context: RenderContext, coarse: CoarseLevels?) -> Plane? {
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
