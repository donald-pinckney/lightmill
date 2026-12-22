import AppKit
import LightmillCore
import SwiftUI

/// What the Mac's Develop view shares between the inspector, the command palette and the
/// keyboard: the page showing, and the active and hovered controls.
@MainActor @Observable
final class InspectorState {
    typealias Page = InspectorPages.Page

    /// The page showing (remembered between launches) and Find.
    private var pages = InspectorPages(page: .from(UserDefaults.standard.string(forKey: "inspector.page") ?? "Light")) {
        didSet {
            if pages.page != oldValue.page { UserDefaults.standard.set(pages.page.key, forKey: "inspector.page") }
            // Geometry has no sliders: let go of another page's, so ← → move between photos.
            if pages.isCropping, !oldValue.isCropping { active = nil }
        }
    }
    var page: Page { pages.page }
    /// Find, at the top of the inspector.
    var find: String {
        get { pages.find }
        set { pages.find = newValue }
    }
    /// The Geometry page is showing, so the photo shows the crop's frame.
    var isCropping: Bool { pages.isCropping }
    func show(_ page: Page) { pages.show(page) }
    /// C: to Geometry, and back.
    func toggleCropping() { pages.toggleCropping() }

    /// The control the keyboard adjusts (← →), highlighted and kept in view.
    var active: String?
    /// The control under the pointer: ↑ ↓ adjust it, as in Lightroom.
    var hovered: String?
    var commandBarOpen = false
    var commandText = ""
    /// The control whose value field should open (= on the active control).
    var typing: String?
    /// The controls on the page showing, top to bottom, for ↑ ↓ between them.
    var visibleControls: [String] = []
    /// Copy or Paste Edit asked for from the menu while Develop is open: Develop does it
    /// through its session.
    enum EditRequest { case copy, paste }
    var editRequest: EditRequest?
    /// Bumped when Find lets go of the keyboard (Esc, Return): Develop takes it back.
    var keyboardReturned = 0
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
    let control: EditControl
    let session: EditSession
    @Environment(InspectorState.self) private var state
    @State private var dragStart: Float?
    @State private var typing = false
    @State private var typed = ""
    @State private var scrollMonitor: Any?

    var value: Float { session.value(control) }
    var span: Float { control.range.upperBound - control.range.lowerBound }

    func position(_ v: Float) -> CGFloat {
        CGFloat((min(max(v, control.range.lowerBound), control.range.upperBound) - control.range.lowerBound) / span)
    }

    var body: some View {
        let v = value
        let active = state.active == control.id
        let origin = session.startValue(control)
        let changed = abs(v - origin) > 1e-6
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
                    Button { typed = control.display.shown(v).formatted(.number.precision(.fractionLength(0...3))); typing = true } label: {
                        Text(control.format(v)).font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(changed ? Theme.accent : Theme.inkSecondary).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .help("Type a value")
                    .popover(isPresented: $typing) {
                        TextField(control.title, text: $typed)
                            .textFieldStyle(.roundedBorder).frame(width: 150).padding()
                            .onSubmit {
                                if let n = Float(typed.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")) {
                                    session.set(control, control.display.stored(n))
                                }
                                typing = false
                            }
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
                if dragStart == nil { dragStart = v }
                let flags = NSEvent.modifierFlags
                let gain: Float = flags.contains(.option) ? 0.1 : flags.contains(.shift) ? 4 : 1
                session.set(control, (dragStart ?? v) + Float(g.translation.width / max(w, 1)) * span * gain)
            }.onEnded { _ in dragStart = nil })
            .onTapGesture {
                // One gesture, reading the click count, so a single click isn't held back
                // waiting to see if it's a double one.
                if NSApp.currentEvent?.clickCount ?? 1 >= 2 {
                    session.set(control, session.startValue(control))
                } else {
                    state.active = control.id
                }
            }
        }
        .frame(height: 22)
        .id(control.id)
        .onHover { inside in
            if inside { state.hovered = control.id } else if state.hovered == control.id { state.hovered = nil }
        }
        .onAppear { installScrollMonitor() }
        .onChange(of: state.typing) { _, id in
            guard id == control.id else { return }
            state.typing = nil
            typed = control.display.shown(value).formatted(.number.precision(.fractionLength(0...3)))
            typing = true
        }
        .onDisappear {
            if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }
            if state.hovered == control.id { state.hovered = nil }
        }
        .help("\(control.title): drag sideways, or hover and press ↑ ↓. Double-click resets.")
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
    let operation: String
    let title: String
    let session: EditSession

    var body: some View {
        let on = session.isEnabled(operation)
        HStack(spacing: 8) {
            Text(title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.8)
                .foregroundStyle(on ? Theme.inkSecondary : Theme.inkTertiary)
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Button { session.apply([.switchModule(operation: operation, on: !on)]) } label: {
                Image(systemName: "power").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(on ? Theme.accent : Theme.inkTertiary)
            }
            .buttonStyle(.plain)
            .help(on ? "Turn \(title) off" : "Turn \(title) on")
            Menu {
                Button("Reset \(title)") { session.apply([.resetModule(operation: operation)]) }
                Button(on ? "Turn Off" : "Turn On") { session.apply([.switchModule(operation: operation, on: !on)]) }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.inkSecondary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        .padding(.top, 6).padding(.bottom, 1)
    }
}

/// A module's header and its sliders, dimmed while it's off.
struct MacModule<Extra: View>: View {
    let operation: String
    let title: String
    let session: EditSession
    var controls: [EditControl]
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MacModuleHeader(operation: operation, title: title, session: session)
            VStack(alignment: .leading, spacing: 4) {
                extra()
                ForEach(controls) { MacSlider(control: $0, session: session) }
            }
            .opacity(session.isEnabled(operation) ? 1 : 0.45)
        }
    }
}

