import Foundation

/// Color balance: 4-way colour grading (shadows, midtones, highlights, global), plus
/// chroma, vibrance, saturation, brilliance and contrast.
///
/// Lightmill's colour model is its own: hue and chroma in Oklab, tonal ranges from smooth
/// weights over perceptual lightness, and the 4 ways as lift / power / gain / offset in
/// linear RGB. It aims for the same feel as darktable's module, not the same numbers.
///
/// A pixel can be below black, in one channel or all: noise around black, a raised black level, or
/// a color outside of Rec.2020. That isn't light, and Oklab and powers only mean something for
/// light. Near 0 they're so steep that the smallest difference gives another color. So they work
/// on the pixel's light, its channels above 0, and what's below is added again.
public struct ColorBalanceRGBModule: Tool {
    public static let displayName = localized("Color Grading", comment: "A module (editing tool)")

    /// One wheel: luminance shift, chroma (strength of the tint) and hue in degrees.
    public struct Wheel: Hashable, Sendable {
        public var luminance: Float = 0
        public var chroma: Float = 0
        public var hue: Float = 0
        public init(luminance: Float = 0, chroma: Float = 0, hue: Float = 0) {
            self.luminance = luminance; self.chroma = chroma; self.hue = hue
        }
    }

    /// Values for each tonal range.
    public struct Ranges: Hashable, Sendable {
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

    public static let tool = ToolID.colorGrading
    /// What's for the whole picture has no range's name, except its wheel: "global".
    ///
    /// Not stored, as Lightmill's color model doesn't use them: the mask's gray fulcrum and
    /// the saturation formula.
    public static let format: [ToolSetting<Self>] = [
        .number("chroma", \.chroma.global),
        .number("saturation", \.saturation.global),
        .number("vibrance", \.vibrance),
        .number("brilliance", \.brilliance.global),
        .number("contrast", \.contrast),
        .number("contrast_pivot", \.greyFulcrum),
        .number("hue_shift", \.hueAngle),
        .number("white_level", \.whiteFulcrum),
        .number("shadows.falloff", \.shadowsWeight),
        .number("highlights.falloff", \.highlightsWeight),
    ] + wheel("global", \.global)
      + wheel("shadows", \.shadows) + range("shadows", \.shadows)
      + wheel("midtones", \.midtones) + range("midtones", \.midtones)
      + wheel("highlights", \.highlights) + range("highlights", \.highlights)

    private static func wheel(_ name: String, _ key: WritableKeyPath<Self, Wheel>) -> [ToolSetting<Self>] {
        [.number(name + ".hue", key.appending(path: \.hue)),
         .number(name + ".strength", key.appending(path: \.chroma)),
         .number(name + ".brightness", key.appending(path: \.luminance))]
    }

    private static func range(_ name: String, _ key: WritableKeyPath<Ranges, Float>) -> [ToolSetting<Self>] {
        [.number(name + ".chroma", (\Self.chroma).appending(path: key)),
         .number(name + ".saturation", (\Self.saturation).appending(path: key)),
         .number(name + ".brilliance", (\Self.brilliance).appending(path: key))]
    }

    // MARK: - Processing

    /// Below this, 9.6 EV under middle gray, the weights go straight to black's: the root they're
    /// made from is endlessly steep there.
    static let nearBlack: Float = 1 / 4096
    /// The most that a power brightens (5 EV), for the same reason.
    static let mostGain: Float = 32

    /// How much brighter a power makes `x`: x^gamma / x.
    static func gain(_ x: Float, gamma: Float) -> Float { min(powf(max(x, 1e-6), gamma - 1), mostGain) }

    /// Tonal weights (shadows, midtones, highlights) for a luminance, summing to 1.
    func weights(luminance y: Float, white: Float) -> SIMD3<Float> {
        let y = y / white
        if y < Self.nearBlack {
            let black = SIMD3<Float>(1, 0, 0)
            return black + (weights(Self.nearBlack) - black) * (y / Self.nearBlack)
        }
        return weights(y)
    }

    private func weights(_ y: Float) -> SIMD3<Float> {
        // Perceptual lightness relative to white, so the ranges split where they look even.
        let u = clamp(powf(y, 1 / 2.4), 0, 1)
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
            let w = weights(luminance: (lumW * rgb.replacing(with: 0, where: rgb .< 0)).sum(), white: white)

            // Brilliance: luminance by range, colour ratios unchanged.
            if !brilliance.isNeutral {
                let b = 1 + brilliance.global + (SIMD3(brilliance.shadows, brilliance.midtones, brilliance.highlights) * w).sum()
                rgb *= max(b, 0)
            }

            // 4 ways. Offset and lift add light; gain multiplies; power bends midtones.
            rgb += 0.0185 * (SIMD3(repeating: global.luminance) + tOffset)
            rgb += 0.1845 * w.x * (SIMD3(repeating: shadows.luminance) + tLift)
            rgb *= SIMD3(repeating: 1) + w.z * (SIMD3(repeating: highlights.luminance) + tGain)

            // The rest is for light alone.
            var below = rgb.replacing(with: 0, where: rgb .> 0)
            rgb -= below
            if midtones.luminance != 0 || midtones.chroma != 0 {
                let gamma = SIMD3(repeating: 1) + midtones.luminance + tPower
                for c in 0..<3 { rgb[c] *= Self.gain(rgb[c] / white, gamma: 1 / max(gamma[c], 0.05)) }
            }

            // Contrast around the grey fulcrum, on luminance.
            if contrast != 0 { rgb *= Self.gain((lumW * rgb).sum() / grey, gamma: 1 + contrast) }

            guard needsLab else { return rgb + below }
            var lab = Oklab.fromXYZ(toXYZ * rgb)
            var a = lab.y, b = lab.z
            if hueAngle != 0 { (a, b) = (a * cosH - b * sinH, a * sinH + b * cosH) }
            let c = sqrtf(a * a + b * b)
            var gainC = 1 + chroma.global + (SIMD3(chroma.shadows, chroma.midtones, chroma.highlights) * w).sum()
            // Vibrance favours muted colours.
            gainC *= 1 + vibrance * max(0, 1 - c / 0.2)
            // Saturation: chroma and lightness move together, so more saturated
            // colours also get denser, like film.
            let sat = saturation.global + (SIMD3(saturation.shadows, saturation.midtones, saturation.highlights) * w).sum()
            gainC = max(gainC * (1 + sat), 0)
            lab.x *= max(0.2, 1 - 0.5 * sat * c / (c + 0.05))
            lab.y = a * gainC; lab.z = b * gainC
            // What's below black loses its color as the light does, so that no color at all is gray.
            let gray = SIMD3(repeating: (lumW * below).sum())
            below = gray + (below - gray) * min(gainC, 1)
            return fromXYZ * Oklab.toXYZ(lab) + below
        }
    }
}
