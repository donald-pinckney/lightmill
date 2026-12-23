import LightmillCore
import SwiftUI

/// The editing tools, grouped the way people think about a photo rather than by
/// pipeline position. darktable's dozens of overlapping modules become six tabs, each
/// backed by scene-referred modules.
enum ToolTab: String, CaseIterable, Identifiable {
    case light = "Light", tone = "Tone", color = "Color", grade = "Grade", detail = "Detail", crop = "Crop"
    var id: String { rawValue }
    /// What the tab is called (its raw value is only an identifier).
    var title: LocalizedStringResource {
        switch self {
        case .light: "Light"
        case .tone: "Tone"
        case .color: "Color"
        case .grade: "Grade"
        case .detail: "Detail"
        case .crop: "Crop"
        }
    }
    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .tone: "slider.vertical.3"
        case .color: "thermometer.medium"
        case .grade: "paintpalette"
        case .detail: "camera.aperture"
        case .crop: "crop.rotate"
        }
    }
}

struct ToolPanel: View {
    @Environment(Library.self) private var library
    let tab: ToolTab
    @Bindable var session: EditSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                switch tab {
                case .light: LightPanel(session: session)
                case .tone: TonePanel(session: session)
                case .color: ColorPanel(session: session)
                case .grade: GradePanel(session: session)
                case .detail: DetailPanel(session: session)
                case .crop: CropPanel(session: session)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .editControls(library)
        }
        .scrollIndicators(.hidden)
    }
}

/// A binding to one field of a module's settings; setting it records a history change.
@MainActor
func binding<M: DarktableModule, V>(_ session: EditSession, _ type: M.Type, _ keyPath: WritableKeyPath<M, V>) -> Binding<V> {
    Binding(
        get: { session.settings(type)[keyPath: keyPath] },
        set: { var m = session.settings(type); m[keyPath: keyPath] = $0; session.update(m) }
    )
}

/// In place of a control or a whole module that only changes color, on a photo without any.
struct NoColorNote: View {
    /// The control's name; nil for the module the note is under.
    var control: String? = nil

    var body: some View {
        Group {
            if let control { Text("\(control) isn't available: this photo has no color.") } else { Text("Not available: this photo has no color.") }
        }
        .font(.caption).foregroundStyle(Theme.inkSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A module's controls under its header; dimmed while it's switched off.
struct ModuleSection<M: DarktableModule, Content: View>: View {
    let type: M.Type
    let session: EditSession
    var subtitle: LocalizedStringResource? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if session.isUnavailable(M.operation) {
                Text(M.displayName).font(.headline).foregroundStyle(Theme.inkTertiary)
                NoColorNote()
            } else {
                ModuleHeader(type: type, session: session, subtitle: subtitle)
                VStack(alignment: .leading, spacing: 6) { content }
                    .opacity(session.isEnabled(M.operation) ? 1 : 0.4)
            }
        }
    }
}

/// Module header: the name and what it's for; a power button; Reset in a menu.
struct ModuleHeader<M: DarktableModule>: View {
    let type: M.Type
    let session: EditSession
    var subtitle: LocalizedStringResource? = nil

    var body: some View {
        let on = session.isEnabled(M.operation)
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(M.displayName).font(.headline).foregroundStyle(Theme.ink)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.inkSecondary).lineLimit(2) }
            }
            Spacer(minLength: 8)
            Menu {
                Button { session.reset(type) } label: { Label("Reset \(M.displayName)", systemImage: "arrow.counterclockwise") }
                Button { session.setEnabled(!on, operation: M.operation) } label: {
                    Label(on ? "Turn Off" : "Turn On", systemImage: "power")
                }
            } label: {
                Image(systemName: "ellipsis").font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.inkSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain)
            .accessibilityLabel(Text("\(M.displayName) options"))
            Button {
                session.setEnabled(!on, operation: M.operation)
                #if os(iOS)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                #endif
            } label: {
                Image(systemName: "power").font(.footnote.weight(.bold))
                    .foregroundStyle(on ? Theme.onAccent : Theme.inkTertiary)
                    .frame(width: 30, height: 30)
                    .background(on ? Theme.accent : Theme.raised, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(on ? Text("\(M.displayName) on") : Text("\(M.displayName) off"))
            .accessibilityAddTraits(on ? .isSelected : [])
        }
    }
}