extension MacModule where Extra == EmptyView {
    init(operation: String, title: String, session: EditSession, controls: [EditControl]) {
        self.init(operation: operation, title: title, session: session, controls: controls, extra: { EmptyView() })
    }
}

// MARK: - The inspector

/// The Mac's inspector: Find at the top, one group of tools at a time, and a rail of
/// groups on the edge, with Edited (only what differs from the photo's start) first.
/// ⌘0 shows Edited and ⌘1…⌘6 the groups.
struct MacInspector: View {
    let session: EditSession
    @Environment(InspectorState.self) private var state
    @Environment(Library.self) private var library
    @FocusState private var findFocused: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                findField
                if state.find.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(state.page.title).font(.system(size: 15, weight: .bold))
                        Text(pageCaption).font(.caption).foregroundStyle(Theme.inkSecondary)
                    }
                    .padding(.horizontal, 14).padding(.top, 4).padding(.bottom, 2)
                }
                ScrollViewReader { scroller in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) { page }
                            .padding(.horizontal, 12).padding(.bottom, 16)
                    }
                    .onChange(of: state.active) { _, id in
                        if let id { withAnimation(.snappy) { scroller.scrollTo(id, anchor: .center) } }
                    }
                }
            }
            .frame(maxWidth: .infinity)
            Divider()
            rail
        }
        .background(Theme.surface)
    }

    var findField: some View {
        @Bindable var state = state
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSecondary).font(.system(size: 12))
            TextField("Find a tool", text: $state.find)
                .textFieldStyle(.plain).font(.system(size: 12.5))
                .focused($findFocused)
                .onSubmit {
                    // Return goes to the best match: it becomes the active control, and the
                    // keyboard nudges it.
                    if let first = state.visibleControls.first { state.active = first }
                    findFocused = false
                    state.keyboardReturned += 1
                }
                // Esc: the text field's editor takes the key before onKeyPress sees it, but
                // passes it on as the exit command.
                .onExitCommand { state.find = ""; findFocused = false; state.keyboardReturned += 1 }
            if !state.find.isEmpty {
                Button { state.find = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkTertiary) }
                    .buttonStyle(.plain)
            } else {
                Text("⌘K").font(.system(size: 10.5)).foregroundStyle(Theme.inkSecondary)
                    .padding(.horizontal, 4).overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.hairlineStrong))
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 6)
        .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(findFocused ? Theme.accent : Theme.hairlineStrong))
        .padding(12)
    }

    var rail: some View {
        VStack(spacing: 4) {
            ForEach(Array(InspectorState.Page.all.enumerated()), id: \.element) { i, p in
                let selected = state.page == p && state.find.isEmpty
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
        !session.history.changedControls(from: session.start, controls: EditControls.controls(in: g)).isEmpty
    }

    var pageCaption: String {
        switch state.page {
        case .edited:
            let n = session.history.changedControls(from: session.start).count
            return n == 0 ? String(localized: "nothing changed yet") : String(localized: "\(n) changes from the start")
        case .geometry:
            return String(localized: "C or ⌘6", comment: "The keys that open the Geometry tools")
        case .group(let g):
            return "⌘\((ToolGroup.allCases.firstIndex(of: g) ?? 0) + 1)"
        }
    }

    /// The controls a list shows, for ↑ ↓ between them.
    func visible(_ ids: [String]) {
        if state.visibleControls != ids { state.visibleControls = ids }
    }

    func controls(_ group: ToolGroup, _ operation: String) -> [EditControl] {
        EditControls.controls(in: group).filter { $0.operation == operation }
    }

    @ViewBuilder
    var page: some View {
        if !state.find.isEmpty {
            findResults
        } else {
            switch state.page {
            case .edited: editedPage
            case .group(.light): lightPage
            case .group(.tone): tonePage
            case .group(.color): colorPage
            case .group(.grade): gradePage
            case .group(.detail): detailPage
            case .group(.geometry): CropPanel(session: session).padding(.top, 8).onAppear { visible([]) }
            }
        }
    }

    // MARK: Pages

    var findResults: some View {
        let found = EditControls.all
            .map { ($0, CommandPalette.score(state.find, $0.searchNames)) }
            .filter { $0.1 > 0 && (session.isSceneReferred || !$0.0.rawOnly) }
            .sorted { $0.1 > $1.1 }.prefix(14).map(\.0)
        return VStack(alignment: .leading, spacing: 4) {
            if found.isEmpty {
                Text("No tool called that. ⌘K also finds modules and actions.")
                    .font(.caption).foregroundStyle(Theme.inkSecondary).padding(.top, 8)
            }
            ForEach(found) { c in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(c.group.title) · \(c.moduleName)").font(.system(size: 10)).foregroundStyle(Theme.inkTertiary)
                    MacSlider(control: c, session: session)
                }
            }
        }
        .onAppear { visible(found.map(\.id)) }
        .onChange(of: state.find) { visible(found.map(\.id)) }
    }

    var editedPage: some View {
        let changed = session.history.changedControls(from: session.start)
        let byModule = Dictionary(grouping: changed, by: \.operation)
        let order = changed.map(\.operation).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return VStack(alignment: .leading, spacing: 8) {
            if changed.isEmpty {
                Text("Nothing differs from where this photo started. Changes show up here as you make them, each still a slider.")
                    .font(.callout).foregroundStyle(Theme.inkSecondary).padding(.top, 8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(order, id: \.self) { op in
                let cs = byModule[op] ?? []
                MacModule(operation: op, title: cs.first?.moduleName ?? op, session: session, controls: cs)
            }
        }
        .onAppear { visible(changed.map(\.id)) }
        .onChange(of: changed.map(\.id)) { _, ids in visible(ids) }
    }

    var lightPage: some View {
        let exposure = controls(.light, ExposureModule.operation), sigmoid = controls(.light, SigmoidModule.operation)
        return VStack(alignment: .leading, spacing: 8) {
            MacModule(operation: ExposureModule.operation, title: ExposureModule.displayName, session: session, controls: exposure) {
                EmptyView()
            }
            Toggle("Undo camera exposure compensation", isOn: binding(session, ExposureModule.self, \.compensateExposureBias))
                .font(.system(size: 12)).toggleStyle(.checkbox)
            MacModule(operation: SigmoidModule.operation, title: SigmoidModule.displayName, session: session, controls: sigmoid)
        }
        .onAppear { visible((exposure + sigmoid).map(\.id)) }
    }

    var tonePage: some View {
        let zones = controls(.tone, ToneEqualizerModule.operation)
        let mask = zones.filter { !$0.id.contains(".zone") }, gains = zones.filter { $0.id.contains(".zone") }
        let local = controls(.tone, LocalContrastModule.operation)
        return VStack(alignment: .leading, spacing: 8) {
            MacModule(operation: ToneEqualizerModule.operation, title: ToneEqualizerModule.displayName, session: session,
                      controls: []) {
                ZoneEqualizer(gains: binding(session, ToneEqualizerModule.self, \.gains),
                              labels: ["−8", "−7", "−6", "−5", "−4", "−3", "−2", "−1", "0 EV"])
                    .frame(height: 170)
                HStack { Text("Shadows"); Spacer(); Text("Highlights") }
                    .font(.caption2).foregroundStyle(Theme.inkSecondary)
                DisclosureGroup("Zones as sliders") {
                    VStack(spacing: 4) { ForEach(gains) { MacSlider(control: $0, session: session) } }.padding(.top, 4)
                }
                .font(.system(size: 12))
                DisclosureGroup("Mask") {
                    VStack(spacing: 4) { ForEach(mask) { MacSlider(control: $0, session: session) } }.padding(.top, 4)
                }
                .font(.system(size: 12))
            }
            MacModule(operation: LocalContrastModule.operation, title: LocalContrastModule.displayName, session: session, controls: local)
        }
        .onAppear { visible((gains + mask + local).map(\.id)) }
    }

    var colorPage: some View {
        let cal = controls(.color, ColorCalibrationModule.operation)
        return VStack(alignment: .leading, spacing: 8) {
            MacModule(operation: ColorCalibrationModule.operation, title: String(localized: "White Balance"), session: session, controls: cal) {
                let asShot = session.settings(ColorCalibrationModule.self).illuminant == ColorCalibrationModule.Illuminant.asShot.rawValue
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
        let all = controls(.grade, ColorBalanceRGBModule.operation)
        let wheels = all.filter { $0.id.hasSuffix("Hue") || $0.id.hasSuffix("Chroma") }
        let rest = all.filter { !wheels.map(\.id).contains($0.id) }
        return VStack(alignment: .leading, spacing: 8) {
            MacModule(operation: ColorBalanceRGBModule.operation, title: ColorBalanceRGBModule.displayName, session: session,
                      controls: rest) {
                HStack(spacing: 10) {
                    wheel("Shadows", \.shadows)
                    wheel("Midtones", \.midtones)
                    wheel("Highlights", \.highlights)
                }
                .padding(.vertical, 4)
                DisclosureGroup("Wheels as sliders") {
                    VStack(spacing: 4) { ForEach(wheels) { MacSlider(control: $0, session: session) } }.padding(.top, 4)
                }
                .font(.system(size: 12))
            }
        }
        .onAppear { visible((rest + wheels).map(\.id)) }
    }

    func wheel(_ title: LocalizedStringResource, _ kp: WritableKeyPath<ColorBalanceRGBModule, ColorBalanceRGBModule.Wheel>) -> some View {
        ColorWheel(title: title,
                   hue: binding(session, ColorBalanceRGBModule.self, kp.appending(path: \.hue)),
                   chroma: binding(session, ColorBalanceRGBModule.self, kp.appending(path: \.chroma)))
    }

    var detailPage: some View {
        let denoise = session.isSceneReferred ? controls(.detail, DenoiseModule.operation) : []
        let sharpen = controls(.detail, SharpenModule.operation)
        return VStack(alignment: .leading, spacing: 8) {
            if !denoise.isEmpty {
                MacModule(operation: DenoiseModule.operation, title: DenoiseModule.displayName, session: session, controls: denoise)
            }
            MacModule(operation: SharpenModule.operation, title: SharpenModule.displayName, session: session, controls: sharpen)
            if session.isSceneReferred { LensPanel(session: session).padding(.top, 6) }
        }
        .onAppear { visible((denoise + sharpen).map(\.id)) }
    }
}

/// The colour mixer on the Mac: eight swatches, and the chosen one's three sliders.
struct MacColorMixer: View {
    let session: EditSession
    @Environment(InspectorState.self) private var state
    @State private var node = 0

    var body: some View {
        let m = session.settings(ColorEqualizerModule.self)
        let mine = EditControls.controls(of: ColorEqualizerModule.operation)
            .filter { $0.id.hasSuffix("\(node)") }
        MacModule(operation: ColorEqualizerModule.operation, title: ColorEqualizerModule.displayName, session: session,
                  controls: mine) {
            HStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { i in
                    Button { node = i } label: {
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
        // A control chosen elsewhere (Find, the palette) brings its colour up.
        .onChange(of: state.active) { _, id in
            if let id, id.hasPrefix(ColorEqualizerModule.operation + "."), let n = Int(String(id.last ?? "0")) { node = n }
        }
        .onAppear { state.visibleControls = [EditControls.temperature.id] + mine.map(\.id) }
        .onChange(of: node) { state.visibleControls = [EditControls.temperature.id] + mine.map(\.id) }
    }
}
