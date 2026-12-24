import Foundation

/// Where a control lives in the editor: the inspector's groups (the Mac's rail, the
/// phone's tabs).
public enum ToolGroup: String, CaseIterable, Sendable {
    case light = "Light", tone = "Tone", color = "Color", grade = "Grade", detail = "Detail", geometry = "Geometry"

    /// What the group is called, in the person's language (the raw value is an identifier).
    public var title: String {
        switch self {
        case .light: localized("Light", comment: "A group of editing tools")
        case .tone: localized("Tone", comment: "A group of editing tools")
        case .color: localized("Color", comment: "A group of editing tools")
        case .grade: localized("Grade", comment: "A group of editing tools")
        case .detail: localized("Detail", comment: "A group of editing tools")
        case .geometry: localized("Geometry", comment: "A group of editing tools")
        }
    }
}

/// How a control's value reads: the stored value shown as `(value − offset) × scale`, with
/// a number of decimals and a unit. Typing a value goes the other way, so "sat -20" means
/// −20 % even though Color Grading stores −0.2.
public struct ValueDisplay: Sendable, Equatable {
    public var scale: Float = 1
    public var offset: Float = 0
    public var decimals = 2
    public var unit = ""
    /// Show a + on positive values (adjustments around zero).
    public var signed = true

    public init(scale: Float = 1, offset: Float = 0, decimals: Int = 2, unit: String = "", signed: Bool = true) {
        self.scale = scale; self.offset = offset; self.decimals = decimals; self.unit = unit; self.signed = signed
    }

    public func shown(_ stored: Float) -> Float { (stored - offset) * scale }
    public func stored(_ shown: Float) -> Float { shown / scale + offset }

    /// The value as it reads, in the person's number format (a decimal comma where
    /// that's theirs).
    public func format(_ stored: Float) -> String {
        let v = shown(stored)
        let rounded = (v * powf(10, Float(decimals))).rounded() == 0
        var s = String(format: rounded ? "%.\(decimals)f" : "%\(signed ? "+" : "").\(decimals)f", locale: .current, rounded ? 0 : v)
        // "−0.00" and "+0.00" both read as zero.
        if rounded && signed { s = "±" + s }
        s = s.replacingOccurrences(of: "-", with: "−")
        return unit.isEmpty ? s : (unit == "%" || unit == "°" ? s + unit : s + " " + unit)
    }

    /// The value for a field to type in: `parse` reads it back as the same setting.
    public func typed(_ stored: Float, locale: Locale = .current) -> String {
        shown(stored).formatted(.number.precision(.fractionLength(0...3)).grouping(.never).locale(locale))
    }

    /// The stored value for what someone typed, or nil if it isn't a number. A comma or a
    /// point between thousands is one in the person's number format ("5,360" is 5360 in
    /// American English); any other is the decimal point, whichever they used.
    public func parse(_ text: String, locale: Locale = .current) -> Float? {
        var t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-")
        let group = locale.decimalSeparator == "," ? "." : ","
        if t.range(of: "^[+-]?[1-9][0-9]{0,2}([\(group)][0-9]{3})+(?![0-9\(group)])", options: .regularExpression) != nil {
            t = t.replacingOccurrences(of: group, with: "")
        }
        return Float(t.replacingOccurrences(of: ",", with: ".")).map(stored)
    }

    public static let ev = ValueDisplay(unit: "EV")
    public static let percent = ValueDisplay(scale: 100, decimals: 0, unit: "%")
    public static let plain = ValueDisplay(decimals: 2, signed: false)
    public static let degrees = ValueDisplay(decimals: 0, unit: "°")
}

