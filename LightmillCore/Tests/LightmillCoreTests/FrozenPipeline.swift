@testable import LightmillCore
import Foundation

/// `Pipeline.plan` and `Pipeline.render` as they were before the edit graph, when a render was
/// worked out from darktable's history: what the graph's renders have to equal, to the bit.
///
/// A copy, so that comparing with it means something: `Pipeline.plan(history)` makes a graph
/// now. Don't change it with the pipeline. It goes when darktable's history isn't what's
/// stored any more (#133).
enum FrozenPipeline {
    struct Plan {
        var steps: [PipelineStep]
        var notes: [RenderNote]

        var measuresNoise: Bool { steps.contains { ($0.module as? DenoiseModule)?.isActive == true } }

        var leading: Int {
            let geometry = steps.firstIndex { $0.module is FlipModule || $0.module is CropModule || $0.module is WarpChain || $0.module is any WarpModule }
            return steps[..<(geometry ?? steps.count)].lastIndex { $0.module is DenoiseModule }.map { $0 + 1 } ?? 0
        }
    }

    /// The steps that render `history`. `sceneReferred` is whether the input is a raw
    /// (`RenderContext.sceneReferred`): only those get default tone mapping when the edit
    /// has none.
    /// `camera`: the photo's camera and lens, for lens corrections whose settings weren't
    /// set for this photo (`LensModule.hasBeenSet`), which darktable takes from the photo.
    static func plan(_ history: EditHistory, sceneReferred: Bool = true, camera: CameraInfo? = nil) -> Plan {
        var steps: [PipelineStep] = []
        var notes: [RenderNote] = []
        var hasDisplayTransform = false
        let pipe = history.pipe.filter(\.enabled)

        // A sigmoid item, on or off, takes over from a converted tone mapper (AgX).
        let hasSigmoid = history.current(ModuleInstanceID(operation: SigmoidModule.operation)) != nil
        for item in pipe {
            if ToneMappingConversion.converted.contains(item.operation) {
                guard !hasSigmoid, let conversion = ToneMappingConversion.convert(item) else { continue }
                notes.append(RenderNote(instance: item.instance, kind: .partial, detail: conversion.detail))
                steps.append(PipelineStep(instance: item.instance, module: conversion.module, opacity: nil))
                hasDisplayTransform = true
                continue
            }
            if item.operation == ShadowsHighlightsConversion.operation {
                // Shadows & highlights: Tone Equalizer's job, before tone mapping (where
                // darktable runs it after, on display values).
                if let t = steps.lastIndex(where: { $0.module is SigmoidModule }),
                   let sigmoid = steps[t].module as? SigmoidModule,
                   let conversion = ShadowsHighlightsConversion.convert(item, toneMapping: sigmoid) {
                    notes.append(RenderNote(instance: item.instance, kind: .partial, detail: conversion.detail))
                    steps.insert(PipelineStep(instance: item.instance, module: conversion.module, opacity: nil), at: t)
                } else if ShadowsHighlightsConversion.settings(item) != nil {
                    notes.append(RenderNote(instance: item.instance, kind: .moduleMissing,
                                            detail: localized("shadows & highlights needs tone mapping before it to convert; skipped")))
                }
                continue
            }
            if item.operation == PrimariesConversion.operation {
                // rgb primaries: a colour mix, which is Color Calibration's job.
                if let conversion = PrimariesConversion.convert(item, workingSpace: Pipeline.darktableWorkingSpace(pipe)) {
                    notes.append(RenderNote(instance: item.instance, kind: .partial, detail: conversion.detail))
                    steps.append(PipelineStep(instance: item.instance, module: conversion.module, opacity: nil))
                }
                continue
            }
            if ModuleRegistry.handledByDecoder.contains(item.operation) {
                if let note = ModuleRegistry.decoderNote(item) { notes.append(note) }
                continue
            }
            let module: any EditModule
            do {
                guard let decoded = try ModuleRegistry.decode(item) else {
                    if ModuleRegistry.displayTransforms.contains(item.operation) {
                        notes.append(RenderNote(instance: item.instance, kind: .substituted,
                                                detail: localized("\(item.operation) isn't in Lightmill yet; using Tone Mapping (sigmoid) instead")))
                    } else {
                        notes.append(RenderNote(instance: item.instance, kind: .moduleMissing,
                                                detail: localized("\(item.operation) isn't in Lightmill yet; skipped")))
                    }
                    continue
                }
                if let lens = decoded as? LensModule, !lens.hasBeenSet, let camera, let db = LensProfiles.shared.database {
                    module = lens.forPhoto(camera, database: db)
                } else {
                    module = decoded
                }
            } catch {
                notes.append(RenderNote(instance: item.instance, kind: .unreadable, detail: "\(error)"))
                continue
            }

            if ModuleRegistry.displayTransforms.contains(item.operation) { hasDisplayTransform = true }
            for feature in module.unsupportedFeatures {
                notes.append(RenderNote(instance: item.instance, kind: .partial, detail: localized("\(feature) not supported yet")))
            }
            let blend = BlendSettings(darktable: item.blendParams)?.uniformOpacity()
            if let unsupported = blend?.unsupported {
                notes.append(RenderNote(instance: item.instance, kind: .partial,
                                        detail: localized("\(unsupported) not supported yet; applied to the whole image")))
            }
            steps.append(PipelineStep(instance: item.instance, module: module, opacity: blend?.opacity))
        }

        // A raw edit with no tone mapping at all (some darktable edits) gets the default so
        // it's viewable. One that has tone mapping switched off (a JPEG's defaults, or the
        // user's choice) is left without, and so is a photo developed elsewhere: darktable
        // shows a JPEG or HEIC as it is, and its edits of them have no tone mapping.
        let choseNone = history.pipe.contains { !$0.enabled && ModuleRegistry.displayTransforms.contains($0.operation) }
        if !hasDisplayTransform && !choseNone && sceneReferred {
            let id = ModuleInstanceID(operation: SigmoidModule.operation)
            steps.append(PipelineStep(instance: id, module: SigmoidModule.smooth, opacity: nil))
            if !pipe.contains(where: { ModuleRegistry.displayTransforms.contains($0.operation) }) {
                notes.append(RenderNote(instance: id, kind: .substituted,
                                        detail: localized("no tone mapping in this edit; added the default so the image is viewable")))
            }
        }
        steps = balancingAsShotForBlueMapping(steps, pipe: pipe)
        return Plan(steps: merged(steps), notes: notes)
    }

