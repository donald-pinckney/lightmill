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

/// One module to run, with what the pipeline worked out about it.
public struct PipelineStep: @unchecked Sendable {
    public let instance: ModuleInstanceID
    public let module: any EditModule
    /// Uniform blend opacity (0…1), or nil for full strength.
    public let opacity: Float?
}

/// What to run for an edit, and what the user should be told about it. Shared by the CPU
/// and GPU renderers so they make the same decisions.
public struct PipelinePlan: Sendable {
    public var steps: [PipelineStep]
    public var notes: [RenderNote]
}

/// Runs an edit's modules over a decoded, scene-referred image.
public enum Pipeline {
    /// The steps that render `history`. `sceneReferred` is whether the input is a raw
    /// (`RenderContext.sceneReferred`): only those get default tone mapping when the edit
    /// has none.
    /// `camera`: the photo's camera and lens, for lens corrections whose settings weren't
    /// set for this photo (`LensModule.hasBeenSet`), which darktable takes from the photo.
    public static func plan(_ history: EditHistory, sceneReferred: Bool = true, camera: CameraInfo? = nil) -> PipelinePlan {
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
                if let conversion = PrimariesConversion.convert(item, workingSpace: darktableWorkingSpace(pipe)) {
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
        return PipelinePlan(steps: WarpChain.merged(denoisingAfterGeometry(steps)), notes: notes)
    }

    /// darktable's input profile has a "blue mapping" option (on in 19 of the user's 1,002
    /// edits, with a linear Rec.709 working space; the working space alone changes
    /// nothing measurable). Measured with darktable-cli, raw stages and the input profile
    /// only, linear Rec.2020 out: turning it on is an exact linear map of the whole
    /// photo (fits a 3×3 matrix to 0.002 %) that depends on the photo's as-shot white
    /// balance: grey × (0.81, 0.92, 1.25) on a shot whose camera balance was (1.59, 1,
    /// 1.82), × (0.74, 0.86, 1.44) on one at (1.48, 1, 2.02). That is darktable keeping
    /// the camera's as-shot balance on top of its reference balance. Lightmill does the same
    /// by balancing to the as-shot light first; on the edit that showed it, b* went from
    /// 13.3 off to 0.1.
    static func balancingAsShotForBlueMapping(_ steps: [PipelineStep], pipe: [HistoryItem]) -> [PipelineStep] {
        guard let colorin = pipe.last(where: { $0.operation == "colorin" }), colorin.enabled,
              Self.colorinBlueMapping(colorin) else { return steps }
        var balance = ColorCalibrationModule()
        balance.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
        let id = ModuleInstanceID(operation: "colorin")
        return [PipelineStep(instance: id, module: balance, opacity: nil)] + steps
    }

    /// The input profile's `blue_mapping` (v7: after the profile type, its 512-byte file
    /// name, the intent and the gamut clipping).
    static func colorinBlueMapping(_ item: HistoryItem) -> Bool {
        guard item.moduleVersion == 7, item.params.count >= 528 else { return false }
        return item.params.subdata(in: 524..<528).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) } != 0
    }

    /// Denoise moved after the orientation and lens / perspective warps that follow it in
    /// darktable's order. Orientation commutes with it exactly (the filter is the same in
    /// every direction); the warps resample, which changes noise little at the scales they
    /// work at. It lets the editor keep the oriented photo on the GPU and denoise there,
    /// instead of denoising, fetching the image back to orient it and sending it again.
    static func denoisingAfterGeometry(_ steps: [PipelineStep]) -> [PipelineStep] {
        var steps = steps
        func isGeometry(_ m: any EditModule) -> Bool { m is FlipModule || m is any WarpModule }
        var i = 0
        while i < steps.count {
            if steps[i].module is DenoiseModule {
                var j = i + 1
                while j < steps.count, isGeometry(steps[j].module) { j += 1 }
                if j > i + 1 {
                    let d = steps.remove(at: i)
                    steps.insert(d, at: j - 1)
                    i = j
                    continue
                }
            }
            i += 1
        }
        return steps
    }

    /// Renders on the CPU. This is the reference implementation.
    public static func render(_ source: ImageBuffer, history: EditHistory, context: RenderContext = RenderContext()) -> RenderResult {
        let plan = plan(history, sceneReferred: context.sceneReferred, camera: context.camera)
        var image = source
        for step in plan.steps { run(step, on: &image, context: context) }
        return RenderResult(image: image, notes: plan.notes)
    }

    /// Runs one step on the CPU, including its blend opacity.
    public static func run(_ step: PipelineStep, on image: inout ImageBuffer, context: RenderContext) {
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

public extension EditHistory {
    /// Where a photo's develop starts: the scene-referred defaults for a raw, and the
    /// photo as it is for anything else.
    static func defaults(isRaw: Bool) -> EditHistory {
        isRaw ? sceneReferredDefaults() : displayReferredDefaults()
    }

    /// What a JPEG, HEIC or TIFF gets: orientation, and tone mapping present but off.
    /// These were developed by
    /// the camera already (tone-mapped, white-balanced, brightened), so Lightmill's raw
    /// defaults would develop them twice: +0.7 EV, a second tone curve and a white
    /// balance guessed without the camera's data. With this, exporting an untouched photo
    /// gives back the original.
    static func displayReferredDefaults() -> EditHistory {
        EditHistory(items: [FlipModule().historyItem(), SigmoidModule.smooth.historyItem(enabled: false)], order: .v50)
    }

    /// What a freshly imported raw gets, matching darktable's scene-referred defaults:
    /// orientation from the file, +0.7 EV with the camera's exposure compensation undone,
    /// white balance from the camera via color calibration, and sigmoid tone mapping; plus,
    /// as most raw converters do (decided 2026-11-27), gentle sharpening (darktable's own
    /// sharpen defaults: radius 2, amount 0.5, threshold 0.5), colour noise reduction
    /// (Denoise's Color at 50 %, Luminance off, so nothing is softened), and a lift of
    /// saturation in the highlights (decided 2026-12-21, #17). The tone curve takes a
    /// bright saturated colour (a blue sky) towards white, channel by channel, and
    /// "smooth"'s primaries take a little more, so skies came out pale beside the camera's
    /// own picture and LibRaw's: median chroma 0.4 of the camera JPEG's on a Canon and a
    /// Samsung sample, 0.5 to 0.6 with this. It's weighted to the highlights because the
    /// rest of a picture already matches; a lift everywhere overshot most cameras.
    /// Photos imported before keep the defaults they were imported with.
    static func sceneReferredDefaults() -> EditHistory {
        var exposure = ExposureModule()
        exposure.exposure = 0.7
        exposure.compensateExposureBias = true
        var calibration = ColorCalibrationModule()
        calibration.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
        var colorDenoise = DenoiseModule()
        colorDenoise.luminance = 0
        var grading = ColorBalanceRGBModule()
        grading.saturation.highlights = 0.4
        let items: [HistoryItem] = [
            FlipModule().historyItem(),
            exposure.historyItem(),
            calibration.historyItem(),
            colorDenoise.historyItem(),
            grading.historyItem(),
            SharpenModule().historyItem(),
            SigmoidModule.smooth.historyItem(),
        ]
        return EditHistory(items: items, order: .v50)
    }

    /// The typed settings of an instance, or the module's defaults if it isn't in the stack.
    func settings<M: EditModule>(_ type: M.Type, multiPriority: Int32 = 0) -> M? {
        if multiPriority == 0, let converted = convertedToneMapping(), let module = ToneMappingConversion.convert(converted)?.module as? M {
            return module
        }
        guard let item = current(ModuleInstanceID(operation: M.operation, multiPriority: multiPriority)) else { return M() }
        return try? M(darktable: item.params, version: item.moduleVersion)
    }

    /// Records new settings for an instance, keeping its blend settings and name.
    mutating func update<M: EditModule>(_ module: M, multiPriority: Int32 = 0, enabled: Bool = true) {
        let id = ModuleInstanceID(operation: M.operation, multiPriority: multiPriority)
        record(module.historyItem(enabled: enabled, multiPriority: multiPriority, carryingOver: current(id)))
    }

    /// Puts one module back where the photo's develop started (`start`, its default edit):
    /// the same settings and the same on/off state, as Reset All does for every module.
    /// A module the start doesn't have gets its default settings, switched off. Blend
    /// settings and the instance's name are kept. Records nothing if it's already there.
    mutating func reset(_ id: ModuleInstanceID, to start: EditHistory) {
        let now = current(id)
        let target: HistoryItem
        if var initial = start.current(id) {
            if let now {
                initial.blendVersion = now.blendVersion
                initial.blendParams = now.blendParams
                initial.multiName = now.multiName
                initial.multiNameHandEdited = now.multiNameHandEdited
            }
            target = initial
        } else {
            guard let now, let type = ModuleRegistry.type(for: id.operation) else { return }
            target = type.init().historyItem(enabled: false, multiPriority: id.multiPriority, carryingOver: now)
        }
        guard now != target else { return }
        record(target)
    }

    /// Turns an instance on or off without changing its settings.
    mutating func setEnabled(_ enabled: Bool, for id: ModuleInstanceID) {
        // Turning Tone Mapping off in an AgX edit: a sigmoid item (off) takes over.
        if id == ModuleInstanceID(operation: SigmoidModule.operation), let converted = convertedToneMapping(),
           let module = ToneMappingConversion.convert(converted)?.module {
            record(module.historyItem(enabled: enabled))
            return
        }
        guard var item = current(id), item.enabled != enabled else { return }
        item.enabled = enabled
        record(item)
    }
}