// MARK: - Light

struct LightPanel: View {
    let session: EditSession
    var body: some View {
        ModuleSection(type: ExposureModule.self, session: session, subtitle: "Brightness of the scene, in stops") {
            LightmillSlider(title: "Exposure", value: binding(session, ExposureModule.self, \.exposure), range: -4...4,
                         defaultValue: session.startValue(ExposureModule.self, \.exposure), format: { Formats.ev($0) })
            LightmillSlider(title: "Black level", value: binding(session, ExposureModule.self, \.black), range: -0.05...0.05,
                         format: { Formats.number($0, digits: 3, signed: true) })
            Toggle("Undo camera exposure compensation", isOn: binding(session, ExposureModule.self, \.compensateExposureBias))
                .font(.subheadline).tint(Theme.accent)
        }
        ModuleSection(type: SigmoidModule.self, session: session, subtitle: "Fits the scene's range to the screen") {
            LightmillSlider(title: "Contrast", value: binding(session, SigmoidModule.self, \.contrast), range: 0.5...3,
                         defaultValue: session.startValue(SigmoidModule.self, \.contrast), format: { Formats.number($0, digits: 2) })
            LightmillSlider(title: "Skew", value: binding(session, SigmoidModule.self, \.skew), range: -1...1,
                         defaultValue: session.startValue(SigmoidModule.self, \.skew), format: { $0 < -0.05 ? String(localized: "more highlight contrast") : $0 > 0.05 ? String(localized: "more shadow contrast") : "balanced" })
            LightmillSlider(title: "Keep hue", value: binding(session, SigmoidModule.self, \.huePreservation), range: 0...100,
                         defaultValue: session.startValue(SigmoidModule.self, \.huePreservation), format: { Formats.percent($0 / 100) })
        }
    }
}

// MARK: - Tone

struct TonePanel: View {
    let session: EditSession
    var body: some View {
        ModuleSection(type: ToneEqualizerModule.self, session: session,
                      subtitle: "Brighten or darken by zone, keeping local contrast") {
            ZoneEqualizer(gains: binding(session, ToneEqualizerModule.self, \.gains),
                          labels: ["−8", "−7", "−6", "−5", "−4", "−3", "−2", "−1", "0 EV"])
                .frame(height: 220)
            HStack {
                Text("Shadows").font(.caption)
                Spacer()
                Text("Highlights").font(.caption)
            }.foregroundStyle(Theme.inkSecondary)
            DisclosureGroup("Mask") {
                LightmillSlider(title: "Smoothing", value: binding(session, ToneEqualizerModule.self, \.blending), range: 1...30,
                             defaultValue: 5, format: { Formats.percent($0 / 100) })
                LightmillSlider(title: "Edge detection", value: binding(session, ToneEqualizerModule.self, \.feathering),
                             range: 0.1...10, defaultValue: 1, format: { Formats.number($0, digits: 1) })
                LightmillSlider(title: "Mask exposure", value: binding(session, ToneEqualizerModule.self, \.exposureBoost),
                             range: -4...4, format: { Formats.ev($0, digits: 1) })
                LightmillSlider(title: "Mask contrast", value: binding(session, ToneEqualizerModule.self, \.contrastBoost),
                             range: -2...2, format: { Formats.ev($0, digits: 1) })
            }
            .font(.subheadline).tint(Theme.inkSecondary)
        }
        ModuleSection(type: LocalContrastModule.self, session: session, subtitle: "Brings out texture and detail, without halos") {
            LightmillSlider(title: "Detail", value: binding(session, LocalContrastModule.self, \.detail), range: -0.5...2,
                         defaultValue: 0.25, format: { Formats.percent($0, signed: true) })
        }
    }
}

// MARK: - Colour (white balance)

struct ColorPanel: View {
    let session: EditSession

    func value(_ control: EditControl) -> Binding<Float> {
        Binding(get: { session.value(control) },
                set: { $0 == session.startValue(control) ? session.reset(control) : session.set(control, $0) })
    }