    static func balancingAsShotForBlueMapping(_ steps: [PipelineStep], pipe: [HistoryItem]) -> [PipelineStep] {
        guard let colorin = pipe.last(where: { $0.operation == "colorin" }), colorin.enabled,
              Pipeline.colorinBlueMapping(colorin) else { return steps }
        var balance = ColorCalibrationModule()
        balance.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
        let id = ModuleInstanceID(operation: "colorin")
        return [PipelineStep(instance: id, module: balance, opacity: nil)] + steps
    }

    /// Renders on the CPU. This is the reference implementation.
    ///
    /// - Parameter warp: a region's (`PreparedRegion.warp`), in place of the edit's own warps.
    static func render(_ source: ImageBuffer, warp: PixelWarp? = nil, history: EditHistory,
                              context: RenderContext = RenderContext()) -> RenderResult {
        let plan = plan(history, sceneReferred: context.sceneReferred, camera: context.camera)
        var context = context
        if context.noise == nil, plan.measuresNoise { context.noise = DenoiseModule.estimate(source, scale: context.scale) }
        var image = source
        for step in plan.steps[..<plan.leading] { run(step, on: &image, context: context) }
        if let warp { image = image.warped(warp) }
        for step in plan.steps[plan.leading...] { run(step, on: &image, context: context) }
        return RenderResult(image: image, notes: plan.notes)
    }

    /// The warp a step does, if it's a warp that does something here.
    static func warp(_ step: PipelineStep) -> AnyWarp? {
        guard step.opacity == nil else { return nil }
        if let m = step.module as? RotatePerspectiveModule, !m.isIdentity { return .rotatePerspective(m) }
        if let m = step.module as? LensModule, let c = m.correction(), m.does != (false, false, false) { return .lens(m, c) }
        return nil
    }

    /// Steps with each run of two or more warps replaced by one chain.
    static func merged(_ steps: [PipelineStep]) -> [PipelineStep] {
        var out: [PipelineStep] = []
        var run: [(PipelineStep, AnyWarp)] = []
        func flush() {
            if run.count > 1 {
                var chain = WarpChain()
                chain.parts = run.map { WarpChain.Part(warp: $0.1, node: NodeID("\($0.0.instance)")) }
                out.append(PipelineStep(instance: run[0].0.instance, module: chain, opacity: nil))
            } else {
                out += run.map(\.0)
            }
            run = []
        }
        for step in steps {
            if let w = warp(step) { run.append((step, w)) } else { flush(); out.append(step) }
        }
        flush()
        return out
    }

    /// Runs one step on the CPU, including its blend opacity.
    static func run(_ step: PipelineStep, on image: inout ImageBuffer, context: RenderContext) {
        guard let opacity = step.opacity else {
            step.module.process(&image, context: context)
            return
        }
        let before = image
        step.module.process(&image, context: context)
        if before.width == image.width && before.height == image.height {
            blendInPlace(&image, under: before, opacity: opacity)
        }
    }

    /// result = before + (after − before) · opacity
    static func blendInPlace(_ after: inout ImageBuffer, under before: ImageBuffer, opacity: Float) {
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
}
