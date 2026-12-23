import AppKit
import LightmillCore
import SwiftUI

/// What the Mac's Develop view shares between the inspector, the command palette and the
/// keyboard: the page showing, and the active and hovered controls.
@MainActor @Observable
final class InspectorState {
    typealias Page = InspectorPages.Page

    /// The page showing (remembered between launches), and what's open on it.
    private var pages = InspectorPages(page: .from(LocalData.defaults.string(forKey: "inspector.page") ?? "Light")) {
        didSet {
            if pages.chosen != oldValue.chosen { LocalData.defaults.set(pages.chosen.key, forKey: "inspector.page") }
            // Geometry has no sliders: let go of another page's, so ← → move between photos.
            if pages.isCropping, !oldValue.isCropping { active = nil }
        }
    }
    var page: Page { pages.page }
    /// The pages with something on them for the photo in Develop. Stored, so that the menus
    /// are only worked out again when it changes.
    private(set) var available = Page.all
    /// Follows what the photo's edit can use (`EditSession.tools`).
    func use(_ tools: UsableTools) {
        pages.tools = tools
        let now = Page.all.filter(pages.has)
        if now != available { available = now }
    }
    /// The Tone page's Mask group is open.
    var maskOpen: Bool {
        get { pages.maskOpen }
        set { pages.maskOpen = newValue }
    }
    /// The color whose sliders the Color Mixer shows.
    var mixerColor: Int {
        get { pages.mixerColor }
        set { pages.mixerColor = newValue }
    }
    /// The Geometry page is showing, so the photo shows the crop's frame.
    var isCropping: Bool { pages.isCropping }
    /// Shows a page, in place of the search if it's open.
    func show(_ page: Page) { closeCommandBar(); pages.show(page) }
    /// C: to Geometry, and back.
    func toggleCropping() { closeCommandBar(); pages.toggleCropping() }
    /// The controls on the page showing, in reading order, for ↑ ↓ between them.
    func visibleControls(_ session: EditSession) -> [EditControl] {
        pages.controls(changed: session.changedControls())
    }
    /// Goes to a control, wherever it is, and makes it the active one. `changed` is what
    /// the Edited page lists.
    func focus(_ control: EditControl, changed: [EditControl]) {
        pages.reveal(control, changed: changed)
        activate(control.id)
    }
    /// Makes a control active from the keyboard, and brings it to the middle of the page.
    func activate(_ id: String) {
        active = id
        scrollRequest = ScrollRequest(control: id, centered: true)
    }
    /// The mouse went down on a control: it's the active one at once, and stays so. The page
    /// doesn't move under the pointer.
    func press(_ id: String) { if active != id { active = id } }
    /// The mouse let go of it: scrolls only if it's out of sight (the readout, appearing,
    /// takes some of the page's height).
    func release(_ id: String) { scrollRequest = ScrollRequest(control: id, centered: false) }
    struct ScrollRequest: Equatable { let control: String, centered: Bool }
    var scrollRequest: ScrollRequest?

    /// The control the keyboard adjusts (← →), highlighted.
    var active: String? {
        didSet { if active != oldValue { typing = nil } }
    }
    /// The control under the pointer: ↑ ↓ adjust it, as in Lightroom.
    var hovered: String?
    /// The search (⌘K) is open: Develop's box at the bottom of the panel, or the
    /// library's palette.
    private(set) var commandBarOpen = false
    var commandText = ""
    func openCommandBar(_ text: String = "") { typing = nil; commandText = text; commandBarOpen = true }
    func closeCommandBar() { commandBarOpen = false; commandText = "" }
    /// The control whose value is being typed in the active control's readout (=).
    var typing: String?
    /// Copy or Paste Edit asked for from the menu while Develop is open: Develop does it
    /// through its session.
    enum EditRequest { case copy, paste }
    var editRequest: EditRequest?
}

extension InspectorPages.Page {
    var title: String {
        switch self {
        case .edited: String(localized: "Edited")
        case .group(let g): g.title
        }
    }

