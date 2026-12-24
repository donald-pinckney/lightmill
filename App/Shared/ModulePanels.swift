import LightmillCore
import SwiftUI

/// The editing tools, grouped the way people think about a photo rather than by
/// pipeline position. darktable's dozens of overlapping modules become six tabs, each
/// backed by scene-referred modules. The last one has the photo's masks.
enum ToolTab: String, CaseIterable, Identifiable {
    case light = "Light", tone = "Tone", color = "Color", grade = "Grade", detail = "Detail", crop = "Crop", masks = "Masks"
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
        case .masks: "Masks"
        }
    }
    /// The engine's page of the same tools.
    var page: InspectorPages.Page {
        switch self {
        case .light: .group(.light)
        case .tone: .group(.tone)
        case .color: .group(.color)
        case .grade: .group(.grade)
        case .detail: .group(.detail)
        case .crop: .geometry
        case .masks: .masks
        }
    }
    init(_ page: InspectorPages.Page) { self = Self.allCases.first { $0.page == page } ?? .light }
    var symbol: String {
        switch self {
        case .light: "sun.max"
        case .tone: "slider.vertical.3"
        case .color: "thermometer.medium"
        case .grade: "paintpalette"
        case .detail: "camera.aperture"
        case .crop: "crop.rotate"
        case .masks: "circle.dashed"
        }
    }
}

/// A tab's tools: the whole photo's, or those of the mask that's chosen.
struct ToolPanel: View {
    @Environment(Library.self) private var library
    let tab: ToolTab
    let session: EditSession
    let holder: any PagesHolder
    let masks: MaskTool?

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
                case .masks: MasksPanel(session: session, holder: holder, tool: masks)
                }
            }
            .environment(\.mask, holder.pages.mask)
            // Another mask's sliders are others, not the same ones moved.
            .id(holder.pages.mask)
            .padding(.horizontal, 18).padding(.vertical, 14)
            .editControls(library)
            .environment(\.endStep, session.endStep)
        }
        .scrollIndicators(.hidden)
    }
}

/// A binding to one field of a module's settings; setting it changes the edit.
@MainActor
func binding<M: Tool, V>(_ session: EditSession, _ type: M.Type, _ keyPath: WritableKeyPath<M, V>) -> Binding<V> {
    Binding(
        get: { session.settings(type)[keyPath: keyPath] },
        set: { var m = session.settings(type); m[keyPath: keyPath] = $0; session.update(m) }
    )
}

extension EnvironmentValues {
    /// The mask whose tools the panels have. Nil: the whole photo's.
    @Entry var mask: NodeID? = nil
}

/// A control's value; setting it changes the edit.
@MainActor
func binding(_ session: EditSession, _ control: EditControl) -> Binding<Float> {
    Binding(get: { session.value(control) },
            set: { $0 == session.startValue(control) ? session.reset(control) : session.set(control, $0) })
}

/// The slider of a control, of the whole photo or the chosen mask. Nothing if this photo or a
/// mask has no use for it.
struct ToolSlider: View {
    let session: EditSession
    /// The control's (`EditControls`).
    let id: String
    /// In place of the control's own, which names its tool too.
    var title: LocalizedStringResource? = nil
    var format: ((Float) -> String)? = nil
    var track: [Color]? = nil
    @Environment(\.mask) private var mask

    var body: some View {
        if let control = EditControls.control(id, ofMask: mask), session.tools.shows(control) {
            LightmillSlider(title: title ?? .verbatim(control.title), value: binding(session, control), range: control.range,
                            defaultValue: session.startValue(control), format: format ?? control.format, track: track)
        }
    }
}

/// A module's controls under its header; dimmed while it's switched off. Nothing for one
/// that isn't on its page for this photo (`UsableTools`), or that a mask doesn't have.
struct ModuleSection<M: Tool, Content: View>: View {
    let type: M.Type
    let session: EditSession
    var subtitle: LocalizedStringResource? = nil
    @ViewBuilder var content: Content
    @Environment(\.mask) private var mask

    var body: some View {
        if session.tools.shows(M.tool, in: mask) {
            let node = NodeID(M.tool, in: mask)
            VStack(alignment: .leading, spacing: 10) {
                ModuleHeader(type: type, session: session, subtitle: subtitle)
                VStack(alignment: .leading, spacing: 6) { content }
                    .opacity(!session.graph.hasSwitch(node) || session.graph.isEnabled(node) ? 1 : 0.4)
            }
        }
    }
}

/// Module header: the name and what it's for; a power button; Reset in a menu.
struct ModuleHeader<M: Tool>: View {
    let type: M.Type
    let session: EditSession
    var subtitle: LocalizedStringResource? = nil
    @Environment(\.mask) private var mask

    private func turn(on: Bool) { session.apply(.switchModule(tool: M.tool, on: on), in: mask) }