/// One adjustable number in an edit: the vocabulary every way of editing shares. The
/// inspector's sliders, the command bar, keyboard adjusting, the Edited view, and later
/// agent tools and the node editor's inspectors all read and write controls, rather than
/// each wiring its own bindings to module settings.
public struct EditControl: Identifiable {
    /// Its tool and the setting it's of, by their stored names ("color_grading.saturation").
    public let id: String
    public let title: String
    /// Other names people type: "ev", "wb", "kelvin", "vib".
    public let aliases: [String]
    public let group: ToolGroup
    /// The tool it belongs to, and which node of it: the panel's, unless a second one gets
    /// sliders of its own.
    public let tool: ToolID
    public var node: NodeID
    public let moduleName: String
    public let range: ClosedRange<Float>
    /// The control's value when its module has default settings. Sliders, the Edited view
    /// and reset measure change from the photo's start instead, which on a raw differs
    /// (+0.7 EV, Tone Mapping's smooth look).
    public internal(set) var defaultValue: Float
    public let display: ValueDisplay
    /// A custom reading (Tone Mapping's skew in words); nil uses `display`.
    public let words: ((Float) -> String)?
    /// Only on raws (scene-referred edits): Denoise. A JPEG can have it from an edit pasted on it
    /// or darktable's, but its noise is only guessed at, so it isn't offered.
    public let rawOnly: Bool
    /// It only changes color, so it does nothing to a gray picture (`EditModule.onGray`).
    public internal(set) var needsColor = false
    /// It removes noise, which has to be known.
    var needsNoise: KeyPath<PictureType.Noise, Bool>?
    /// Its range is a circle (a wheel's hue): a step past one end comes in at the other.
    var wraps = false
    /// How far two values can be apart and still be the same setting (see `differs`).
    var tolerance: Float = 1e-6
    let read: (EditGraph, NodeID, RenderContext) -> Float
    let write: (inout EditGraph, NodeID, Float, RenderContext) -> Void
    /// Finishes `reset`, once the control has its starting value.
    var afterReset: (_ edit: inout EditGraph, _ start: EditGraph, NodeID, RenderContext) -> Void = { _, _, _, _ in }

    /// One keyboard step: a fiftieth of the range, in shown units rounded to something
    /// people would type (0.05 EV, 1 %, 100 K).
    public var step: Float {
        let shownSpan = abs(display.shown(range.upperBound) - display.shown(range.lowerBound))
        let raw = shownSpan / 80
        let nice: [Float] = [0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500]
        let shown = nice.first { $0 >= raw } ?? raw
        return shown / abs(display.scale)
    }

    /// The value a keyboard step of `delta` from `value` goes to.
    public func stepped(_ value: Float, by delta: Float) -> Float {
        let v = value + delta, low = range.lowerBound, span = range.upperBound - low
        guard wraps else { return min(max(v, low), range.upperBound) }
        return v - ((v - low) / span).rounded(.down) * span
    }

    /// The value in an edit of the photo `context` describes: white balance's As Shot is a
    /// different light on each photo.
    public func value(in edit: EditGraph, context: RenderContext) -> Float { read(edit, node, context) }

    /// Sets the value, held to the range, and switches its tool on, as its slider does.
    public func set(_ value: Float, in edit: inout EditGraph, context: RenderContext) {
        write(&edit, node, min(max(value, range.lowerBound), range.upperBound), context)
    }

    /// Whether two values are different settings, rather than one worked out twice.
    public func differs(_ a: Float, _ b: Float) -> Bool { abs(a - b) > tolerance }

    /// Puts the control back where the photo started. Once the whole light is, white
    /// balance is the start's own setting again (As Shot, say), not its numbers.
    public func reset(in edit: inout EditGraph, to start: EditGraph, context: RenderContext) {
        let target = value(in: start, context: context)
        if differs(value(in: edit, context: context), target) { set(target, in: &edit, context: context) }
        afterReset(&edit, start, node, context)
    }

    public func format(_ value: Float) -> String { words?(value) ?? display.format(value) }

    /// Every word a search can match.
    public var searchNames: [String] { [title] + aliases }
}