    var symbol: String {
        switch self {
        case .edited: "circle.fill"
        case .group(.light): "sun.max"
        case .group(.tone): "circle.lefthalf.filled"
        case .group(.color): "thermometer.medium"
        case .group(.grade): "paintpalette"
        case .group(.detail): "camera.aperture"
        case .group(.geometry): "crop.rotate"
        }
    }

    /// Stored in settings by name.
    var key: String { title }
    static func from(_ key: String) -> Self { all.first { $0.key == key } ?? .group(.light) }
}

// MARK: - The slider

/// A desktop slider: the row is the slider, as in darktable, Capture One and Resolve. The
/// name sits inside it on the left, the value on the right, and a fill runs from the
/// default to the value.
/// - Drag sideways anywhere on it to adjust, relative to where it was, so a click never
///   jumps the value (⌥ fine, ⇧ coarse).
/// - Click to make it the active control; double-click to reset it.
/// - Click the value to type one.
/// - A vertical scroll is left to the column: it only scrolls. A horizontal scroll over
///   the slider (two fingers sideways on a trackpad, ⇧ and the wheel on a mouse) adjusts
///   it. Sliders that took every scroll made the column hard to scroll (the user,
///   2026-12-10).
struct MacSlider: View {
    /// As one of the search's results: a click chooses it, rather than making it active.
    struct Result {
        let selected: Bool
        let choose: () -> Void
    }

    static let height: CGFloat = 22

    let control: EditControl
    let session: EditSession
    var result: Result? = nil
    @Environment(InspectorState.self) private var state
    @State private var dragStart: Float?
    @State private var typing = false
    @State private var scrollMonitor: Any?

    var value: Float { session.value(control) }
    var span: Float { control.range.upperBound - control.range.lowerBound }

    func position(_ v: Float) -> CGFloat {
        CGFloat((min(max(v, control.range.lowerBound), control.range.upperBound) - control.range.lowerBound) / span)
    }

    var body: some View {
        let v = value
        let active = result?.selected ?? (state.active == control.id)
        let origin = session.startValue(control)
        let changed = v != origin
        GeometryReader { geo in
            let w = geo.size.width
            let a = position(origin) * w, b = position(v) * w
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5).fill(active ? Theme.accent.opacity(0.12) : Theme.raised)
                Rectangle().fill(Theme.accent.opacity(changed ? 0.32 : 0.18))
                    .frame(width: max(abs(b - a), 1)).offset(x: min(a, b))
                Rectangle().fill(Theme.ink.opacity(0.9)).frame(width: 2).padding(.vertical, 3).offset(x: b - 1)
                HStack(spacing: 6) {
                    Text(control.title).font(.system(size: 12)).foregroundStyle(Theme.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    if result != nil {
                        Text(control.group.title).font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary).lineLimit(1)
                    }
                    Button { if let result { result.choose() } else { typing = true } } label: {
                        Text(control.format(v)).font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(changed ? Theme.accent : Theme.inkSecondary).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help(result == nil ? "Type a value" : "\(control.title): drag sideways to adjust, click to go to it.")
                    .popover(isPresented: $typing) {
                        ValueField(control: control, session: session) { typing = false }.padding()
                    }
                }
                .padding(.horizontal, 9)
            }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                if active { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent, lineWidth: 1.5) }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2).onChanged { g in
                // A drag doesn't make the slider active: ← → should still move between
                // photos afterwards. A click does.
                if dragStart == nil { session.endStep(); dragStart = v }
                session.set(control, (dragStart ?? v) + Float(g.translation.width / max(w, 1)) * span * dragGain)
            }.onEnded { _ in dragStart = nil; session.endStep() })
            .onTapGesture {
                if let result { result.choose(); return }
                // One gesture, reading the click count, so a single click isn't held back
                // waiting to see if it's a double one.
                if NSApp.currentEvent?.clickCount ?? 1 >= 2 {
                    session.reset(control)
                } else {
                    state.press(control.id)
                    state.release(control.id)
                }
            }
        }
        .frame(height: Self.height)
        .id(control.id)
        .onHover { inside in
            if inside { state.hovered = control.id } else if state.hovered == control.id { state.hovered = nil }
        }
        .onAppear { installScrollMonitor() }
        .onDisappear {
            if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
            if state.hovered == control.id { state.hovered = nil }
        }
        .help(result == nil ? "\(control.title): drag sideways, or hover and press ↑ ↓. Double-click resets."
              : "\(control.title): drag sideways to adjust, click to go to it.")
        .accessibilityElement()
        .accessibilityLabel(control.title)
        .accessibilityValue(control.format(v))
        .accessibilityAdjustableAction { dir in
            session.set(control, v + (dir == .increment ? control.step : -control.step))
        }
    }

    /// Horizontal scrolling over the slider adjusts it; vertical scrolling is left alone.
    func installScrollMonitor() {
        guard scrollMonitor == nil else { return }
        let id = control.id
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [state] event in
            guard state.hovered == id else { return event }
            if event.phase == .began { session.endStep() }
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            guard abs(dx) > abs(dy) * 1.5, dx != 0 else { return event }
            let fine: Float = event.modifierFlags.contains(.option) ? 0.1 : 1
            // Trackpads report pixels, mice lines. Sideways to the right raises it.
            let delta = Float(event.hasPreciseScrollingDeltas ? -dx / 600 : -dx / 30)
            session.set(control, session.value(control) + delta * span * fine)
            return nil
        }
    }
}

