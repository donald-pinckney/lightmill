import SwiftUI
import LightmillApple
import LightmillCore
#if os(macOS)
import AppKit
#endif

/// A control row: its name and value over a compact ruler dial (`RulerDial`). Dragging
/// sideways grows the dial to full size, with haptic detents, and shows the value over
/// the photo; it shrinks back when let go. A drag that starts up or down scrolls instead.
/// - double-tap the dial to reset;
/// - tap the value to type an exact number;
/// - the value turns accent when it differs from the default;
/// - in the editor, tap the name to bring the dial forward on its own;
/// - on Mac, scroll over it to nudge (⌥ for fine).
struct LightmillSlider: View {
    let title: LocalizedStringResource
    @Binding var value: Float
    let range: ClosedRange<Float>
    var defaultValue: Float = 0
    var format: (Float) -> String = { Formats.number($0, digits: 2, signed: true) }
    /// A colour strip under the ruler (e.g. temperature).
    var track: [Color]? = nil

    @Environment(\.focusControl) private var focusControl
    @Environment(\.adjusting) private var adjusting
    @State private var active = false
    @State private var editing = false
    @State private var typed = ""
    #if os(macOS)
    @State private var hovering = false
    @State private var scrollMonitor: Any?
    #endif

    var span: Float { range.upperBound - range.lowerBound }

    func set(_ v: Float) { value = min(max(v, range.lowerBound), range.upperBound) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                if let focusControl {
                    Button {
                        focusControl(focused)
                    } label: {
                        Text(title).font(.subheadline).foregroundStyle(Theme.ink)
                            .padding(.vertical, 2).padding(.trailing, 12)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Shows the dial on its own"))
                } else {
                    Text(title).font(.subheadline).foregroundStyle(Theme.ink)
                }
                Spacer()
                if value != defaultValue {
                    // Back to the default in one tap (double-tapping the dial does too).
                    Button {
                        value = defaultValue
                        #if os(iOS)
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        #endif
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.inkSecondary)
                            .frame(width: 30, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reset \(title)")
                    .transition(.opacity)
                }
                #if os(macOS)
                // On a Mac, click the value to type one.
                Button { typed = String(format: "%.3g", value); editing = true } label: { valueText }
                    .buttonStyle(.plain)
                    .popover(isPresented: $editing) {
                        TextField(String(localized: title), text: $typed)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 140)
                            .padding()
                            .onSubmit {
                                if let v = Float(typed.replacingOccurrences(of: ",", with: ".")) { set(v) }
                                editing = false
                            }
                    }
                #else
                // On a phone a popover is a whole screen for one field; the value brings
                // the dial forward instead, like the name.
                if let focusControl {
                    Button { focusControl(focused) } label: { valueText }
                        .buttonStyle(.plain)
                } else {
                    valueText
                }
                #endif
            }
            RulerDial(value: $value, range: range, defaultValue: defaultValue, track: track, compact: true,
                      onEditing: { on in
                          active = on
                          adjusting?(on ? label : nil)
                      })
                .frame(height: Self.dialHeight)
        }
        .padding(.vertical, 3)
        .onChange(of: value) { if active { adjusting?(label) } }
        #if os(macOS)
        .onHover { hovering = $0 }
        .onAppear {
            scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
                guard hovering else { return event }
                let fine: Float = event.modifierFlags.contains(.option) ? 0.1 : 1
                // Precise devices (trackpads) report pixels; mice report lines.
                let delta = Float(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 400 : event.scrollingDeltaY / 40)
                set(value + delta * span * fine)
                return nil
            }
        }
        .onDisappear { if let m = scrollMonitor { NSEvent.removeMonitor(m) } }
        #endif
        .accessibilityElement()
        .accessibilityLabel(Text(title))
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { dir in
            set(value + (dir == .increment ? span / 50 : -span / 50))
        }
        .accessibilityAction(named: "Reset") { value = defaultValue }
    }

    var label: String { "\(String(localized: title).localizedUppercase)  \(format(value))" }

    var valueText: some View {
        Text(format(value))
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(value != defaultValue ? Theme.accent : Theme.inkSecondary)
            .padding(.vertical, 2).padding(.leading, 8)
            .contentShape(Rectangle())
    }

    /// This control, to bring forward as a dial.
    var focused: FocusedControl {
        FocusedControl(title: title, value: $value, range: range, defaultValue: defaultValue, format: format)
    }

    /// The dial's height, the same at rest and while held: it grows inside it, so the
    /// rows around it never move.
    #if os(macOS)
    static let dialHeight: CGFloat = 28
    #else
    static let dialHeight: CGFloat = 36
    #endif
}

#if os(macOS)
/// How much faster than the pointer a drag moves a control: ⌥ fine, ⇧ coarse.
@MainActor var dragGain: Float {
    let flags = NSEvent.modifierFlags
    return flags.contains(.option) ? 0.1 : flags.contains(.shift) ? 4 : 1
}
#endif