extension EditControl {
    /// A control over one stored setting: `id` is its name in the tool's `format`.
    static func field<M: Tool>(_ type: M.Type, _ key: WritableKeyPath<M, Float>, _ name: String, id: String,
                               group: ToolGroup, range: ClosedRange<Float>, default def: Float = 0,
                               display: ValueDisplay, aliases: [String] = [], words: ((Float) -> String)? = nil,
                               rawOnly: Bool = false, needsColor: Bool = false,
                               needsNoise: KeyPath<PictureType.Noise, Bool>? = nil) -> EditControl {
        EditControl(id: M.tool.rawValue + "." + id, title: name, aliases: aliases, group: group, tool: M.tool,
                    node: NodeID(M.tool), moduleName: M.displayName, range: range, defaultValue: def, display: display, words: words,
                    rawOnly: rawOnly, needsColor: needsColor, needsNoise: needsNoise,
                    read: { edit, node, _ in edit.settings(M.self, of: node)[keyPath: key] },
                    write: { edit, node, value, _ in
                        var m = edit.settings(M.self, of: node)
                        m[keyPath: key] = value
                        edit.update(m, of: node)
                    })
    }
}

/// The controls, in the order the inspector shows them.
public enum EditControls {
    public static let all: [EditControl] = light + tone + color + grade + detail

    /// The control with this id, or that had it before the tools had names of their own.
    public static func control(_ id: String) -> EditControl? {
        let id = renamed[id] ?? id
        return all.first { $0.id == id }
    }

    /// The ids controls had until alpha 4, by darktable's names, and theirs now.
    static let renamed: [String: String] = {
        var ids = [
            "exposure.black": "exposure.black_level", "sigmoid.contrast": "tone_mapping.contrast", "sigmoid.skew": "tone_mapping.skew", "sigmoid.hue": "tone_mapping.hue_preservation",
            "toneequal.blending": "tone_equalizer.mask_smoothing", "toneequal.feathering": "tone_equalizer.edge_detection",
            "toneequal.exposureBoost": "tone_equalizer.mask_exposure", "toneequal.contrastBoost": "tone_equalizer.mask_contrast",
            "bilat.detail": "local_contrast.detail",
            "channelmixerrgb.temperature": "color_calibration.temperature", "channelmixerrgb.tint": "color_calibration.tint",
            "colorbalancergb.vibrance": "color_grading.vibrance", "colorbalancergb.chroma": "color_grading.chroma",
            "colorbalancergb.saturation": "color_grading.saturation", "colorbalancergb.contrast": "color_grading.contrast",
            "colorbalancergb.hueAngle": "color_grading.hue_shift",
            "colorbalancergb.shadowsSaturation": "color_grading.shadows.saturation",
            "colorbalancergb.highlightsSaturation": "color_grading.highlights.saturation",
            "denoiseprofile.luminance": "denoise.luminance", "denoiseprofile.color": "denoise.color",
            "sharpen.amount": "sharpening.amount", "sharpen.radius": "sharpening.radius", "sharpen.threshold": "sharpening.threshold",
        ]
        for range in ["shadows", "midtones", "highlights"] {
            for (old, new) in [("Hue", "hue"), ("Chroma", "strength"), ("Luminance", "brightness")] {
                ids["colorbalancergb.\(range)\(old)"] = "color_grading.\(range).\(new)"
            }
        }
        for zone in 0..<9 { ids["toneequal.zone\(zone)"] = "tone_equalizer.zones.\(zone - 8)" }
        for (i, color) in ColorEqualizerModule.nodeKeys.enumerated() {
            for value in ["hue", "saturation", "brightness"] { ids["colorequal.\(value)\(i)"] = "color_mixer.\(color).\(value)" }
        }
        return ids
    }()

    /// Other names for modules, as people type them.
    public static let moduleAliases: [ToolID: [String]] = [
        ExposureModule.tool: ["exposure"],
        SigmoidModule.tool: ["tone mapping", "tonemap", "sigmoid", "filmic"],
        ToneEqualizerModule.tool: ["tone eq", "tone equalizer", "zones", "equalizer"],
        LocalContrastModule.tool: ["local contrast", "clarity"],
        ColorCalibrationModule.tool: ["white balance", "wb", "calibration"],
        ColorEqualizerModule.tool: ["mixer", "color mixer", "colour mixer", "hsl"],
        ColorBalanceRGBModule.tool: ["grade", "grading", "color grading", "colour grading"],
        DenoiseModule.tool: ["denoise", "noise reduction", "nr"],
        SharpenModule.tool: ["sharpen", "sharpening"],
    ]

