import LightmillCore
import SwiftUI
#if canImport(UIKit)
import UIKit
import UIKit.UIGestureRecognizerSubclass
#endif

/// A precise horizontal dial: a ruler slides under a fixed centre line, as in Photos'
/// adjustments. Drag sideways to change the value (drag left to raise it); each minor tick
/// is one `tick` of value, so precision is set by the ruler, not the screen width. Major
/// ticks fall on round values. Haptic detents at major ticks and at the default;
/// double-tap to go back to the default. A drag that starts mostly up or down is left to
/// the scroll view around it.
///
/// A `compact` dial rests with short, quiet ticks and grows to the full dial while held.
/// It grows inside its own frame, so nothing around it moves.
struct RulerDial: View {
    @Binding var value: Float
    let range: ClosedRange<Float>
    var defaultValue: Float = 0
    /// Value per minor tick; nil picks a round one for the range.
    var tick: Float? = nil
    var majorEvery = 5
    /// Points between minor ticks.
    var spacing: CGFloat = 9
    /// A colour strip under the ruler (light temperature, say), left to right over the range.
    var track: [Color]? = nil
    /// Small ticks at rest; the full dial while held.
    var compact = false
    /// Called when a drag starts and ends.
    var onEditing: (Bool) -> Void = { _ in }

    @Environment(\.endStep) private var endStep
    @State private var held = false
    @State private var dragStart: Float?
    @State private var lastDetent: Int?
    #if os(macOS)
    @State private var axis: Axis?
    @State private var lockX: CGFloat = 0
    #endif

    var step: Float { tick ?? Self.niceTick(for: range) }

    /// A round tick for about 60 ticks across the range: 1, 2 or 5 times a power of ten.
    static func niceTick(for range: ClosedRange<Float>) -> Float {
        let raw = (range.upperBound - range.lowerBound) / 60
        let p = powf(10, floorf(log10f(raw)))
        for m: Float in [1, 2, 5, 10] where raw <= m * p { return m * p }
        return 10 * p
    }

    func set(_ v: Float) {
        let clamped = min(max(v, range.lowerBound), range.upperBound)
        // Snap gently to the default when close, so zero is easy to find.
        let snapped = abs(clamped - defaultValue) < step * 0.35 ? defaultValue : clamped
        if snapped != value { value = snapped }
    }

    var body: some View {
        DialFace(value: value, range: range, defaultValue: defaultValue, step: step, majorEvery: majorEvery,
                 spacing: spacing, track: track, expansion: compact && !held ? 0 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.85), value: held)
            #if os(iOS)
            .overlay {
                DialTouch(began: begin, moved: move, ended: end,
                          doubleTap: { value = defaultValue; haptic(.medium) })
            }
            #else
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { g in
                        if axis == nil {
                            axis = abs(g.translation.width) > abs(g.translation.height) ? .horizontal : .vertical
                            guard axis == .horizontal else { return }
                            lockX = g.translation.width
                            begin()
                        }
                        guard axis == .horizontal else { return }
                        move(g.translation.width - lockX)
                    }
                    .onEnded { _ in
                        if axis == .horizontal { end() }
                        axis = nil
                    }
            )
            .onTapGesture(count: 2) { value = defaultValue }
            #endif
            .accessibilityElement()
            .accessibilityValue(Formats.number(value, digits: 2))
            .accessibilityAdjustableAction { dir in set(value + (dir == .increment ? step : -step)) }
    }

    func begin() {
        endStep?()
        dragStart = value
        held = true
        if compact { haptic(.light) }
        onEditing(true)
    }

    /// `dx`: points moved sideways since the drag took hold, so the value doesn't jump.
    func move(_ dx: CGFloat) {
        guard let start = dragStart else { return }
        set(start - Float(dx / spacing) * step)
        detent()
    }

    func end() {
        guard dragStart != nil else { return }
        dragStart = nil; lastDetent = nil
        held = false
        endStep?()
        onEditing(false)
    }

    /// A click when the value crosses a major tick or reaches the default.
    func detent() {
        let major = step * Float(majorEvery)
        let atDefault = value == defaultValue
        let key = atDefault ? Int.min : Int(clamping: (value / major).rounded(.down))
        if let lastDetent, lastDetent != key { haptic(atDefault ? .medium : .light) }
        lastDetent = key
    }

    func haptic(_ style: HapticStyle) {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: style == .medium ? .medium : .light).impactOccurred()
        #endif
    }

    enum HapticStyle { case light, medium }
}

