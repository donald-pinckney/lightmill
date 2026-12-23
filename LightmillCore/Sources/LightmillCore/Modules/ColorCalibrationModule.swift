import Foundation

/// Color calibration: white balance by chromatic adaptation (the scene illuminant is
/// mapped to neutral), followed by an RGB channel mixer.
///
/// Lightmill's raw decoder delivers "camera reference" data (D65 renders neutral), which is
/// the modern darktable workflow, so this module is where white balance happens.
public struct ColorCalibrationModule: Tool {
    public static let displayName = localized("White Balance & Color", comment: "A module (editing tool)")

    public enum Illuminant: Int32, Sendable, CaseIterable {
        case pipeline = 0, a = 1, daylight = 2, e = 3, fluorescent = 4, led = 5, blackBody = 6, custom = 7
        case detectSurfaces = 8, detectEdges = 9, asShot = 10, fromWhiteBalance = 11
    }

    public enum Adaptation: Int32, Sendable {
        case linearBradford = 0, cat16 = 1, fullBradford = 2, xyz = 3, none = 4
    }

    public var red: [Float] = [1, 0, 0, 0]
    public var green: [Float] = [0, 1, 0, 0]
    public var blue: [Float] = [0, 0, 1, 0]
    public var saturation: [Float] = [0, 0, 0, 0]
    public var lightness: [Float] = [0, 0, 0, 0]
    public var grey: [Float] = [0, 0, 0, 0]
    public var normalizeR = false, normalizeG = false, normalizeB = false
    public var normalizeSaturation = false, normalizeLightness = false, normalizeGrey = true
    public var illuminant: Int32 = Illuminant.daylight.rawValue
    public var fluorescentType: Int32 = 2
    public var ledType: Int32 = 4
    public var adaptation: Int32 = Adaptation.cat16.rawValue
    /// Illuminant chromaticity (CIE 1931 xy), used for custom and detected illuminants.
    public var x: Float = 0.333
    public var y: Float = 0.333
    /// Illuminant temperature in kelvin, for daylight and black-body illuminants.
    public var temperature: Float = 5003
    public var gamut: Float = 1
    public var clip = true
    public var algorithmVersion: Int32 = 2
    public var checkerBoxSet = false
    public var checkerBox: [Float] = Array(repeating: 0, count: 8)

    public init() {}

    public static let tool = ToolID.colorCalibration
    /// The light is stored as it's chosen, in darktable's frame (see `matrix`): the
    /// temperature and tint people set are worked out from it (`whiteBalance`), and
    /// `light.kelvin` isn't the same number as theirs.
    ///
    /// Not stored: the colorfulness and brightness mixes, the gamut settings and the color
    /// checker, which Lightmill doesn't use. Lights darktable measured or chose from a list
    /// (fluorescent, LED, detected) are the custom light they came to.
    public static let format: [ToolSetting<Self>] = [
        .choice("light.kind", \.illuminant,
                [("as_shot", Illuminant.asShot.rawValue), ("as_shot", Illuminant.fromWhiteBalance.rawValue),
                 ("custom", Illuminant.custom.rawValue), ("custom", Illuminant.fluorescent.rawValue),
                 ("custom", Illuminant.led.rawValue), ("custom", Illuminant.detectSurfaces.rawValue),
                 ("custom", Illuminant.detectEdges.rawValue),
                 ("daylight", Illuminant.daylight.rawValue), ("black_body", Illuminant.blackBody.rawValue),
                 ("incandescent", Illuminant.a.rawValue), ("equal_energy", Illuminant.e.rawValue),
                 ("none", Illuminant.pipeline.rawValue)],
                other: "none"),
        .number("light.kelvin", \.temperature),
        .number("light.x", \.x),
        .number("light.y", \.y),
        .choice("adaptation", \.adaptation,
                [("cat16", Adaptation.cat16.rawValue), ("bradford", Adaptation.linearBradford.rawValue),
                 ("bradford", Adaptation.fullBradford.rawValue), ("xyz", Adaptation.xyz.rawValue),
                 ("none", Adaptation.none.rawValue)],
                other: "none"),
    ] + mix("red", \.red, \.normalizeR) + mix("green", \.green, \.normalizeG) + mix("blue", \.blue, \.normalizeB)
      + mix("gray", \.grey, \.normalizeGrey)

    /// How much of the photo's red, green and blue goes into one channel.
    private static func mix(_ channel: String, _ row: WritableKeyPath<Self, [Float]>, _ normalize: WritableKeyPath<Self, Bool>) -> [ToolSetting<Self>] {
        [.number("mix.\(channel).red", row.appending(path: \.[0])),
         .number("mix.\(channel).green", row.appending(path: \.[1])),
         .number("mix.\(channel).blue", row.appending(path: \.[2])),
         .flag("mix.\(channel).normalize", normalize)]
    }

    /// A white-balance-only setup for a daylight illuminant at `kelvin`.
    public static func whiteBalance(kelvin: Float) -> ColorCalibrationModule {
        var m = ColorCalibrationModule()
        m.illuminant = Illuminant.daylight.rawValue
        m.temperature = kelvin
        let xy = Chromaticity.daylight(kelvin: Double(kelvin))
        m.x = Float(xy.x); m.y = Float(xy.y)
        return m
    }

