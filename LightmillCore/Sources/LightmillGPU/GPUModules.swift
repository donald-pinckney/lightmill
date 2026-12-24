import Foundation
import LightmillCore

// GPU versions of LightmillCore's modules. Each packs its settings into the kernel's
// parameter array and queues the same maths as the CPU reference.

extension ExposureModule: GPUModule {
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        let ev = effectiveExposure(context)
        let scale = 1 / (exp2f(-ev) - black)
        try frame.run(.exposure, [frame.image], [black, scale])
    }
}

extension ColorCalibrationModule: GPUModule {
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        let m = matrix(context: context)
        var g = SIMD3(grey[0], grey[1], grey[2])
        let mono = abs(g.sum()) > 1e-6
        if mono && normalizeGrey { g /= g.sum() }
        let params: [Float] = [m.r0.x, m.r0.y, m.r0.z, m.r1.x, m.r1.y, m.r1.z, m.r2.x, m.r2.y, m.r2.z,
                               mono ? 1 : 0, g.x, g.y, g.z]
        try frame.run(.matrix3, [frame.image], params)
    }
}

extension SigmoidModule: GPUModule {
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        let c = curve
        let mode: Float = colorProcessing == ColorProcessing.rgbRatio.rawValue ? 1 : 0
        let keep = min(max(huePreservation / 100, 0), 1)
        // The primaries section: into the rendering primaries, the curve, and back.
        let primaries = self.primaries
        if let p = primaries { try frame.run(.matrix3, [frame.image], Self.matrixParams(p.into)) }
        try frame.run(.sigmoid, [frame.image], [c.white, c.fog, c.n, c.logK, c.m, mode, keep])
        if let p = primaries { try frame.run(.matrix3, [frame.image], Self.matrixParams(p.outOf)) }
    }

    /// `matrix3` kernel parameters: a 3×3 matrix, no monochrome.
    static func matrixParams(_ m: Mat3) -> [Float] {
        [m.r0.x, m.r0.y, m.r0.z, m.r1.x, m.r1.y, m.r1.z, m.r2.x, m.r2.y, m.r2.z, 0, 0, 0, 0]
    }
}

extension ToneEqualizerModule: GPUModule {
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard gains.contains(where: { $0 != 0 }) else { return }
        let mask = try frame.scratch("teq.mask", floatsPerPixel: 1)
        let pair = try frame.scratch("teq.pair", floatsPerPixel: 2)
        let tmp = try frame.scratch("teq.tmp", floatsPerPixel: 2)

        try frame.run(.teqMask, [frame.image, mask, pair], [Float(method), exp2f(exposureBoost), exp2f(contrastBoost)])

        if details != 0 {
            let radius = Float(guidedFilterRadius(width: frame.width, height: frame.height, context: context))
            for _ in 0..<passes {
                try frame.run(.boxH, [pair, tmp], [radius])
                try frame.run(.boxV, [tmp, pair], [radius])
                try frame.run(.teqAB, [pair], [guidedFilterEpsilon])
                try frame.run(.boxH, [pair, tmp], [radius])
                try frame.run(.boxV, [tmp, pair], [radius])
                try frame.run(.teqRefine, [mask, pair])
            }
        }
        let lines = lines()
        try frame.run(.teqApply, [frame.image, mask], [max(smoothing, 0.1)] + curveWeights()
            + [Float(lines.count)] + lines.flatMap { [$0.from, $0.to, $0.offset, $0.slope] })
    }
}