// MARK: - Module headers

/// A module's slim header: its name in small caps, a power switch and a menu.
struct MacModuleHeader: View {
    let tool: ToolID
    let title: String
    let session: EditSession

    var body: some View {
        let on = session.isEnabled(tool)
        HStack(spacing: 8) {
            Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.8)
                .foregroundStyle(on ? Theme.inkSecondary : Theme.inkTertiary)
                .fixedSize() // One line: the rule beside it takes what's left.
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Button { session.apply(.switchModule(tool: tool, on: !on)) } label: {
                Image(systemName: "power").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(on ? Theme.accent : Theme.inkTertiary)
            }
            .buttonStyle(.plain)
            .help(on ? "Turn \(title) off" : "Turn \(title) on")
            Menu {
                Button("Reset \(title)") { session.apply(.resetModule(tool: tool)) }
                Button(on ? "Turn Off" : "Turn On") { session.apply(.switchModule(tool: tool, on: !on)) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.inkSecondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.top, 6).padding(.bottom, 1)
    }
}

/// A module's header and its sliders, dimmed while it's off. Nothing for one that isn't
/// on its page for this photo (`UsableTools`).
struct MacModule<Extra: View>: View {
    let tool: ToolID
    let title: String
    let session: EditSession
    var controls: [EditControl]
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        if session.tools.shows(tool) {
            VStack(alignment: .leading, spacing: 4) {
                MacModuleHeader(tool: tool, title: title, session: session)
                VStack(alignment: .leading, spacing: 4) {
                    extra()
                    ForEach(controls) { MacSlider(control: $0, session: session) }
                }
                .opacity(session.isEnabled(tool) ? 1 : 0.45)
            }
        }
    }
}

extension MacModule where Extra == EmptyView {
    init(tool: ToolID, title: String, session: EditSession, controls: [EditControl]) {
        self.init(tool: tool, title: title, session: session, controls: controls, extra: { EmptyView() })
    }
}

// MARK: - The inspector

