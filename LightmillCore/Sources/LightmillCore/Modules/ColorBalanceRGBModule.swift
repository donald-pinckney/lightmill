import Foundation

/// Color balance: 4-way colour grading (shadows, midtones, highlights, global), plus
/// chroma, vibrance, saturation, brilliance and contrast. Binary compatible with
/// darktable's `colorbalancergb` v5 (and reads v1–v4, which are prefixes of it).
///
/// Lightmill's colour model is its own: hue and chroma in Oklab, tonal ranges from smooth
/// weights over perceptual lightness, and the 4 ways as lift / power / gain / offset in
/// linear RGB. It aims for the same feel as darktable's module, not the same numbers.
public struct ColorBalanceRGBModule: EditModule {
    public static let operation = "colorbalancergb"
    public static let version: Int32 = 5
    public static let displayName = localized("Color Grading", comment: "A module (editing tool)")

    /// One wheel: luminance shift, chroma (strength of the tint) and hue in degrees.
    public struct Wheel: Equatable, Sendable {
        public var luminance: Float = 0
        public var chroma: Float = 0
        public var hue: Float = 0
        public init(luminance: Float = 0, chroma: Float = 0, hue: Float = 0) {
            self.luminance = luminance; self.chroma = chroma; self.hue = hue
        }
    }

    /// Values for each tonal range.
    public struct Ranges: Equatable, Sendable {
        public var global: Float = 0, shadows: Float = 0, midtones: Float = 0, highlights: Float = 0
        public init(global: Float = 0, shadows: Float = 0, midtones: Float = 0, highlights: Float = 0) {
            self.global = global; self.shadows = shadows; self.midtones = midtones; self.highlights = highlights
        }
        var isNeutral: Bool { global == 0 && shadows == 0 && midtones == 0 && highlights == 0 }
    }

    public var shadows = Wheel()     // lift
    public var midtones = Wheel()    // power
    public var highlights = Wheel()  // gain
    public var global = Wheel()      // offset
    public var shadowsWeight: Float = 1
    public var whiteFulcrum: Float = 0
    public var highlightsWeight: Float = 1
    public var chroma = Ranges()
    public var saturation = Ranges()
    public var hueAngle: Float = 0
    public var brilliance = Ranges()
    public var maskGreyFulcrum: Float = 0.1845
    public var vibrance: Float = 0
    public var greyFulcrum: Float = 0.1845
    public var contrast: Float = 0
    public var saturationFormula: Int32 = 1

    public init() {}

    public init(darktable blob: Data, version: Int32) throws {
        guard (1...Self.version).contains(version) else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        func wheel() throws -> Wheel { Wheel(luminance: try r.f32(), chroma: try r.f32(), hue: try r.f32()) }
        shadows = try wheel(); midtones = try wheel(); highlights = try wheel(); global = try wheel()
        shadowsWeight = try r.f32(); whiteFulcrum = try r.f32(); highlightsWeight = try r.f32()
        // darktable's field order: shadows, highlights, global, midtones for chroma;
        // global, highlights, midtones, shadows for saturation.
        chroma.shadows = try r.f32(); chroma.highlights = try r.f32(); chroma.global = try r.f32(); chroma.midtones = try r.f32()
        saturation.global = try r.f32(); saturation.highlights = try r.f32(); saturation.midtones = try r.f32(); saturation.shadows = try r.f32()
        hueAngle = try r.f32()
        // Fields added in v2–v5 are appended, so older blobs just stop early.
        brilliance.global = r.f32(orDefault: 0); brilliance.highlights = r.f32(orDefault: 0)
        brilliance.midtones = r.f32(orDefault: 0); brilliance.shadows = r.f32(orDefault: 0)
        maskGreyFulcrum = r.f32(orDefault: 0.1845)
        vibrance = r.f32(orDefault: 0); greyFulcrum = r.f32(orDefault: 0.1845); contrast = r.f32(orDefault: 0)
        saturationFormula = r.i32(orDefault: version < 5 ? 0 : 1)
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        for wh in [shadows, midtones, highlights, global] { w.f32(wh.luminance); w.f32(wh.chroma); w.f32(wh.hue) }
        w.f32(shadowsWeight); w.f32(whiteFulcrum); w.f32(highlightsWeight)
        w.f32(chroma.shadows); w.f32(chroma.highlights); w.f32(chroma.global); w.f32(chroma.midtones)
        w.f32(saturation.global); w.f32(saturation.highlights); w.f32(saturation.midtones); w.f32(saturation.shadows)
        w.f32(hueAngle)
        w.f32(brilliance.global); w.f32(brilliance.highlights); w.f32(brilliance.midtones); w.f32(brilliance.shadows)
        w.f32(maskGreyFulcrum); w.f32(vibrance); w.f32(greyFulcrum); w.f32(contrast); w.i32(saturationFormula)
        return w.data
    }

    // MARK: - Processing

    /// Tonal weights (shadows, midtones, highlights) for a luminance, summing to 1.
    func weights(luminance y: Float, white: Float) -> SIMD3<Float> {
        // Perceptual lightness relative to white, so the ranges split where they look even.
        let u = clamp(powf(max(y, 0) / white, 1 / 2.4), 0, 1)
        let s = powf(1 - u, 2 * max(shadowsWeight, 0.01))
        let h = powf(u, 2 * max(highlightsWeight, 0.01))
        let m = max(0, 1 - s - h)
        return SIMD3(s, m, h)
    }