extension ColorBalanceRGBModule: GPUModule {
    /// The `colorbalance` kernel's parameters after width and height; offsets match the
    /// CB_* constants in Kernels.slang.
    public func gpuParams() -> [Float] {
        let space = RGBSpace.rec2020
        func m(_ x: Mat3) -> [Float] { [x.r0.x, x.r0.y, x.r0.z, x.r1.x, x.r1.y, x.r1.z, x.r2.x, x.r2.y, x.r2.z] }
        func v(_ x: SIMD3<Float>) -> [Float] { [x.x, x.y, x.z] }
        let tLift = Self.tint(shadows, toRGB: space.fromXYZ), tPower = Self.tint(midtones, toRGB: space.fromXYZ)
        let tGain = Self.tint(highlights, toRGB: space.fromXYZ), tOffset = Self.tint(global, toRGB: space.fromXYZ)
        let hue = hueAngle * .pi / 180
        let brillianceOn = !(brilliance.global == 0 && brilliance.shadows == 0 && brilliance.midtones == 0 && brilliance.highlights == 0)
        let chromaNeutral = chroma.global == 0 && chroma.shadows == 0 && chroma.midtones == 0 && chroma.highlights == 0
        let saturationNeutral = saturation.global == 0 && saturation.shadows == 0 && saturation.midtones == 0 && saturation.highlights == 0
        let labOn = hueAngle != 0 || !chromaNeutral || !saturationNeutral || vibrance != 0
        var p: [Float] = []
        p += m(space.toXYZ) + m(space.fromXYZ) + m(Oklab.m1) + m(Oklab.m2) + m(Oklab.m1Inv) + m(Oklab.m2Inv)  // 2…55
        p += v(space.luminance) + [exp2f(whiteFulcrum), shadowsWeight, highlightsWeight]                   // 56…61
        p += [brilliance.global, brilliance.shadows, brilliance.midtones, brilliance.highlights]           // 62…65
        p += [global.luminance] + v(tOffset) + [shadows.luminance] + v(tLift)                             // 66…73
        p += [highlights.luminance] + v(tGain) + [midtones.luminance] + v(tPower)                         // 74…81
        p += [brillianceOn ? 1 : 0, (midtones.luminance != 0 || midtones.chroma != 0) ? 1 : 0,
              contrast != 0 ? 1 : 0, labOn ? 1 : 0, hueAngle != 0 ? 1 : 0]                                 // 82…86
        p += [contrast, max(greyFulcrum, 0.01), cosf(hue), sinf(hue)]                                       // 87…90
        p += [chroma.global, chroma.shadows, chroma.midtones, chroma.highlights, vibrance]                  // 91…95
        p += [saturation.global, saturation.shadows, saturation.midtones, saturation.highlights]           // 96…99
        return p
    }

    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard !isNeutral else { return }
        try frame.run(.colorbalance, [frame.image], gpuParams())
    }
}

extension GPUFrame {
    /// `LocalLaplacian.apply`, with a buffer per pyramid level (see Kernels.slang): the input is
    /// `guide`, and its result is in the buffer that's returned.
    ///
    /// The pictures remapped around each reference are planes of one buffer, so that every
    /// level takes one pass, and only level 1 and the ones after it are stored.
    ///
    /// - Parameters:
    ///   - averages: the planes start with one more, of the picture whose averages are the
    ///     coarsest level. If not, it's the input's own.
    ///   - remapDown: queues what makes level 1 of every plane, of the size it gets.
    ///   - details: queues what makes level 0's coefficients, from level 1 of the planes and
    ///     its size, into the last buffer.
    ///
    /// If the frame's `coarse` is set, its coarsest levels go to or come from there. Nil if that's
    /// all it had to do.
    func apply(_ filter: LocalLaplacian, to guide: GPUBuffer, levels: Int, averages: Bool = false,
               remapDown: (_ planes: GPUBuffer, _ size: (Int, Int)) throws -> Void,
               details: (_ planes: GPUBuffer, _ size: (Int, Int), _ result: GPUBuffer) throws -> Void) throws -> GPUBuffer? {
        var levels = levels, finest = 0
        if case .take(_, _, let level) = coarse { levels = level + 1 }
        if case .tell(let level, _, andNothingElse: true) = coarse { finest = level }
        var sizes = [(width, height)]
        while sizes.count < levels { let (a, b) = sizes[sizes.count - 1]; sizes.append(((a + 1) / 2, (b + 1) / 2)) }
        func buffers(_ name: String, _ levels: Range<Int>, planes: Int = 1) throws -> [GPUBuffer] {
            try levels.map { try scratch("lap.\(name)\($0)", floats: sizes[$0].0 * sizes[$0].1 * planes) }
        }
        func down(_ from: GPUBuffer, _ to: GPUBuffer, level l: Int, planes: Int = 1) throws {
            try run(.pyrDown, [from, to], [Float(sizes[l - 1].0), Float(sizes[l - 1].1), Float(planes)], width: sizes[l].0, height: sizes[l].1 * planes)
        }
        let guide = [guide] + (try buffers("guide", 1..<levels))
        for l in 1..<levels { try down(guide[l - 1], guide[l], level: l) }

        // planes[l] is level l + 1.
        let first = averages ? 1 : 0, count = first + filter.count
        let planes = try buffers("planes", 1..<levels, planes: count), output = try buffers("output", 0..<levels)
        try remapDown(planes[0], sizes[1])
        for l in 1..<(levels - 1) { try down(planes[l - 1], planes[l], level: l + 1, planes: count) }
        if finest == 0 { try details(planes[0], sizes[1], output[0]) }
        for l in max(finest, 1)..<max(levels - 1, 1) {
            try run(.lapDetails, [guide[l], planes[l - 1], planes[l], output[l]],
                    [Float(sizes[l + 1].0), Float(sizes[l + 1].1), Float(first), Float(filter.count), filter.first, filter.last, filter.perUnit],
                    width: sizes[l].0, height: sizes[l].1)
        }

        // Collapse, from the coarsest level.
        var last = averages ? planes[levels - 2] : guide[levels - 1]
        if case .take(let change, let at, _) = coarse {
            last = output[levels - 1]
            try run(.lapCoarsest, [guide[levels - 1], change.buffer, last], [Float(change.width), Float(change.height), at.stepX, at.firstX, at.stepY, at.firstY],
                    width: sizes[levels - 1].0, height: sizes[levels - 1].1)
        }
        for l in stride(from: levels - 2, through: finest, by: -1) {
            try run(.pyrUp, [last, output[l], output[l]], [Float(sizes[l + 1].0), Float(sizes[l + 1].1)], width: sizes[l].0, height: sizes[l].1)
            last = output[l]
            if case .tell(l, let change, _) = coarse {
                try run(.lapChange, [guide[l], last, change.buffer], width: change.width, height: change.height)
            }
        }
        return finest == 0 ? last : nil
    }
}