    var isAsShot: Bool { session.settings(ColorCalibrationModule.self).isAsShot }

    var body: some View {
        ModuleSection(type: ColorCalibrationModule.self, session: session, subtitle: "The color of the light in the scene") {
            HStack {
                Button {
                    var m = session.settings(ColorCalibrationModule.self)
                    m.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
                    session.update(m)
                } label: {
                    Label("As Shot", systemImage: isAsShot ? "checkmark.circle.fill" : "camera")
                }
                .buttonStyle(LightmillButtonStyle(.secondary))
                .fixedSize()
                Spacer()
            }
            LightmillSlider(title: "Light temperature", value: value(EditControls.temperature), range: EditControls.temperature.range,
                         defaultValue: session.startValue(EditControls.temperature), format: { Formats.kelvin($0) },
                         track: [.orange, .white, .cyan])
            LightmillSlider(title: "Tint", value: value(EditControls.tint), range: EditControls.tint.range,
                         defaultValue: session.startValue(EditControls.tint), format: EditControls.tint.format)
        }
        ColorMixerSection(session: session)
    }
}

/// Per-hue adjustments: pick one of eight colours, then shift its hue, saturation and
/// brightness. Changed colours keep a dot.
struct ColorMixerSection: View {
    let session: EditSession
    @State private var node = 0

    var body: some View {
        let m = session.settings(ColorEqualizerModule.self)
        ModuleSection(type: ColorEqualizerModule.self, session: session, subtitle: "One color at a time: its hue, saturation and brightness") {
            HStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { i in
                    Button {
                        withAnimation(.snappy(duration: 0.15)) { node = i }
                        #if os(iOS)
                        UISelectionFeedbackGenerator().selectionChanged()
                        #endif
                    } label: {
                        ZStack {
                            Circle().fill(Self.swatch(i, hueShift: m.hueShift)).frame(width: 26, height: 26)
                            if node == i { Circle().strokeBorder(Theme.ink, lineWidth: 2).frame(width: 34, height: 34) }
                        }
                        .frame(width: 36, height: 38)
                        .overlay(alignment: .bottom) {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5)
                                .opacity(m.isChanged(node: i) ? 1 : 0).offset(y: 5)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(ColorEqualizerModule.nodeNames[i])
                    .accessibilityAddTraits(node == i ? .isSelected : [])
                }
            }
            .padding(.bottom, 4)
            let name = ColorEqualizerModule.nodeNames[node]
            LightmillSlider(title: "\(name) hue", value: binding(session, ColorEqualizerModule.self, \.hue[node]), range: -60...60,
                         format: { Formats.degrees($0) })
            LightmillSlider(title: "\(name) saturation", value: binding(session, ColorEqualizerModule.self, \.saturation[node]),
                         range: 0...2, defaultValue: 1, format: Self.percent)
            LightmillSlider(title: "\(name) brightness", value: binding(session, ColorEqualizerModule.self, \.brightness[node]),
                         range: 0...2, defaultValue: 1, format: Self.percent)
        }
    }

    static func percent(_ v: Float) -> String { Formats.percent(v - 1, signed: true) }

    /// The node's colour, as a fairly strong swatch (Oklab L 0.7, C 0.13 at its hue).
    static func swatch(_ i: Int, hueShift: Float) -> Color {
        let h = (ColorEqualizerModule.nodeHues[i] + hueShift) * .pi / 180
        let xyz = Oklab.toXYZ(SIMD3(0.7, 0.13 * cosf(h), 0.13 * sinf(h)))
        let rgb = RGBSpace.sRGB.fromXYZ * xyz
        func encode(_ v: Float) -> Double {
            let c = min(max(v, 0), 1)
            return Double(c <= 0.0031308 ? 12.92 * c : 1.055 * powf(c, 1 / 2.4) - 0.055)
        }
        return Color(.sRGB, red: encode(rgb.x), green: encode(rgb.y), blue: encode(rgb.z))
    }
}

// MARK: - Grade

struct GradePanel: View {
    let session: EditSession