    public var unsupportedFeatures: [String] {
        var f: [String] = []
        if saturation.prefix(3).contains(where: { $0 != 0 }) || lightness.prefix(3).contains(where: { $0 != 0 }) {
            f.append("colorfulness and brightness tabs")
        }
        return f
    }

    /// The scene illuminant as CIE xy in darktable's frame (see `matrix`), or nil when no
    /// adaptation applies.
    public func illuminantXY(context: RenderContext) -> SIMD2<Double>? {
        let stored = SIMD2(Double(x), Double(y))
        switch Illuminant(rawValue: illuminant) {
        case .pipeline, .none: return nil
        case .a: return SIMD2(0.44757, 0.40745)
        case .daylight:
            // Below 4000 K, where the CIE daylight locus isn't defined, darktable follows
            // the black-body locus (measured: its D 2800 renders exactly as its black body
            // 2800).
            return temperature < 4000 ? Chromaticity.planckian(kelvin: Double(temperature))
                                      : Chromaticity.daylight(kelvin: Double(temperature))
        case .blackBody: return Chromaticity.planckian(kelvin: Double(temperature))
        case .e: return SIMD2(1.0 / 3, 1.0 / 3)
        case .asShot, .fromWhiteBalance:
            // The decoder measures the as-shot illuminant physically; in darktable's frame
            // a light reads as it would after the D65 → D50 shift its input conversion does.
            // A raw whose camera balance the decoder can't read (an old PowerShot G5 CRW)
            // develops as daylight, its decode's own reference, as LibRaw develops it; the
            // stored illuminant of a new edit is a placeholder (equal energy), which turned
            // that G5's grey sky beige (#20).
            return Self.darktableFrame(context.asShotIlluminant ?? RGBSpace.d65)
        case .fluorescent, .led, .custom, .detectSurfaces, .detectEdges: return stored
        }
    }

    /// The light this module corrects for, as people set it: its real temperature and tint,
    /// whichever way it's stored. Where the module changes nothing (no adaptation, or
    /// darktable's "same as pipeline"), that's D65, which a photo's decode takes as white.
    public func whiteBalance(context: RenderContext) -> WhiteBalance {
        guard adaptation != Adaptation.none.rawValue, let stored = illuminantXY(context: context), stored.y > 0 else {
            return WhiteBalance(xy: RGBSpace.d65)
        }
        switch Illuminant(rawValue: illuminant) {
        case .asShot, .fromWhiteBalance: return WhiteBalance(xy: context.asShotIlluminant ?? RGBSpace.d65)
        default: return WhiteBalance(xy: Self.physical(stored))
        }
    }

    /// Corrects for a light by its temperature and tint. It's stored as x/y in darktable's
    /// frame, its "custom" illuminant: darktable's daylight and black body temperatures
    /// have no tint, and mean other lights than their kelvins say (see `matrix`).
    public mutating func setWhiteBalance(_ light: WhiteBalance) {
        let stored = Self.shifted(light.xy, backwards: false)
        x = Float(stored.x); y = Float(stored.y)
        illuminant = Illuminant.custom.rawValue
        // darktable's "none (bypass)" ignores the light.
        if adaptation == Adaptation.none.rawValue { adaptation = Adaptation.cat16.rawValue }
    }

    // MARK: In a mask

    public static var maskStart: Self { var m = Self(); m.illuminant = Illuminant.pipeline.rawValue; return m }

    /// How it changes a photo whose white is right already, as in a mask, after the photo's own
    /// White Balance: `warmth` in mired, which look like even steps, and `tint` as in
    /// `WhiteBalance`. More of either is warmer, and more magenta. It corrects for a light that's
    /// that much bluer and greener than D65. Setting both to 0 changes nothing, exactly.
    var shift: Shift {
        get {
            let light = whiteBalance(context: RenderContext()), white = Self.white
            return Shift(warmth: 1e6 / white.kelvin - 1e6 / light.kelvin, tint: light.tint - white.tint)
        }
        set {
            // Under what a stored light can tell apart.
            guard abs(newValue.warmth) > 0.01 || abs(newValue.tint) > 0.01 else { return illuminant = Illuminant.pipeline.rawValue }
            setWhiteBalance(WhiteBalance(kelvin: 1e6 / (1e6 / Self.white.kelvin - newValue.warmth), tint: Self.white.tint + newValue.tint))
        }
    }
    struct Shift { var warmth: Double, tint: Double }
    private static let white = WhiteBalance(xy: RGBSpace.d65)

    /// Corrects for whatever light the camera recorded, on any photo.
    public var isAsShot: Bool { illuminant == Illuminant.asShot.rawValue }

    static let bradford = Mat3(rows: [
        [0.8951, 0.2664, -0.1614],
        [-0.7502, 1.7135, 0.0367],
        [0.0389, -0.0685, 1.0296],
    ])

    /// The white of darktable's pipeline: the ICC connection space's D50.
    static let pipelineWhite = SIMD3<Float>(0.9642, 1, 0.8249)