    public static func controls(in group: ToolGroup) -> [EditControl] { all.filter { $0.group == group } }

    public static func controls(of tool: ToolID) -> [EditControl] { all.filter { $0.tool == tool } }

    // MARK: Masks

    /// The tools a mask can have of its own. Not those that move pixels, or Tone Mapping (two tone
    /// curves across an edge can turn tones around). Highlights & Shadows does the Tone Equalizer's
    /// job. Denoise can only take out the noise that the photo's own left, and an earlier mask's:
    /// in a raw's default edit that's Luminance (`UsableTools`).
    public static let maskTools: [ToolID] = [.denoise, .exposure, .highlightsShadows, .colorCalibration, .colorMixer, .colorGrading, .localContrast, .sharpening]

    /// The controls of a mask's own tools, with the ids that the photo's have. Each starts where
    /// it changes nothing. The first change to one adds its tool.
    public static func controls(ofMask mask: NodeID) -> [EditControl] {
        all.filter { maskTools.contains($0.tool) }.map { photos in
            var control = maskWhiteBalance.first { $0.id == photos.id } ?? photos
            control.node = NodeID(control.tool, in: mask)
            control.defaultValue = control.value(in: EditGraph(), context: RenderContext())
            return control
        }
    }

    /// White Balance in a mask, from the rest of the photo: kelvins would read 6504 K on every
    /// photo, whatever its light.
    private static let maskWhiteBalance: [EditControl] = {
        func control(_ key: WritableKeyPath<ColorCalibrationModule.Shift, Double>, _ name: String, of photos: EditControl, aliases: [String]) -> EditControl {
            typealias M = ColorCalibrationModule
            return EditControl(
                id: photos.id, title: name, aliases: aliases, group: photos.group, tool: photos.tool, node: photos.node,
                moduleName: photos.moduleName, range: -100...100, defaultValue: 0, display: ValueDisplay(decimals: 0), words: nil, rawOnly: false,
                needsColor: true, tolerance: 0.05,
                read: { edit, node, _ in Float(edit.settings(M.self, of: node).shift[keyPath: key]) },
                write: { edit, node, value, _ in
                    var m = edit.settings(M.self, of: node)
                    m.shift[keyPath: key] = Double(value)
                    edit.update(m, of: node)
                })
        }
        return [control(\.warmth, localized("Temperature", comment: "White balance in a mask: from cooler to warmer"), of: temperature,
                        aliases: ["temp", "wb", "white balance", "warmth"]),
                control(\.tint, tint.title, of: tint, aliases: tint.aliases)]
    }()

    // MARK: Light

    public static let exposure = EditControl.field(ExposureModule.self, \.exposure, localized("Exposure"), id: "exposure", group: .light,
                                                   range: -4...4, display: .ev, aliases: ["ev", "brightness", "exp"])
    static let light: [EditControl] = [
        exposure,
        .field(ExposureModule.self, \.black, localized("Black level"), id: "black_level", group: .light, range: -0.05...0.05,
               display: ValueDisplay(decimals: 3), aliases: ["black point"]),
        tones(\.highlights, localized("Highlights"), id: "highlights"),
        tones(\.shadows, localized("Shadows"), id: "shadows"),
        tones(\.whites, localized("Whites"), id: "whites"),
        tones(\.blacks, localized("Blacks"), id: "blacks"),
        .field(SigmoidModule.self, \.contrast, localized("Contrast"), id: "contrast", group: .light, range: 0.5...3, default: 1.5,
               display: .plain, aliases: ["ctr"]),
        .field(SigmoidModule.self, \.skew, localized("Skew"), id: "skew", group: .light, range: -1...1, display: .plain,
               aliases: ["contrast balance"],
               words: { $0 < -0.05 ? localized("more highlight contrast") : $0 > 0.05 ? localized("more shadow contrast") : localized("balanced") }),
        .field(SigmoidModule.self, \.huePreservation, localized("Keep hue"), id: "hue_preservation", group: .light, range: 0...100, default: 100,
               display: ValueDisplay(decimals: 0, unit: "%", signed: false), aliases: ["hue preservation"]),
    ]