    func wheel(_ title: LocalizedStringResource, _ kp: WritableKeyPath<ColorBalanceRGBModule, ColorBalanceRGBModule.Wheel>) -> some View {
        ColorWheel(title: title,
                   hue: binding(session, ColorBalanceRGBModule.self, kp.appending(path: \.hue)),
                   chroma: binding(session, ColorBalanceRGBModule.self, kp.appending(path: \.chroma)))
    }

    var body: some View {
        ModuleSection(type: ColorBalanceRGBModule.self, session: session, subtitle: "Tint shadows, midtones and highlights") {
            HStack(spacing: 12) {
                wheel("Shadows", \.shadows)
                wheel("Midtones", \.midtones)
                wheel("Highlights", \.highlights)
            }
            LightmillSlider(title: "Vibrance", value: binding(session, ColorBalanceRGBModule.self, \.vibrance), range: -1...1, format: pct)
            LightmillSlider(title: "Chroma", value: binding(session, ColorBalanceRGBModule.self, \.chroma.global), range: -1...1, format: pct)
            LightmillSlider(title: "Saturation", value: binding(session, ColorBalanceRGBModule.self, \.saturation.global), range: -1...1, format: pct)
            LightmillSlider(title: "Contrast", value: binding(session, ColorBalanceRGBModule.self, \.contrast), range: -1...1, format: pct)
            LightmillSlider(title: "Hue shift", value: binding(session, ColorBalanceRGBModule.self, \.hueAngle), range: -180...180,
                         format: { Formats.degrees($0) })
            DisclosureGroup("By tonal range") {
                LightmillSlider(title: "Shadows brightness", value: binding(session, ColorBalanceRGBModule.self, \.shadows.luminance), range: -1...1, format: pct)
                LightmillSlider(title: "Midtones brightness", value: binding(session, ColorBalanceRGBModule.self, \.midtones.luminance), range: -1...1, format: pct)
                LightmillSlider(title: "Highlights brightness", value: binding(session, ColorBalanceRGBModule.self, \.highlights.luminance), range: -1...1, format: pct)
                LightmillSlider(title: "Shadows saturation", value: binding(session, ColorBalanceRGBModule.self, \.saturation.shadows), range: -1...1, format: pct)
                LightmillSlider(title: "Highlights saturation", value: binding(session, ColorBalanceRGBModule.self, \.saturation.highlights), range: -1...1, format: pct)
            }
            .font(.subheadline).tint(Theme.inkSecondary)
        }
    }

    func pct(_ v: Float) -> String { Formats.percent(v, signed: true) }
}

// MARK: - Detail

/// Sharpening, and the lens's own corrections.
struct DetailPanel: View {
    let session: EditSession
    var body: some View {
        if session.isSceneReferred {
            // First, as in the pipeline: noise is taken out before anything sharpens it.
            ModuleSection(type: DenoiseModule.self, session: session, subtitle: "Grain and color speckle, measured from the photo") {
                LightmillSlider(title: "Luminance", value: binding(session, DenoiseModule.self, \.luminance), range: 0...1,
                             defaultValue: 0.5, format: { Formats.percent($0) })
                if session.context.isGray {
                    NoColorNote(control: String(localized: "Color noise"))
                } else {
                    LightmillSlider(title: "Color", value: binding(session, DenoiseModule.self, \.color), range: 0...1,
                                 defaultValue: 0.5, format: { Formats.percent($0) })
                }
            }
        }
        ModuleSection(type: SharpenModule.self, session: session, subtitle: "Crisper edges and fine detail") {
            LightmillSlider(title: "Amount", value: binding(session, SharpenModule.self, \.amount), range: 0...2,
                         defaultValue: 0.5, format: { Formats.percent($0) })
            LightmillSlider(title: "Radius", value: binding(session, SharpenModule.self, \.radius), range: 0.3...6,
                         defaultValue: 2, format: { Formats.pixels($0) })
            LightmillSlider(title: "Threshold", value: binding(session, SharpenModule.self, \.threshold), range: 0...5,
                         defaultValue: 0.5, format: { String(localized: "\(Formats.number($0, digits: 1)) L*", comment: "A lightness difference, in CIE L*") })
        }
        if session.isSceneReferred { LensPanel(session: session) }
    }
}