/// The dial's drawing. `expansion` runs from 0 (resting: short, quiet ticks) to 1 (the full
/// dial) and is animatable, so the ticks, centre line and colours all grow together, frame
/// by frame, inside a frame that never changes size.
private struct DialFace: View, Animatable {
    let value: Float
    let range: ClosedRange<Float>
    let defaultValue: Float
    let step: Float
    let majorEvery: Int
    let spacing: CGFloat
    let track: [Color]?
    var expansion: CGFloat

    var animatableData: CGFloat {
        get { expansion }
        set { expansion = newValue }
    }

    func mix(_ rest: CGFloat, _ full: CGFloat) -> CGFloat { rest + (full - rest) * expansion }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack {
                if let track {
                    // The strip moves with the ruler: the range's colours under its ticks.
                    let full = CGFloat((range.upperBound - range.lowerBound) / step) * spacing
                    let x = geo.size.width / 2 - CGFloat((value - range.lowerBound) / step) * spacing
                    LinearGradient(colors: track, startPoint: .leading, endPoint: .trailing)
                        .frame(width: full, height: 3)
                        .clipShape(Capsule())
                        .position(x: x + full / 2, y: h - 2)
                        .opacity(0.8)
                }
                Canvas { ctx, size in
                    let centre = size.width / 2
                    let s = step
                    // Ticks at whole multiples of the step, so majors land on round values.
                    let lo = Int(clamping: ((value - Float(centre / spacing) * s) / s).rounded(.down)) - 1
                    let hi = Int(clamping: ((value + Float(centre / spacing) * s) / s).rounded(.up)) + 1
                    guard hi >= lo else { return }
                    let defaultLen = h * mix(0.5, 0.78)
                    let majorLen = h * mix(0.34, 0.56)
                    let minorLen = h * mix(0.18, 0.32)
                    let strength = Double(mix(0.6, 1))
                    for k in lo...hi {
                        let tv = Float(k) * s
                        guard tv >= range.lowerBound - s * 0.01, tv <= range.upperBound + s * 0.01 else { continue }
                        let x = centre + CGFloat((tv - value) / s) * spacing
                        let major = k % majorEvery == 0
                        let isDefault = abs(tv - defaultValue) < s * 0.5
                        let len = isDefault ? defaultLen : major ? majorLen : minorLen
                        let fade = max(0, 1 - abs(x - centre) / (size.width / 2))
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: (h - len) / 2))
                        path.addLine(to: CGPoint(x: x, y: (h + len) / 2))
                        let colour: Color = isDefault ? Theme.ink : Theme.inkSecondary
                        let alpha = Double(0.2 + 0.8 * fade) * (major || isDefault ? 1 : 0.55) * strength
                        ctx.stroke(path, with: .color(colour.opacity(alpha)), lineWidth: isDefault ? 2 : major ? 1.5 : 1)
                    }
                }
                Capsule().fill(Theme.accent)
                    .frame(width: mix(2.5, 3), height: h * mix(0.62, 0.92))
                    .shadow(color: Theme.accent.opacity(Double(mix(0.25, 0.55))), radius: mix(2, 5))
            }
        }
    }
}

#if os(iOS)
/// The dial's touch handling, in UIKit so it can share a scroll view: a drag that starts
/// sideways turns the dial, and one that starts up or down fails at once and becomes the
/// scroll view's. (A SwiftUI drag gesture here keeps the scroll view from scrolling.)
private struct DialTouch: UIViewRepresentable {
    let began: () -> Void
    /// Points moved sideways since the drag took hold.
    let moved: (CGFloat) -> Void
    let ended: () -> Void
    let doubleTap: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let drag = SidewaysDrag(target: context.coordinator, action: #selector(Coordinator.drag(_:)))
        view.addGestureRecognizer(drag)
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
        tap.numberOfTapsRequired = 2
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.parent = self }

    final class Coordinator: NSObject {
        var parent: DialTouch
        init(_ parent: DialTouch) { self.parent = parent }

        @objc func drag(_ g: SidewaysDrag) {
            switch g.state {
            case .began: parent.began()
            case .changed: parent.moved(g.dx)
            case .ended, .cancelled, .failed: parent.ended()
            default: break
            }
        }

        @objc func tap() { parent.doubleTap() }
    }
}