    /// One of Highlights & Shadows' four, from −100 to +100.
    static func tones(_ key: WritableKeyPath<HighlightsShadowsModule, Float>, _ name: String, id: String) -> EditControl {
        .field(HighlightsShadowsModule.self, key, name, id: id, group: .light, range: -1...1, display: ValueDisplay(scale: 100, decimals: 0))
    }

    // MARK: Tone

    /// The tone equalizer's zones, darkest first, as the inspector's faders label them.
    public static let zoneNames = ["−8 EV", "−7 EV", "−6 EV", "−5 EV", "−4 EV", "−3 EV", "−2 EV", "−1 EV", "0 EV"]
    /// Not "shadows" or "highlights" alone: those are sliders of their own, on Light.
    static let zoneAliases: [[String]] = [["deepest shadows"], ["deep shadows"], ["mid shadows"], ["low shadows"],
                                          ["midtones low", "lower mids"], ["midtones"], ["upper mids"], ["low highlights"],
                                          ["brightest"]]

    // Built in parts, with types spelled out: as one expression, Swift on Linux couldn't
    // type-check it in time.
    public static let zones: [EditControl] = (0..<9).map { (i: Int) -> EditControl in
        let names: [String] = zoneAliases[i]
        let aliases: [String] = names.map { "zone " + $0 } + names
        return EditControl.field(ToneEqualizerModule.self, \.gains[i], localized("Zone \(zoneNames[i])"), id: "zones.\(i - 8)", group: .tone,
                                 range: -2...2, display: .ev, aliases: aliases)
    }

    static let tone: [EditControl] = zones + mask + localContrast

    /// The Tone Equalizer's Mask group.
    public static let mask: [EditControl] = [
        .field(ToneEqualizerModule.self, \.blending, localized("Mask smoothing"), id: "mask_smoothing", group: .tone, range: 1...30, default: 5,
               display: ValueDisplay(decimals: 0, unit: "%", signed: false)),
        .field(ToneEqualizerModule.self, \.feathering, localized("Edge detection"), id: "edge_detection", group: .tone, range: 0.1...10, default: 1,
               display: ValueDisplay(decimals: 1, signed: false)),
        .field(ToneEqualizerModule.self, \.exposureBoost, localized("Mask exposure"), id: "mask_exposure", group: .tone, range: -4...4,
               display: ValueDisplay(decimals: 1, unit: "EV")),
        .field(ToneEqualizerModule.self, \.contrastBoost, localized("Mask contrast"), id: "mask_contrast", group: .tone, range: -2...2,
               display: ValueDisplay(decimals: 1, unit: "EV")),
    ]

    static let localContrast: [EditControl] = [
        .field(LocalContrastModule.self, \.detail, localized("Detail"), id: "detail", group: .tone, range: -0.5...2, default: 0.25,
               display: .percent, aliases: ["local contrast", "clarity", "texture"]),
    ]

    // MARK: Colour