/// Lens correction: on for this photo's lens (downloading lensfun's profiles the first
/// time), and which corrections apply.
struct LensPanel: View {
    let session: EditSession
    @Environment(Library.self) private var library
    @State private var showingCredits = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let has = session.history.pipe.contains { $0.operation == LensModule.operation }
            if has {
                ModuleSection(type: LensModule.self, session: session, subtitle: .verbatim(session.lensStatus)) {
                    flag("Distortion", 4)
                    if session.context.isGray {
                        NoColorNote(control: String(localized: "Chromatic aberration"))
                    } else {
                        flag("Chromatic aberration", 1)
                    }
                    flag("Vignetting", 2)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(LensModule.displayName).font(.headline).foregroundStyle(Theme.ink)
                        Text(session.lensStatus).font(.caption).foregroundStyle(Theme.inkSecondary)
                    }
                    Button { session.correctLens() } label: {
                        if library.lensProfiles == .downloading {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Downloading Profiles…") }
                        } else {
                            Label("Correct for This Lens", systemImage: "camera.aperture")
                        }
                    }
                    .buttonStyle(LightmillButtonStyle(.secondary))
                    .fixedSize()
                    .disabled(session.cameraInfo == nil || library.lensProfiles == .downloading)
                }
            }
            if case .failed = library.lensProfiles {
                Button("Try Again") { session.correctLens() }.font(.caption).tint(Theme.accent)
            }
            Button { showingCredits = true } label: {
                Text("Profiles from the lensfun project").font(.caption2).foregroundStyle(Theme.inkTertiary)
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingCredits) { AcknowledgementsView() }
        }
    }

    func flag(_ title: LocalizedStringResource, _ bit: Int32) -> some View {
        Toggle(String(localized: title), isOn: Binding(
            get: { session.settings(LensModule.self).corrections & bit != 0 },
            set: { session.setLensCorrection(bit, on: $0) }))
            .font(.subheadline).tint(Theme.accent)
    }
}

// MARK: - Crop

/// Cropping and straightening. The crop itself is drawn on the photo (CropOverlay); here
/// are quarter turns, flipping, the aspect ratio, and straightening: Straighten, Vertical
/// and Horizontal share one dial, as in Photos. Straighten can also be set by drawing a
/// line on the photo (LevelOverlay), from the button beside its dial.
struct CropPanel: View {
    let session: EditSession
    @State private var mode: StraightenMode = .angle

    enum StraightenMode: String, CaseIterable, Identifiable {
        case angle = "Straighten", vertical = "Vertical", horizontal = "Horizontal"
        var id: Self { self }
        var title: LocalizedStringResource {
            switch self {
            case .angle: "Straighten"
            case .vertical: "Vertical"
            case .horizontal: "Horizontal"
            }
        }
        var symbol: String {
            switch self {
            case .angle: "level"
            case .vertical: "trapezoid.and.line.vertical"
            case .horizontal: "trapezoid.and.line.horizontal"
            }
        }
    }

    var shown: (rotation: Float, vertical: Float, horizontal: Float) {
        session.settings(RotatePerspectiveModule.self).displayed(orientation: session.shownOrientation)
    }

    func value(_ m: StraightenMode) -> Float {
        switch m {
        case .angle: shown.rotation
        case .vertical: shown.vertical * 100
        case .horizontal: shown.horizontal * 100
        }
    }