extension LocalLaplacian {
    /// How its kernels know the references.
    fileprivate var gpuParams: [Float] { [Float(count), first, last, perUnit] }
}

extension LocalContrastModule: GPUModule {
    /// The same filter as `process`.
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard detail != 0, frame.width > 1, frame.height > 1 else { return }
        let levels = Self.filter.levels(longEdge: Self.longEdge(width: frame.width, height: frame.height, context: context))
        let lum = RGBSpace.rec2020.luminance, params = Self.filter.gpuParams + [1 + Self.detailGain * detail, Self.sigma]
        let before = try frame.scratch("lap.guide0", floatsPerPixel: 1)
        try frame.run(.lcLightness, [frame.image, before], [lum.x, lum.y, lum.z])
        let after = try frame.apply(Self.filter, to: before, levels: levels, remapDown: { planes, size in
            try frame.run(.lcRemapDown, [before, planes], [Float(frame.width), Float(frame.height)] + params, width: size.0, height: size.1)
        }, details: { planes, size, result in
            try frame.run(.lcDetails, [before, planes, result], [Float(size.0), Float(size.1)] + params)
        })
        guard let after else { return }
        try frame.run(.lcApply, [frame.image, before, after])
    }
}

extension HighlightsShadowsModule: GPUModule {
    /// The same filter as `process`.
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard !isNeutral, frame.width > 1, frame.height > 1 else { return }
        let filter = Self.filter, levels = filter.levels(longEdge: Self.longEdge(width: frame.width, height: frame.height, context: context))
        let lum = RGBSpace.rec2020.luminance, curve = curve
        let table = try frame.table(curve.table), before = try frame.scratch("lap.guide0", floatsPerPixel: 1)
        try frame.run(.hsBrightness, [frame.image, before], [lum.x, lum.y, lum.z, Self.middleGray, Self.darkest])
        let references = (0..<filter.count).flatMap { i -> [Float] in
            let r = Remap(curve, around: filter.reference(i))
            return [r.reference, r.kept, r.center, r.above, r.below]
        }
        let params = filter.gpuParams + [Curve.end, Curve.perEV] + [0, 0, 0, 0, 0] + references
        let after = try frame.apply(filter, to: before, levels: levels, averages: true, remapDown: { planes, size in
            try frame.run(.hsRemapDown, [before, planes, table], [Float(frame.width), Float(frame.height)] + params, width: size.0, height: size.1)
        }, details: { planes, size, result in
            try frame.run(.hsDetails, [before, planes, result, table], [Float(size.0), Float(size.1)] + params)
        })
        guard let after else { return }
        try frame.run(.hsApply, [frame.image, before, after])
    }
}