    /// White balance: the temperature and tint of the light the photo was taken in, real
    /// ones (`WhiteBalance`), whichever way the edit stores the light. As Shot reads as
    /// what the camera recorded, so changing either from there starts from that light.
    /// Photos whose light isn't known (a JPEG, developed already) start from daylight,
    /// D65, which leaves them as they are.
    static func whiteBalance(_ key: WritableKeyPath<WhiteBalance, Double>, _ name: String, id: String, range: ClosedRange<Float>,
                             default def: Float, display: ValueDisplay, tolerance: Float, aliases: [String]) -> EditControl {
        typealias M = ColorCalibrationModule
        return EditControl(
            id: M.tool.rawValue + "." + id, title: name, aliases: aliases, group: .color, tool: M.tool, node: NodeID(M.tool),
            moduleName: M.displayName, range: range, defaultValue: def, display: display, words: nil, rawOnly: false,
            needsColor: true, tolerance: tolerance,
            read: { edit, node, context in Float(edit.settings(M.self, of: node).whiteBalance(context: context)[keyPath: key]) },
            write: { edit, node, value, context in
                var m = edit.settings(M.self, of: node)
                var light = m.whiteBalance(context: context)
                light[keyPath: key] = Double(value)
                m.setWhiteBalance(light)
                edit.update(m, of: node)
            },
            afterReset: { edit, start, node, context in
                guard edit.nodes[node] != nil, start.nodes[node] != nil,
                      ![temperature, tint].contains(where: { $0.differs($0.read(edit, node, context), $0.read(start, node, context)) }) else { return }
                var m = edit.settings(M.self, of: node)
                let now = m, original = start.settings(M.self, of: node)
                m.illuminant = original.illuminant; m.temperature = original.temperature
                m.x = original.x; m.y = original.y
                m.adaptation = original.adaptation
                if m != now { edit.update(m, of: node) }
            })
    }

    public static let temperature = whiteBalance(
        \.kelvin, localized("Light temperature"), id: "temperature", range: 2000...15000, default: 6504,
        display: ValueDisplay(decimals: 0, unit: "K", signed: false), tolerance: 0.5,
        aliases: ["temperature", "temp", "wb", "white balance", "kelvin"])

    public static let tint = whiteBalance(
        \.tint, localized("Tint", comment: "White balance: from green to magenta"), id: "tint", range: -150...150, default: 0,
        display: ValueDisplay(decimals: 0), tolerance: 0.05,
        aliases: ["white balance tint", "wb tint", "green cast", "magenta cast"])

    static let mixerDisplay = ValueDisplay(scale: 100, offset: 1, decimals: 0, unit: "%")

    static let color: [EditControl] = [temperature, tint] + mixer

    /// The Color Mixer's three for one of its colors.
    public static func mixer(color: Int) -> [EditControl] { Array(mixer[color * 3..<color * 3 + 3]) }

    static let mixer: [EditControl] = (0..<8).flatMap { (i: Int) -> [EditControl] in
        let n = ColorEqualizerModule.nodeNames[i], color = ColorEqualizerModule.nodeKeys[i]
        return [
            .field(ColorEqualizerModule.self, \.hue[i], localized("\(n) hue"), id: color + ".hue", group: .color, range: -60...60,
                   display: .degrees, aliases: [n.lowercased() + " h"], needsColor: true),
            .field(ColorEqualizerModule.self, \.saturation[i], localized("\(n) saturation"), id: color + ".saturation", group: .color,
                   range: 0...2, default: 1, display: mixerDisplay, aliases: [n.lowercased() + " sat", n.lowercased() + " s"],
                   needsColor: true),
            .field(ColorEqualizerModule.self, \.brightness[i], localized("\(n) brightness"), id: color + ".brightness", group: .color,
                   range: 0...2, default: 1, display: mixerDisplay,
                   aliases: [n.lowercased() + " lum", n.lowercased() + " luminance", n.lowercased() + " l"], needsColor: true),
        ]
    }

    // MARK: Grade

    /// One of Color Grading's wheels: around it is the hue, out from the middle the strength.
    public struct Wheel {
        public let hue: EditControl, strength: EditControl
    }

    public static let shadowsWheel = wheel(\.shadows, localized("Shadows"), "shadows")
    public static let midtonesWheel = wheel(\.midtones, localized("Midtones"), "midtones")
    public static let highlightsWheel = wheel(\.highlights, localized("Highlights"), "highlights")