/// The tone equalizer's nine zones as vertical faders. It fills the height it's given,
/// thumbs and labels included.
/// - By touch, a fader goes where it's touched; dragging across several in one stroke
///   paints a curve, and double-tapping one zeroes it.
/// - With the mouse, pressing a fader chooses it without moving it. Dragging moves that one
///   from where it was (`FaderDrag`; ⌥ fine, ⇧ coarse), and double-clicking resets it.
struct ZoneEqualizer: View {
    @Binding var gains: [Float]
    var range: ClosedRange<Float> = -2...2
    let labels: [String]
    @Environment(\.endStep) private var endStep
    #if os(macOS)
    /// A fader was pressed, right as it is; let go of; and double-clicked.
    var pressed: (Int) -> Void = { _ in }
    var released: (Int) -> Void = { _ in }
    var reset: (Int) -> Void = { _ in }

    private struct Press { var fader: Int; var clicks: Int; var drag: FaderDrag }
    @State private var press: Press?
    /// False again also when the system takes the drag away, which ends it without
    /// `onEnded`: the next press must be a new one.
    @GestureState private var isDown = false
    #endif

    private static let labelHeight: CGFloat = 14, labelGap: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let n = gains.count
            let colW = geo.size.width / CGFloat(n)
            let h = max(geo.size.height - Self.labelHeight - Self.labelGap, 0)
            let track = FaderTrack(height: h, thumb: 22, range: range)
            ZStack(alignment: .topLeading) {
                // Zero line.
                Rectangle().fill(.secondary.opacity(0.4)).frame(height: 1).offset(y: track.position(of: 0) - 0.5)
                ForEach(0..<n, id: \.self) { i in
                    VStack(spacing: Self.labelGap) {
                        ZStack(alignment: .top) {
                            RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15))
                            Circle().fill(.white).shadow(radius: 1.5).frame(width: track.thumb, height: track.thumb)
                                .offset(y: track.position(of: gains[i]) - track.thumb / 2)
                        }
                        .frame(height: h)
                        Text(labels[i]).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                            .frame(height: Self.labelHeight)
                    }
                    .frame(width: colW - 6)
                    .offset(x: CGFloat(i) * colW + 3)
                    #if os(iOS)
                    .onTapGesture(count: 2) { gains[i] = 0 }
                    #endif
                }
            }
            .contentShape(Rectangle())
            #if os(macOS)
            // One gesture for a press, a drag and a double click, so none waits for another.
            .gesture(DragGesture(minimumDistance: 0).updating($isDown) { _, down, _ in down = true }.onChanged { g in
                if press == nil {
                    let i = min(max(Int(g.startLocation.x / colW), 0), n - 1)
                    let event = NSApp.currentEvent
                    press = Press(fader: i, clicks: event?.type == .leftMouseDown ? event?.clickCount ?? 1 : 1,
                                  drag: FaderDrag(track: track, start: gains[i]))
                    endStep?()
                    pressed(i)
                }
                guard let i = press?.fader, let v = press?.drag.value(draggedBy: g.translation.height, gain: dragGain) else { return }
                gains[i] = v
            }.onEnded { _ in
                if let press, press.clicks >= 2, !press.drag.isMoving { reset(press.fader) }
                letGo()
            })
            .onChange(of: isDown) { _, down in if !down { letGo() } }
            #else
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let i = min(max(Int(g.location.x / colW), 0), n - 1)
                gains[i] = (track.value(at: g.location.y) * 20).rounded() / 20  // 0.05 EV steps
            }.onEnded { _ in endStep?() })
            #endif
        }
    }
}

#if os(macOS)
extension ZoneEqualizer {
    private func letGo() {
        guard let i = press?.fader else { return }
        press = nil
        endStep?()
        released(i)
    }
}
#endif

/// A colour wheel for grading: the puck's angle is the hue, its distance from the centre
/// the strength, and the colour under it the one it adds (`GradingWheel`). Double-tap to
/// clear.
struct ColorWheel: View {
    let title: LocalizedStringResource
    @Binding var hue: Float      // degrees
    @Binding var chroma: Float   // 0…maxChroma
    var maxChroma: Float = 0.5
    /// The wheel is held (from the press on, and as it's dragged), and let go of.
    var pressed: () -> Void = {}
    var released: () -> Void = {}
    @Environment(\.endStep) private var endStep

    private static let drawing = try? PhotoWriter.cgImage(GradingWheel.image(size: 256), space: .sRGB)

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let r = min(geo.size.width, geo.size.height) / 2
                let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
                let puck = GradingWheel.point(hue: hue, strength: chroma / maxChroma)
                ZStack {
                    if let drawing = Self.drawing {
                        Image(decorative: drawing, scale: 1).resizable()
                            .frame(width: 2 * r, height: 2 * r).clipShape(Circle())
                    }
                    Circle().stroke(.white, lineWidth: 2).shadow(radius: 1).frame(width: 20, height: 20)
                        .position(x: c.x + CGFloat(puck.x) * r, y: c.y + CGFloat(puck.y) * r)
                }
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    pressed()
                    let tint = GradingWheel.tint(at: SIMD2(Float((g.location.x - c.x) / r), Float((g.location.y - c.y) / r)))
                    hue = tint.hue
                    chroma = tint.strength * maxChroma
                }.onEnded { _ in endStep?(); released() })
                .onTapGesture(count: 2) { chroma = 0 }
            }
            .aspectRatio(1, contentMode: .fit)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }
}