/// The Mac's inspector: one group of tools at a time, a rail of groups on the edge, with
/// Edited (only what differs from the photo's start) first, and the search at the bottom
/// (`MacCommandBar`), under the active control's readout. ⌘0 shows Edited and ⌘1…⌘6 the
/// groups.
struct MacInspector: View {
    let session: EditSession
    /// The search: what it finds, best first, and doing what was chosen.
    let suggest: (String) -> [CommandSuggestion]
    let run: (EditCommand) -> Void
    @Environment(InspectorState.self) private var state
    @Environment(Library.self) private var library

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(state.page.title).font(.system(size: 15, weight: .bold))
                    Text(pageCaption).font(.caption).foregroundStyle(Theme.inkSecondary)
                }
                .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 2)
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) { page }
                            .editControls(library)
                            .environment(\.endStep, session.endStep)
                            .padding(.horizontal, 12).padding(.bottom, 16)
                    }
                    .onChange(of: state.scrollRequest) { _, request in
                        guard let request else { return }
                        state.scrollRequest = nil
                        // Once what it's in has opened (another page, the Mask group).
                        DispatchQueue.main.async {
                            withAnimation(.snappy) { scroller.scrollTo(request.control, anchor: request.centered ? .center : nil) }
                        }
                    }
                }
                Divider()
                if let control = state.active.flatMap(EditControls.control), session.tools.canAdjust(control) {
                    ActiveControlReadout(control: control, session: session).editControls(library)
                }
                // The search's box, which opens over what's above it.
                Color.clear.frame(height: MacCommandBar.boxHeight + 20)
            }
            .overlay { if state.commandBarOpen { dimmer } }
            .overlay(alignment: .bottom) {
                MacCommandBar(place: .panel(session), placeholder: "Find a tool", suggest: suggest, run: run)
                    .padding(10)
            }
            .animation(.snappy(duration: 0.18), value: state.commandBarOpen)
            .frame(maxWidth: .infinity)
            Divider()
            rail
        }
        .background(Theme.surface)
    }

    /// Over the tools while the search is open. A click on it closes the search.
    var dimmer: some View {
        Theme.canvas.opacity(0.65).contentShape(Rectangle())
            .onTapGesture { state.closeCommandBar() }
            .transition(.opacity)
            .accessibilityHidden(true)
    }

    var rail: some View {
        VStack(spacing: 4) {
            // Numbered as they all are, so that a page keeps its key.
            ForEach(Array(InspectorState.Page.all.enumerated()).filter { state.available.contains($0.element) }, id: \.element) { i, p in
                let selected = state.page == p
                Button { state.show(p) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: p.symbol).font(.system(size: p == .edited ? 9 : 14, weight: .medium))
                            .frame(height: 16)
                        Text(p == .group(.geometry) ? String(localized: "Geom", comment: "Short for Geometry, on a narrow tab") : p.title).font(.system(size: 8.5, weight: .semibold))
                    }
                    .frame(width: 38, height: 40)
                    .foregroundStyle(selected ? Theme.onAccent : (p == .edited ? Theme.accent : Theme.inkSecondary))
                    .background(selected ? Theme.accent : .clear, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .topTrailing) {
                        if case .group(let g) = p, groupChanged(g), !selected {
                            Circle().fill(Theme.accent).frame(width: 5, height: 5).padding(5)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(p == .edited ? "Edited: only what differs from the photo's start (⌘0)" : "\(p.title) (⌘\(i))")
            }
            Spacer()
        }
        .padding(.top, 12).padding(.horizontal, 5)
        .frame(width: 48)
        .background(Theme.canvas.opacity(0.5))
    }

    func groupChanged(_ g: ToolGroup) -> Bool {
        !session.changedControls(in: g).isEmpty
    }

    var pageCaption: String {
        switch state.page {
        case .edited:
            let n = session.changedControls().count
            return n == 0 ? String(localized: "nothing changed yet") : String(localized: "\(n) changes from the start")
        case .geometry:
            return String(localized: "C or ⌘6", comment: "The keys that open the Geometry tools")
        case .group(let g):
            return "⌘\((ToolGroup.allCases.firstIndex(of: g) ?? 0) + 1)"
        }
    }

    func controls(_ group: ToolGroup, _ tool: ToolID) -> [EditControl] {
        EditControls.controls(in: group).filter { $0.tool == tool && session.tools.shows($0) }
    }

    @ViewBuilder
    var page: some View {
        switch state.page {
        case .edited: editedPage
        case .group(.light): lightPage
        case .group(.tone): tonePage
        case .group(.color): colorPage
        case .group(.grade): gradePage
        case .group(.detail): detailPage
        case .group(.geometry): CropPanel(session: session).padding(.top, 8)
        }
    }

    // MARK: Pages

    var editedPage: some View {
        let changed = session.changedControls()
        let byModule = Dictionary(grouping: changed, by: \.tool)
        let order = changed.map(\.tool).reduce(into: [ToolID]()) { if !$0.contains($1) { $0.append($1) } }
        return VStack(alignment: .leading, spacing: 8) {
            if changed.isEmpty {
                Text("Nothing differs from where this photo started. Changes show up here as you make them, each still a slider.")
                    .font(.callout).foregroundStyle(Theme.inkSecondary).padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(order, id: \.self) { tool in
                let cs = byModule[tool] ?? []
                MacModule(tool: tool, title: cs.first?.moduleName ?? tool.rawValue, session: session, controls: cs)
            }
        }
    }

    var lightPage: some View {
        let exposure = controls(.light, ExposureModule.tool), sigmoid = controls(.light, SigmoidModule.tool)
        return VStack(alignment: .leading, spacing: 8) {
            MacModule(tool: ExposureModule.tool, title: ExposureModule.displayName, session: session, controls: exposure) {
                EmptyView()
            }
            Toggle("Undo camera exposure compensation", isOn: binding(session, ExposureModule.self, \.compensateExposureBias))
                .font(.system(size: 12)).toggleStyle(.checkbox)
            MacModule(tool: HighlightsShadowsModule.tool, title: HighlightsShadowsModule.displayName, session: session,
                      controls: controls(.light, HighlightsShadowsModule.tool))
            MacModule(tool: SigmoidModule.tool, title: SigmoidModule.displayName, session: session, controls: sigmoid)
        }
    }

    var tonePage: some View {
        @Bindable var state = state
        let zones = EditControls.zones
        return VStack(alignment: .leading, spacing: 8) {
            MacModule(tool: ToneEqualizerModule.tool, title: ToneEqualizerModule.displayName, session: session,
                      controls: []) {
                ZoneEqualizer(gains: binding(session, ToneEqualizerModule.self, \.gains),
                              labels: ["−8", "−7", "−6", "−5", "−4", "−3", "−2", "−1", "0 EV"],
                              pressed: { state.press(zones[$0].id) }, released: { state.release(zones[$0].id) },
                              reset: { session.reset(zones[$0]) })
                    .frame(height: 170)
                    .overlay {
                        // A column for each fader, as wide as its own: the active one's
                        // outline, and where to scroll to.
                        HStack(spacing: 0) {
                            ForEach(zones) { zone in
                                RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent, lineWidth: 1.5)
                                    .opacity(state.active == zone.id ? 1 : 0).id(zone.id)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                    .accessibilityRepresentation { AccessibleSliders(controls: zones, session: session) }
                HStack { Text("Darker"); Spacer(); Text("Brighter") }
                    .font(.caption2).foregroundStyle(Theme.inkSecondary)
                DisclosureGroup("Mask", isExpanded: $state.maskOpen) {
                    VStack(spacing: 4) { ForEach(EditControls.mask) { MacSlider(control: $0, session: session) } }.padding(.top, 4)
                }
                .font(.system(size: 12))
            }
            MacModule(tool: LocalContrastModule.tool, title: LocalContrastModule.displayName, session: session,
                      controls: controls(.tone, LocalContrastModule.tool))
        }
    }

    var colorPage: some View {
        let cal = controls(.color, ColorCalibrationModule.tool)
        return VStack(alignment: .leading, spacing: 8) {
            MacModule(tool: ColorCalibrationModule.tool, title: String(localized: "White Balance"), session: session, controls: cal) {
                let asShot = session.settings(ColorCalibrationModule.self).isAsShot
                Button {
                    var m = session.settings(ColorCalibrationModule.self)
                    m.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
                    session.update(m)
                } label: {
                    Label("As Shot", systemImage: asShot ? "checkmark.circle.fill" : "camera").font(.system(size: 12))
                }
                .buttonStyle(.bordered).controlSize(.small)
            }
            MacColorMixer(session: session)
        }
    }

    var gradePage: some View {
        MacModule(tool: ColorBalanceRGBModule.tool, title: ColorBalanceRGBModule.displayName, session: session,
                  controls: EditControls.gradeSliders) {
            HStack(alignment: .top, spacing: 10) {
                MacWheel(title: "Shadows", wheel: EditControls.shadowsWheel, session: session)
                MacWheel(title: "Midtones", wheel: EditControls.midtonesWheel, session: session)
                MacWheel(title: "Highlights", wheel: EditControls.highlightsWheel, session: session)
            }
            .padding(.vertical, 4)
        }
    }

    var detailPage: some View {
        let denoise = controls(.detail, DenoiseModule.tool)
        let sharpen = controls(.detail, SharpenModule.tool)
        return VStack(alignment: .leading, spacing: 8) {
            if !denoise.isEmpty {
                MacModule(tool: DenoiseModule.tool, title: DenoiseModule.displayName, session: session, controls: denoise)
            }
            MacModule(tool: SharpenModule.tool, title: SharpenModule.displayName, session: session, controls: sharpen)
            if session.isSceneReferred { LensPanel(session: session).padding(.top, 6) }
        }
    }
}

/// A grading wheel, with its hue and strength as numbers under it. Either can be the
/// active control: pressing the wheel takes the hue, unless its strength is active already,
/// and a click on a number takes that one. The number is lit, and the wheel has a ring.
struct MacWheel: View {
    let title: LocalizedStringResource
    let wheel: EditControls.Wheel
    let session: EditSession
    @Environment(InspectorState.self) private var state

    var body: some View {
        let active = state.active == wheel.hue.id || state.active == wheel.strength.id
        VStack(spacing: 3) {
            ColorWheel(title: title, hue: value(wheel.hue), chroma: value(wheel.strength),
                       pressed: { if state.active != wheel.strength.id { state.press(wheel.hue.id) } },
                       released: { if let id = state.active { state.release(id) } })
                .overlay(alignment: .top) {
                    Circle().strokeBorder(Theme.accent, lineWidth: 1.5).aspectRatio(1, contentMode: .fit)
                        .padding(-3).opacity(active ? 1 : 0).allowsHitTesting(false)
                }
            HStack(spacing: 2) {
                number(wheel.hue)
                number(wheel.strength)
            }
        }
        .accessibilityRepresentation { AccessibleSliders(controls: [wheel.hue, wheel.strength], session: session) }
    }

    func value(_ control: EditControl) -> Binding<Float> {
        Binding(get: { session.value(control) }, set: { session.set(control, $0) })
    }

    func number(_ control: EditControl) -> some View {
        let active = state.active == control.id
        return Button { state.press(control.id) } label: {
            Text(control.format(session.value(control))).font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(active ? Theme.accent : Theme.inkSecondary).lineLimit(1).fixedSize()
                .padding(.horizontal, 4).padding(.vertical, 2)
                .background(active ? Theme.accent.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(control.title)
        .id(control.id)
    }
}

/// What VoiceOver finds in place of controls drawn as one picture (the faders, a wheel):
/// a slider for each.
struct AccessibleSliders: View {
    let controls: [EditControl]
    let session: EditSession

    var body: some View {
        ForEach(controls) { c in
            Text(c.title)
                .accessibilityElement()
                .accessibilityLabel(c.title)
                .accessibilityValue(c.format(session.value(c)))
                .accessibilityAdjustableAction { session.set(c, c.stepped(session.value(c), by: $0 == .increment ? c.step : -c.step)) }
        }
    }
}

/// The colour mixer on the Mac: eight swatches, and the chosen one's three sliders.
struct MacColorMixer: View {
    let session: EditSession
    @Environment(InspectorState.self) private var state

    var body: some View {
        let node = state.mixerColor
        let m = session.settings(ColorEqualizerModule.self)
        MacModule(tool: ColorEqualizerModule.tool, title: ColorEqualizerModule.displayName, session: session,
                  controls: EditControls.mixer(color: node)) {
            HStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { i in
                    Button { state.mixerColor = i } label: {
                        ZStack {
                            Circle().fill(ColorMixerSection.swatch(i, hueShift: m.hueShift)).frame(width: 20, height: 20)
                            if node == i { Circle().strokeBorder(Theme.ink, lineWidth: 2).frame(width: 27, height: 27) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .overlay(alignment: .bottom) {
                            Circle().fill(Theme.accent).frame(width: 4, height: 4).opacity(m.isChanged(node: i) ? 1 : 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(ColorEqualizerModule.nodeNames[i])
                }
            }
        }
    }
}