extension SharpenModule: GPUModule {
    /// The same unsharp mask as `process` (see Kernels.slang).
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        let sigma = sigma(scale: context.scale)
        guard amount != 0, sigma >= 0.05, frame.width > 1, frame.height > 1 else { return }
        let n = frame.width * frame.height
        let l = try frame.scratch("sharpen.l", floats: n)
        let tmp = try frame.scratch("sharpen.t", floats: n)
        let blurred = try frame.scratch("sharpen.b", floats: n)
        let lum = RGBSpace.rec2020.luminance
        let r = Float(Self.kernelRadius(sigma: sigma))
        try frame.run(.lcLightness, [frame.image, l], [lum.x, lum.y, lum.z])
        try frame.run(.gaussH, [l, tmp], [r, sigma])
        try frame.run(.gaussV, [tmp, blurred], [r, sigma])
        try frame.run(.sharpenApply, [frame.image, l, blurred], [amount, threshold / 100])
    }
}

extension DenoiseModule: GPUModule {
    /// The same wavelet shrinkage as `process`, colour over `brightness` (see
    /// Kernels.slang). The noise comes from the context: the decoder's, or measured by the
    /// renderer on the CPU when there's none (measuring here would need the image back from
    /// the GPU).
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard isActive, frame.width > 1, frame.height > 1 else { return }
        guard let measured = context.noise else {
            throw GPUError("denoise needs the noise measured before the GPU runs it (RenderContext.noise)")
        }
        let scale = context.pixelScale ?? context.scale, noise = measured.at(scale: scale), floor = Self.brightnessFloor(noise)
        let total = Self.brightnessNoise(noise)
        let brightness = [floor, total.a, total.b, Self.trusted.lowerBound, Self.trusted.upperBound]
        var c = try frame.scratch("dn.c0", floatsPerPixel: 4)
        var next = try frame.scratch("dn.c1", floatsPerPixel: 4)
        let tmp = try frame.spare()
        let acc = try frame.scratch("dn.acc", floatsPerPixel: 4)
        func levels(_ k: (Int) -> SIMD3<Float>) throws {
            for j in 0..<Self.levels {
                let step = Float(1 << j)
                try frame.run(.dnAtrousH, [c, tmp], [step])
                try frame.run(.dnAtrousV, [tmp, next], [step])
                let a = noise.a[j], b = noise.b[j], k = k(j)
                try frame.run(.dnShrink, [c, next, acc], [a.x, a.y, a.z, b.x, b.y, b.z, k.x, k.y, k.z] + brightness + [Self.darkBoost])
                swap(&c, &next)
            }
        }
        try frame.run(.dnForward, [frame.image, c, acc])
        try levels { _ in SIMD3(Self.brightnessK, 0, 0) }
        try frame.run(.dnRelative, [frame.image, c, acc],
                      brightness)
        try levels { thresholds(level: $0, scale: scale) }
        try frame.run(.dnFinish, [frame.image, c, acc])
    }
}

extension ColorEqualizerModule: GPUModule {
    /// The same per-pixel Oklab adjustment as `process`, reading the same curves (see
    /// Kernels.slang).
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard !isNeutral else { return }
        let buffer = try frame.table(lut())
        func m(_ x: Mat3) -> [Float] { [x.r0.x, x.r0.y, x.r0.z, x.r1.x, x.r1.y, x.r1.z, x.r2.x, x.r2.y, x.r2.z] }
        let p: [Float] = [Float(Self.lutSize), Float(Self.lutPerDegree), threshold]
            + m(Self.toLMS) + m(Self.fromLMS) + m(Oklab.m2) + m(Oklab.m2Inv)
            + [RGBSpace.rec2020.luminance.x, RGBSpace.rec2020.luminance.y, RGBSpace.rec2020.luminance.z]
        try frame.run(.ceqApply, [frame.image, buffer], p)
    }
}
