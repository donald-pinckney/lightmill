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
            for _ in 0..<max(1, Int(iterations)) {
                try frame.run(.boxH, [pair, tmp], [radius])
                try frame.run(.boxV, [tmp, pair], [radius])
                try frame.run(.teqAB, [pair], [guidedFilterEpsilon])
                try frame.run(.boxH, [pair, tmp], [radius])
                try frame.run(.boxV, [tmp, pair], [radius])
                try frame.run(.teqRefine, [mask, pair])
            }
        }
        try frame.run(.teqApply, [frame.image, mask], [max(smoothing, 0.1)] + curveWeights())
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
    /// `LocalLaplacian.apply`, a pyramid level per buffer (see Kernels.slang): the input is
    /// `guide`, and its result is in the buffer that's returned.
    ///
    /// - Parameters:
    ///   - averages: queues what makes the picture whose averages are the coarsest level. The
    ///     input itself if nil.
    ///   - remap: queues what remaps the input around a reference value into a buffer.
    func apply(_ filter: LocalLaplacian, to guide: GPUBuffer, levels: Int, averages: ((GPUBuffer) throws -> Void)? = nil,
               remap: (_ reference: Float, _ result: GPUBuffer) throws -> Void) throws -> GPUBuffer {
        var sizes = [(width, height)]
        while sizes.count < levels { let (a, b) = sizes[sizes.count - 1]; sizes.append(((a + 1) / 2, (b + 1) / 2)) }
        func buffers(_ name: String, _ levels: Range<Int>) throws -> [GPUBuffer] {
            try levels.map { try scratch("lap.\(name)\($0)", floats: sizes[$0].0 * sizes[$0].1) }
        }
        /// Fills the levels after the first.
        func gaussian(_ pyramid: [GPUBuffer]) throws {
            for l in 1..<levels {
                try run(.pyrDown, [pyramid[l - 1], pyramid[l]], [Float(sizes[l - 1].0), Float(sizes[l - 1].1)], width: sizes[l].0, height: sizes[l].1)
            }
        }
        let guide = [guide] + (try buffers("guide", 1..<levels))
        try gaussian(guide)
        // For each reference: remap, its pyramid, and its Laplacian coefficients where the
        // guide is near that value.
        let remapped = try buffers("remapped", 0..<levels), output = try buffers("output", 0..<(levels - 1))
        for s in 0..<filter.count {
            try remap(filter.reference(s), remapped[0])
            try gaussian(remapped)
            for l in 0..<(levels - 1) {
                try run(.lapAccumulate, [guide[l], remapped[l], remapped[l + 1], output[l]],
                        [Float(sizes[l + 1].0), Float(sizes[l + 1].1), Float(s), filter.first, filter.last, filter.perUnit],
                        width: sizes[l].0, height: sizes[l].1)
            }
        }
        var coarse = guide[levels - 1]
        if let averages {
            try averages(remapped[0])
            try gaussian(remapped)
            coarse = remapped[levels - 1]
        }
        // Collapse, from the coarsest level.
        for l in stride(from: levels - 2, through: 0, by: -1) {
            try run(.pyrUp, [coarse, output[l], output[l]], [Float(sizes[l + 1].0), Float(sizes[l + 1].1)], width: sizes[l].0, height: sizes[l].1)
            coarse = output[l]
        }
        return coarse
    }
}

extension LocalContrastModule: GPUModule {
    /// The same filter as `process`.
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard detail != 0, frame.width > 1, frame.height > 1 else { return }
        let levels = Self.filter.levels(longEdge: Self.longEdge(width: frame.width, height: frame.height, context: context))
        let lum = RGBSpace.rec2020.luminance, gain = 1 + Self.detailGain * detail
        let before = try frame.scratch("lap.guide0", floatsPerPixel: 1)
        try frame.run(.lcLightness, [frame.image, before], [lum.x, lum.y, lum.z])
        let after = try frame.apply(Self.filter, to: before, levels: levels) { reference, result in
            try frame.run(.lcRemap, [before, result], [reference, gain, Self.sigma])
        }
        try frame.run(.lcApply, [frame.image, before, after])
    }
}

extension HighlightsShadowsModule: GPUModule {
    /// The same filter as `process`.
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        guard !isNeutral, frame.width > 1, frame.height > 1 else { return }
        let levels = Self.filter.levels(longEdge: Self.longEdge(width: frame.width, height: frame.height, context: context))
        let lum = RGBSpace.rec2020.luminance, curve = curve
        let table = try frame.table(curve.table), before = try frame.scratch("lap.guide0", floatsPerPixel: 1)
        try frame.run(.hsBrightness, [frame.image, before], [lum.x, lum.y, lum.z, Self.middleGray, Self.darkest])
        func remap(_ reference: Float, _ kept: Float, _ center: Float, _ above: Float, _ below: Float, _ result: GPUBuffer) throws {
            try frame.run(.hsRemap, [before, result, table], [reference, kept, center, above, below, Curve.end, Curve.perEV])
        }
        let after = try frame.apply(Self.filter, to: before, levels: levels, averages: { try remap(0, 0, 0, 0, 0, $0) }) {
            let r = Remap(curve, around: $0)
            try remap(r.reference, r.kept, r.center, r.above, r.below, $1)
        }
        try frame.run(.hsApply, [frame.image, before, after])
    }
}

extension SharpenModule: GPUModule {
    /// The same unsharp mask as `process` (see Kernels.slang).
    public func encode(on frame: GPUFrame, context: RenderContext) throws {
        let sigma = radius * max(context.scale, 1e-3)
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
        let noise = measured.at(scale: context.scale), floor = Self.brightnessFloor(noise)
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
        try levels { thresholds(level: $0, scale: context.scale) }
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
        try frame.run(.ceqApply, [frame.image, buffer], p)
    }
}