/// One finger moving sideways. Decides within a few points: mostly sideways begins (and
/// counts from there, so the value doesn't jump); mostly up or down fails. Scroll views
/// wait for it to fail before they scroll, so the two never fight.
final class SidewaysDrag: UIGestureRecognizer {
    private var start: CGPoint = .zero
    private var lockX: CGFloat = 0
    /// Points moved sideways since the drag began.
    private(set) var dx: CGFloat = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard state == .possible, let touch = touches.first else { return }
        guard (event.allTouches?.count ?? 1) == 1 else { state = .failed; return }
        start = touch.location(in: view)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let p = touch.location(in: view)
        switch state {
        case .possible:
            let mx = p.x - start.x, my = p.y - start.y
            guard hypot(mx, my) >= 5 else { return }
            if abs(mx) > abs(my) * 1.2 {
                lockX = p.x; dx = 0
                state = .began
            } else {
                state = .failed
            }
        case .began, .changed:
            dx = p.x - lockX
            state = .changed
        default: break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        state = (state == .began || state == .changed) ? .ended : .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        state = (state == .began || state == .changed) ? .cancelled : .failed
    }

    override func reset() { dx = 0 }

    /// A scroll view's pan (and any other pan around the dial) waits for this to fail.
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer && other.view !== view
    }
}
#endif

/// A slider brought to the front: its name and value large, and a dial.
struct FocusedControl: Identifiable {
    let title: LocalizedStringResource
    let value: Binding<Float>
    let range: ClosedRange<Float>
    let defaultValue: Float
    let format: (Float) -> String
    var id: String { title.key }
}

private struct AdjustingKey: EnvironmentKey {
    static let defaultValue: ((String?) -> Void)? = nil
}

extension EnvironmentValues {
    /// Set by the editor: while a slider is dragged, its name and value ("Exposure +0.85
    /// EV"), shown over the photo; nil when the drag ends.
    var adjusting: ((String?) -> Void)? {
        get { self[AdjustingKey.self] }
        set { self[AdjustingKey.self] = newValue }
    }
}

private struct EndStepKey: EnvironmentKey {
    static let defaultValue: (@MainActor () -> Void)? = nil
}

extension EnvironmentValues {
    /// Set by the editor: what a control calls as a drag of it begins, and as it ends, so
    /// that each is a step of its own for Undo.
    var endStep: (@MainActor () -> Void)? {
        get { self[EndStepKey.self] }
        set { self[EndStepKey.self] = newValue }
    }
}

private struct FocusControlKey: EnvironmentKey {
    static let defaultValue: ((FocusedControl) -> Void)? = nil
}

extension EnvironmentValues {
    /// Set by the editor: tapping a slider's name hands it here to show as a dial.
    var focusControl: ((FocusedControl) -> Void)? {
        get { self[FocusControlKey.self] }
        set { self[FocusControlKey.self] = newValue }
    }
}

/// The focused slider: back, its name and value, Reset, and the dial.
struct FocusPanel: View {
    let control: FocusedControl
    let done: () -> Void

    var body: some View {
        FocusPanelContent(value: control.value, control: control, done: done)
    }
}

/// The panel's contents, reading the value through `@Binding` so they follow the dial (a
/// binding kept inside a stored struct isn't watched for changes).
private struct FocusPanelContent: View {
    @Binding var value: Float
    let control: FocusedControl
    let done: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(alignment: .center) {
                Button(action: done) {
                    Image(systemName: "chevron.down").font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .background(Theme.raised, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to all controls")
                Spacer()
                VStack(spacing: 2) {
                    Text(String(localized: control.title).localizedUppercase).font(Theme.eyebrow).foregroundStyle(Theme.inkSecondary)
                    Text(control.format(value))
                        .font(.system(.title2, design: .rounded, weight: .semibold).monospacedDigit())
                        .foregroundStyle(value != control.defaultValue ? Theme.accent : Theme.ink)
                }
                Spacer()
                Button { value = control.defaultValue } label: {
                    Image(systemName: "arrow.counterclockwise").font(.body.weight(.semibold))
                        .frame(width: 40, height: 40)
                        .background(Theme.raised, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(value == control.defaultValue)
                .opacity(value == control.defaultValue ? 0.4 : 1)
                .accessibilityLabel("Reset \(control.title)")
            }
            RulerDial(value: $value, range: control.range, defaultValue: control.defaultValue)
                .frame(height: 56)
        }
        .foregroundStyle(Theme.ink)
    }
}