    static func wheel(_ key: WritableKeyPath<ColorBalanceRGBModule, ColorBalanceRGBModule.Wheel>, _ name: String, _ id: String) -> Wheel {
        typealias G = ColorBalanceRGBModule
        var hue = EditControl.field(G.self, key.appending(path: \.hue), localized("\(name) hue"), id: id + ".hue", group: .grade, range: 0...360,
                                    display: ValueDisplay(decimals: 0, unit: "°", signed: false), aliases: [name.lowercased() + " tint"])
        hue.wraps = true
        // 0…0.5 reads 0…100 %.
        let strength = EditControl.field(G.self, key.appending(path: \.chroma), localized("\(name) strength"), id: id + ".strength", group: .grade,
                                         range: 0...0.5, display: ValueDisplay(scale: 200, decimals: 0, unit: "%", signed: false),
                                         aliases: [name.lowercased() + " chroma"])
        return Wheel(hue: hue, strength: strength)
    }

    static let grade: [EditControl] = [shadowsWheel, midtonesWheel, highlightsWheel].flatMap { [$0.hue, $0.strength] } + gradeSliders

    /// Color Grading's sliders, under the wheels.
    public static let gradeSliders: [EditControl] = {
        typealias G = ColorBalanceRGBModule
        let pct = ValueDisplay.percent
        return [
            .field(G.self, \.vibrance, localized("Vibrance"), id: "vibrance", group: .grade, range: -1...1, display: pct, aliases: ["vib"]),
            .field(G.self, \.chroma.global, localized("Chroma"), id: "chroma", group: .grade, range: -1...1, display: pct),
            .field(G.self, \.saturation.global, localized("Saturation"), id: "saturation", group: .grade, range: -1...1, display: pct,
                   aliases: ["sat"]),
            .field(G.self, \.contrast, localized("Grade contrast"), id: "contrast", group: .grade, range: -1...1, display: pct),
            .field(G.self, \.hueAngle, localized("Hue shift"), id: "hue_shift", group: .grade, range: -180...180, display: .degrees),
            .field(G.self, \.shadows.luminance, localized("Shadows brightness"), id: "shadows.brightness", group: .grade, range: -1...1, display: pct),
            .field(G.self, \.midtones.luminance, localized("Midtones brightness"), id: "midtones.brightness", group: .grade, range: -1...1, display: pct),
            .field(G.self, \.highlights.luminance, localized("Highlights brightness"), id: "highlights.brightness", group: .grade, range: -1...1, display: pct),
            .field(G.self, \.saturation.shadows, localized("Shadows saturation"), id: "shadows.saturation", group: .grade, range: -1...1, display: pct),
            .field(G.self, \.saturation.highlights, localized("Highlights saturation"), id: "highlights.saturation", group: .grade, range: -1...1, display: pct),
        ]
    }()

    // MARK: Detail

    public static let colorNoise = EditControl.field(
        DenoiseModule.self, \.color, localized("Color noise"), id: "color", group: .detail, range: 0...1, default: 0.5,
        display: ValueDisplay(scale: 100, decimals: 0, unit: "%", signed: false), aliases: ["colour noise", "chroma noise"],
        rawOnly: true, needsColor: true, needsNoise: \.color)

    static let detail: [EditControl] = [
        .field(DenoiseModule.self, \.luminance, localized("Luminance noise"), id: "luminance", group: .detail, range: 0...1, default: 0.5,
               display: ValueDisplay(scale: 100, decimals: 0, unit: "%", signed: false), aliases: ["denoise", "noise", "grain"],
               rawOnly: true, needsNoise: \.brightness),
        colorNoise,
        .field(SharpenModule.self, \.amount, localized("Sharpen amount"), id: "amount", group: .detail, range: 0...2, default: 0.5,
               display: ValueDisplay(scale: 100, decimals: 0, unit: "%", signed: false), aliases: ["sharpen", "sharpness"]),
        .field(SharpenModule.self, \.radius, localized("Sharpen radius"), id: "radius", group: .detail, range: 0.3...6, default: 2,
               display: ValueDisplay(decimals: 1, unit: "px", signed: false)),
        .field(SharpenModule.self, \.threshold, localized("Sharpen threshold"), id: "threshold", group: .detail, range: 0...5, default: 0.5,
               display: ValueDisplay(decimals: 1, unit: "L*", signed: false)),
    ]
}