    /// A zero-luminance RGB direction for a hue, scaled by chroma.
    public static func tint(_ wheel: Wheel, toRGB: Mat3) -> SIMD3<Float> {
        guard wheel.chroma != 0 else { return .zero }
        let angle = wheel.hue * .pi / 180
        // A unit-ish Oklab chroma offset around middle grey, converted to RGB.
        let grey = Oklab.fromXYZ(RGBSpace.rec2020.toXYZ * SIMD3(repeating: 0.1845))
        let shifted = SIMD3(grey.x, grey.y + 0.1 * cosf(angle), grey.z + 0.1 * sinf(angle))
        var rgb = toRGB * Oklab.toXYZ(shifted)
        let lum = RGBSpace.rec2020.luminance
        rgb -= SIMD3(repeating: (lum * rgb).sum())  // remove the luminance change
        let len = sqrtf((rgb * rgb).sum())
        return len > 0 ? rgb / len * wheel.chroma : .zero
    }

    public var isNeutral: Bool { self == ColorBalanceRGBModule() || self == Self.neutralIgnoringFulcrums(self) }

    static func neutralIgnoringFulcrums(_ m: ColorBalanceRGBModule) -> ColorBalanceRGBModule {
        var n = ColorBalanceRGBModule()
        n.shadowsWeight = m.shadowsWeight; n.highlightsWeight = m.highlightsWeight
        n.whiteFulcrum = m.whiteFulcrum; n.maskGreyFulcrum = m.maskGreyFulcrum
        n.greyFulcrum = m.greyFulcrum; n.saturationFormula = m.saturationFormula
        return n
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        guard !isNeutral else { return }
        let space = RGBSpace.rec2020
        let toXYZ = space.toXYZ, fromXYZ = space.fromXYZ, lumW = space.luminance
        let white = exp2f(whiteFulcrum)
        let tLift = Self.tint(shadows, toRGB: fromXYZ), tPower = Self.tint(midtones, toRGB: fromXYZ)
        let tGain = Self.tint(highlights, toRGB: fromXYZ), tOffset = Self.tint(global, toRGB: fromXYZ)
        let hueRot = hueAngle * .pi / 180
        let (cosH, sinH) = (cosf(hueRot), sinf(hueRot))
        let grey = max(greyFulcrum, 0.01)
        let needsLab = hueAngle != 0 || !chroma.isNeutral || !saturation.isNeutral || vibrance != 0

        image.mapRGB { input in
            var rgb = input
            let y0 = (lumW * rgb).sum()
            let w = weights(luminance: y0, white: white)

            // Brilliance: luminance by range, colour ratios unchanged.
            if !brilliance.isNeutral {
                let b = 1 + brilliance.global + (SIMD3(brilliance.shadows, brilliance.midtones, brilliance.highlights) * w).sum()
                rgb *= max(b, 0)
            }

            // 4 ways. Offset and lift add light; gain multiplies; power bends midtones.
            rgb += 0.0185 * (SIMD3(repeating: global.luminance) + tOffset)
            rgb += 0.1845 * w.x * (SIMD3(repeating: shadows.luminance) + tLift)
            rgb *= SIMD3(repeating: 1) + w.z * (SIMD3(repeating: highlights.luminance) + tGain)
            if midtones.luminance != 0 || midtones.chroma != 0 {
                let gamma = SIMD3(repeating: 1) + midtones.luminance + tPower
                for c in 0..<3 where rgb[c] > 0 {
                    rgb[c] = white * powf(rgb[c] / white, 1 / max(gamma[c], 0.05))
                }
            }

            // Contrast around the grey fulcrum, on luminance.
            if contrast != 0 {
                let y = (lumW * rgb).sum()
                if y > 1e-6 { rgb *= grey * powf(y / grey, 1 + contrast) / y }
            }

            guard needsLab else { return rgb }
            var lab = Oklab.fromXYZ(toXYZ * rgb)
            var a = lab.y, b = lab.z
            if hueAngle != 0 { (a, b) = (a * cosH - b * sinH, a * sinH + b * cosH) }
            var c = sqrtf(a * a + b * b)
            if c > 1e-6 {
                var gainC = 1 + chroma.global + (SIMD3(chroma.shadows, chroma.midtones, chroma.highlights) * w).sum()
                // Vibrance favours muted colours.
                gainC *= 1 + vibrance * max(0, 1 - c / 0.2)
                // Saturation: chroma and lightness move together, so more saturated
                // colours also get denser, like film.
                let sat = saturation.global + (SIMD3(saturation.shadows, saturation.midtones, saturation.highlights) * w).sum()
                gainC *= 1 + sat
                lab.x *= max(0.2, 1 - 0.5 * sat * c / (c + 0.05))
                let newC = max(c * gainC, 0)
                a *= newC / c; b *= newC / c; c = newC
            }
            lab.y = a; lab.z = b
            return fromXYZ * Oklab.toXYZ(lab)
        }
    }
}