    /// Bradford adaptation between two XYZ whites.
    static func bradfordAdaptation(from source: SIMD3<Float>, to target: SIMD3<Float>) -> Mat3 {
        bradford.inverse * Mat3.diagonal((bradford * target) / (bradford * source)) * bradford
    }

    /// Lightmill's working RGB (linear Rec.2020) to XYZ as darktable's pipeline sees it: the
    /// ICC convention, white at D50 (Rec.2020's D65 primaries, Bradford-adapted to D50).
    static let workingToPipelineXYZ: Mat3 =
        bradfordAdaptation(from: Chromaticity.xyToXYZ(RGBSpace.d65), to: pipelineWhite) * RGBSpace.rec2020.toXYZ

    /// A physical chromaticity as it reads in darktable's frame.
    static func darktableFrame(_ xy: SIMD2<Double>) -> SIMD2<Double> {
        let v = bradfordAdaptation(from: Chromaticity.xyToXYZ(RGBSpace.d65), to: pipelineWhite) * Chromaticity.xyToXYZ(xy)
        let sum = Double(v.x + v.y + v.z)
        return SIMD2(Double(v.x) / sum, Double(v.y) / sum)
    }

    /// The physical chromaticity of a light stored in darktable's frame: `darktableFrame`
    /// undone.
    static func physical(_ stored: SIMD2<Double>) -> SIMD2<Double> { shifted(stored, backwards: true) }

    /// `darktableFrame`, either way, in double precision: a temperature read back from
    /// what's stored should be the one that was set.
    static func shifted(_ xy: SIMD2<Double>, backwards: Bool) -> SIMD2<Double> {
        let v = SIMD3(xy.x / xy.y, 1, (1 - xy.x - xy.y) / xy.y)
        let a = SIMD3<Double>(toPipelineWhite.r0), b = SIMD3<Double>(toPipelineWhite.r1), c = SIMD3<Double>(toPipelineWhite.r2)
        var out: SIMD3<Double>
        if backwards {
            func cross(_ p: SIMD3<Double>, _ q: SIMD3<Double>) -> SIMD3<Double> {
                SIMD3(p.y * q.z - p.z * q.y, p.z * q.x - p.x * q.z, p.x * q.y - p.y * q.x)
            }
            out = cross(b, c) * v.x + cross(c, a) * v.y + cross(a, b) * v.z   // times the determinant, which cancels
        } else {
            out = SIMD3((a * v).sum(), (b * v).sum(), (c * v).sum())
        }
        out /= out.sum()
        return SIMD2(out.x, out.y)
    }

    static let toPipelineWhite = bradfordAdaptation(from: Chromaticity.xyToXYZ(RGBSpace.d65), to: pipelineWhite)

    /// The full RGB→RGB matrix this module applies (adaptation, then mixer), in the
    /// working space.
    ///
    /// The adaptation follows darktable's colour calibration: it works relative to the
    /// pipeline's D50 white, the ICC convention, mapping the scene illuminant to D50 in
    /// XYZ whose white is D50. Every illuminant in darktable's settings (a temperature,
    /// x/y, "as shot") means what it means in that frame, so a D50 illuminant changes
    /// nothing, as "same as pipeline (D50)" does. Measured against darktable 5.6 on real
    /// raws: adapting to D65 in a D65 frame instead turned a typical daylight edit ~35%
    /// bluer and ~20% less red.
    public func matrix(context: RenderContext) -> Mat3 {
        let toXYZ = Self.workingToPipelineXYZ
        var adapt = Mat3.identity
        if let xy = illuminantXY(context: context), let mode = Adaptation(rawValue: adaptation), mode != .none {
            let src = Chromaticity.xyToXYZ(xy), dst = Self.pipelineWhite
            let xyzAdapt: Mat3
            switch mode {
            case .cat16: xyzAdapt = Chromaticity.cat16Adaptation(from: src, to: dst)
            case .linearBradford, .fullBradford:
                let b = Self.bradford
                xyzAdapt = b.inverse * Mat3.diagonal((b * dst) / (b * src)) * b
            case .xyz: xyzAdapt = Mat3.diagonal(dst / src)
            case .none: xyzAdapt = .identity
            }
            adapt = toXYZ.inverse * xyzAdapt * toXYZ
        }
        func row(_ r: [Float], _ normalize: Bool) -> SIMD3<Float> {
            var v = SIMD3(r[0], r[1], r[2])
            if normalize, abs(v.sum()) > 1e-6 { v /= v.sum() }
            return v
        }
        let mixer = Mat3(row(red, normalizeR), row(green, normalizeG), row(blue, normalizeB))
        return mixer * adapt
    }

    /// Without color there's no light to correct for and nothing to mix.
    public func onGray() -> Self? { nil }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        let m = matrix(context: context)
        var g = SIMD3(grey[0], grey[1], grey[2])
        let mono = abs(g.sum()) > 1e-6
        if mono && normalizeGrey { g /= g.sum() }
        image.mapRGB { rgb in
            let out = m * rgb
            return mono ? SIMD3(repeating: (g * out).sum()) : out
        }
    }
}