    var dialValue: Binding<Float> {
        Binding(get: { value(mode) }, set: { v in
            switch mode {
            case .angle: session.straighten(rotation: v)
            case .vertical: session.straighten(vertical: v / 100)
            case .horizontal: session.straighten(horizontal: v / 100)
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                RoundTool(symbol: "rotate.left", title: "Rotate") { session.rotateLeft() }
                RoundTool(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", title: "Flip") { session.flipHorizontally() }
                Menu {
                    Picker("Aspect Ratio", selection: Binding(get: { session.cropAspect }, set: { session.setCropAspect($0) })) {
                        ForEach(CropAspect.allCases) { Text($0.title).tag($0) }
                    }
                } label: {
                    RoundToolLabel(symbol: "aspectratio", title: session.cropAspect == .free ? "Aspect" : .verbatim(session.cropAspect.title),
                                   active: session.cropAspect != .free)
                }
                .menuStyle(.button).buttonStyle(.plain)
                Spacer(minLength: 0)
                // Everything on this tab back to where the photo started, offered whenever
                // the tab's dot shows.
                RoundTool(symbol: "arrow.counterclockwise", title: "Reset", disabled: !session.isCropTabChanged) {
                    session.resetCropTab()
                }
            }
            HStack(spacing: 0) {
                ForEach(StraightenMode.allCases) { m in
                    let changed = abs(value(m)) > 0.0001
                    Button { withAnimation(.snappy(duration: 0.15)) { mode = m; session.levelling = false } } label: {
                        VStack(spacing: 6) {
                            ZStack {
                                Circle().fill(mode == m ? Theme.ink : Theme.raised)
                                Image(systemName: m.symbol).font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(mode == m ? Theme.canvas : Theme.ink)
                                if changed {
                                    Circle().stroke(Theme.accent, lineWidth: 2).padding(-3)
                                }
                            }
                            .frame(width: 46, height: 46)
                            Text(changed ? .verbatim(format(m, value(m))) : m.title)
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(mode == m ? Theme.ink : Theme.inkSecondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(m.title))
                    .accessibilityValue(format(m, value(m)))
                }
            }
            // One height for the dial and the drawing's instructions, so nothing moves.
            Group {
                if session.levelling { drawing } else { dial }
            }
            .frame(height: 60)
        }
        // Drawing (started here or from the palette) sets Straighten.
        .onChange(of: session.levelling, initial: true) { _, on in if on { mode = .angle } }
    }

    var dial: some View {
        HStack(spacing: 10) {
            RulerDial(value: dialValue, range: mode == .angle ? Float(-45)...Float(45) : Float(-50)...Float(50), defaultValue: 0,
                      tick: Float(mode == .angle ? 0.5 : 1), majorEvery: 10)
                .frame(height: 52)
            if mode == .angle {
                RoundTool(symbol: "ruler", title: "Draw a Line") {
                    withAnimation(.snappy(duration: 0.15)) { session.levelling = true }
                }
                .fixedSize()
                .help("Straighten by drawing a line on the photo, along the horizon or a wall")
                .accessibilityHint("Then drag along a line on the photo that should be level or upright")
            }
        }
    }

    /// In place of the dial while a line is being drawn: what to do, and the way out.
    var drawing: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Draw a line on the photo", systemImage: "ruler")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                Text("Drag along the horizon or a wall, then apply.")
                    .font(.caption2).foregroundStyle(Theme.inkSecondary)
            }
            Spacer(minLength: 0)
            Button("Cancel") { withAnimation(.snappy(duration: 0.15)) { session.levelling = false } }
                .buttonStyle(.bordered).controlSize(.small)
                #if os(macOS)
                .help("Stop drawing (Esc)")
                #endif
        }
        .padding(.horizontal, 10)
        .frame(maxHeight: .infinity)
        .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    func format(_ m: StraightenMode, _ v: Float) -> String {
        m == .angle ? Formats.degrees(v, digits: 1) : Formats.percent(v / 100, signed: true)
    }
}

/// A round icon button with a caption under it.
struct RoundTool: View {
    let symbol: String
    let title: LocalizedStringResource
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { RoundToolLabel(symbol: symbol, title: title) }
            .buttonStyle(.plain)
            .disabled(disabled)
            .opacity(disabled ? 0.4 : 1)
    }
}

struct RoundToolLabel: View {
    let symbol: String
    let title: LocalizedStringResource
    var active = false
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? Theme.onAccent : Theme.ink)
                .frame(width: 42, height: 42)
                .background(active ? Theme.accent : Theme.raised, in: Circle())
            Text(title).font(.caption2.weight(.medium)).foregroundStyle(Theme.inkSecondary).lineLimit(1)
        }
        .frame(minWidth: 52)
    }
}