    var body: some View {
        let node = NodeID(M.tool, in: mask), hasSwitch = session.graph.hasSwitch(node), on = session.graph.isEnabled(node)
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(M.displayName).font(.headline).foregroundStyle(Theme.ink)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Theme.inkSecondary).lineLimit(2) }
            }
            Spacer(minLength: 8)
            if hasSwitch {
                Menu {
                    Button { session.apply(.resetModule(tool: M.tool), in: mask) } label: { Label("Reset \(M.displayName)", systemImage: "arrow.counterclockwise") }
                    Button { turn(on: !on) } label: {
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
                    turn(on: !on)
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
}

// MARK: - Light

struct LightPanel: View {
    let session: EditSession
    @Environment(\.mask) private var mask

    var body: some View {
        ModuleSection(type: ExposureModule.self, session: session, subtitle: "Brightness of the scene, in stops") {
            ToolSlider(session: session, id: "exposure.exposure", format: { Formats.ev($0) })
            ToolSlider(session: session, id: "exposure.black_level", format: { Formats.number($0, digits: 3, signed: true) })
            if mask == nil {
                Toggle("Undo camera exposure compensation", isOn: binding(session, ExposureModule.self, \.compensateExposureBias))
                    .font(.subheadline).tint(Theme.accent)
            }
        }
        ModuleSection(type: HighlightsShadowsModule.self, session: session, subtitle: "Brighten or darken the light and dark parts, keeping detail") {
            ForEach(EditControls.controls(of: .highlightsShadows)) { ToolSlider(session: session, id: $0.id) }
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
                Text("Darker").font(.caption)
                Spacer()
                Text("Brighter").font(.caption)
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
            ToolSlider(session: session, id: "local_contrast.detail", format: { Formats.percent($0, signed: true) })
        }
    }
}

// MARK: - Colour (white balance)

struct ColorPanel: View {
    let session: EditSession
    @Environment(\.mask) private var mask

    var isAsShot: Bool { session.settings(ColorCalibrationModule.self).isAsShot }

    var body: some View {
        ModuleSection(type: ColorCalibrationModule.self, session: session, subtitle: "The color of the light in the scene") {
            if mask == nil {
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
            }
            // The photo's is the light it was taken in, orange when low. A mask's goes from cooler
            // to warmer.
            ToolSlider(session: session, id: EditControls.temperature.id, format: mask == nil ? { Formats.kelvin($0) } : nil,
                       track: mask == nil ? [.orange, .white, .cyan] : [.cyan, .white, .orange])
            ToolSlider(session: session, id: EditControls.tint.id)
        }
        ColorMixerSection(session: session)
    }
}

/// Per-hue adjustments: pick one of eight colours, then shift its hue, saturation and
/// brightness. Changed colours keep a dot.
struct ColorMixerSection: View {
    let session: EditSession
    @State private var node = 0
    @Environment(\.mask) private var mask

    var body: some View {
        let m = session.graph.settings(ColorEqualizerModule.self, of: NodeID(ColorEqualizerModule.tool, in: mask))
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
            ForEach(EditControls.mixer(color: node)) { control in
                ToolSlider(session: session, id: control.id, format: control.display == .degrees ? { Formats.degrees($0) } : Self.percent)
            }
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
    @Environment(\.mask) private var mask

    @ViewBuilder
    func wheel(_ title: LocalizedStringResource, _ wheel: EditControls.Wheel) -> some View {
        if let hue = EditControls.control(wheel.hue.id, ofMask: mask), let strength = EditControls.control(wheel.strength.id, ofMask: mask) {
            ColorWheel(title: title, hue: binding(session, hue), chroma: binding(session, strength))
        }
    }

    func slider(_ id: String, _ title: LocalizedStringResource? = nil) -> ToolSlider {
        ToolSlider(session: session, id: "color_grading." + id, title: title, format: pct)
    }

    var body: some View {
        ModuleSection(type: ColorBalanceRGBModule.self, session: session, subtitle: "Tint shadows, midtones and highlights") {
            HStack(spacing: 12) {
                wheel("Shadows", EditControls.shadowsWheel)
                wheel("Midtones", EditControls.midtonesWheel)
                wheel("Highlights", EditControls.highlightsWheel)
            }
            slider("vibrance")
            slider("chroma")
            slider("saturation")
            slider("contrast", "Contrast")
            ToolSlider(session: session, id: "color_grading.hue_shift", format: { Formats.degrees($0) })
            DisclosureGroup("By tonal range") {
                slider("shadows.brightness")
                slider("midtones.brightness")
                slider("highlights.brightness")
                slider("shadows.saturation")
                slider("highlights.saturation")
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
    @Environment(\.mask) private var mask

    var body: some View {
        if session.isSceneReferred {
            // First, as in the pipeline: noise is taken out before anything sharpens it.
            ModuleSection(type: DenoiseModule.self, session: session, subtitle: "Grain and color speckle, measured from the photo") {
                LightmillSlider(title: "Luminance", value: binding(session, DenoiseModule.self, \.luminance), range: 0...1,
                             defaultValue: 0.5, format: { Formats.percent($0) })
                if session.tools.shows(EditControls.colorNoise) {
                    LightmillSlider(title: "Color", value: binding(session, DenoiseModule.self, \.color), range: 0...1,
                                 defaultValue: 0.5, format: { Formats.percent($0) })
                }
            }
        }
        ModuleSection(type: SharpenModule.self, session: session, subtitle: "Crisper edges and fine detail") {
            ToolSlider(session: session, id: "sharpening.amount", title: "Amount", format: { Formats.percent($0) })
            ToolSlider(session: session, id: "sharpening.radius", title: "Radius", format: { Formats.pixels($0) })
            ToolSlider(session: session, id: "sharpening.threshold", title: "Threshold",
                       format: { String(localized: "\(Formats.number($0, digits: 1)) L*", comment: "A lightness difference, in CIE L*") })
        }
        if session.isSceneReferred, mask == nil { LensPanel(session: session) }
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
            if session.hasLens {
                ModuleSection(type: LensModule.self, session: session, subtitle: .verbatim(session.lensStatus)) {
                    flag("Distortion", 4)
                    if session.tools.canUse(lensCorrection: 1) { flag("Chromatic aberration", 1) }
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
                RoundTool(symbol: "rotate.left", title: "Rotate") { session.turn(.left) }
                RoundTool(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", title: "Flip") { session.turn(.flip) }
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
