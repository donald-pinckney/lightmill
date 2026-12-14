import LightmillCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Observable wrapper around the engine's `CullSession`.
@MainActor @Observable
final class CullModel {
    let session: CullSession
    private(set) var current: String?
    private(set) var remaining = 0
    private(set) var kept = 0
    private(set) var rejected = 0
    private(set) var canUndo = false
    /// Goes up with every decision, for haptics.
    private(set) var decisions = 0
    var error: String?
    /// The Mac's 100 % view of the current photo. Here, not in the view, so the window's
    /// Esc (Done Culling) can leave 100 % first.
    var zoomed = false

    init(session: CullSession) {
        self.session = session
        update()
    }

    /// The current photo's place in the queue.
    private(set) var position = 0
    /// Goes up with every change, for views that show the session's decisions.
    private(set) var revision = 0

    var total: Int { session.queue.count }
    var queue: [String] { session.queue }
    var isFinished: Bool { session.isFinished }
    func upcoming(_ n: Int) -> [String] { session.upcoming(n) }
    func decision(for id: String) -> CullSession.Decision? { session.decision(for: id) }

    /// Goes to a photo without deciding (the Mac's filmstrip).
    func move(to index: Int) {
        session.move(to: index)
        update()
    }

    func decide(_ d: CullSession.Decision) {
        do { try session.decide(d); decisions += 1 } catch { self.error = "\(error)" }
        update()
    }

    func undo() {
        do { try session.undo() } catch { self.error = "\(error)" }
        update()
    }

    private func update() {
        current = session.current
        remaining = session.remaining
        kept = session.kept
        rejected = session.rejected
        canUndo = session.canUndo
        position = session.position
        revision += 1
    }
}

extension CullModel: Identifiable {}

/// Card-swipe culling: one photo at a time, full screen. Swipe right to keep (one star if
/// it has none), left to reject, up to skip. The buttons do the same, and a star keeps
/// the photo with that many stars. Pinch or double-tap to check focus; while zoomed, a
/// drag pans instead of marking, and the zoom stays put from photo to photo so a burst
/// can be checked at the same spot.
///
/// Keys (iPad keyboard, Mac): → keep, ← or X reject, ↑ or space skip, 1–5 stars,
/// ⌘Z undo, Esc done.
struct CullView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State var model: CullModel
    let title: String
    var onDone: (() -> Void)? = nil

    @State private var images: [String: CGImage] = [:]
    @State private var drag: CGSize = .zero
    @State private var zoom: CGFloat = 1
    /// The zoom when the current pinch began, so a second pinch carries on from the first.
    @State private var zoomStart: CGFloat = 1
    @State private var zoomAnchor: UnitPoint = .center
    @State private var pan: CGSize = .zero
    @State private var panStart: CGSize = .zero
    @State private var leaving = false
    @State private var offline: (done: Int, total: Int)?

    static let threshold: CGFloat = 110

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if model.isFinished {
                    finished
                } else if let id = model.current {
                    if let next = model.upcoming(1).first { card(next, isTop: false) }
                    card(id, isTop: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            if !model.isFinished { controls }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .sensoryFeedback(.impact(weight: .medium), trigger: model.decisions)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.rightArrow) { decide(.keep); return .handled }
        .onKeyPress(.leftArrow) { decide(.reject); return .handled }
        .onKeyPress(.upArrow) { decide(.skip); return .handled }
        .onKeyPress(.space) { decide(.skip); return .handled }
        .onKeyPress("x") { decide(.reject); return .handled }
        .onKeyPress(.escape) { finish(); return .handled }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let n = press.characters.first?.wholeNumberValue, (1...5).contains(n) else { return .ignored }
            decide(.rate(n))
            return .handled
        }
        .task(id: model.current) { await loadImages() }
        // Culling writes marks straight to the store; the library's photos (the grid behind)
        // must be read again, or it shows the old marks.
        .onDisappear { library.refresh() }
        .task {
            // Fetch every proxy in the queue now, so culling keeps working offline.
            await library.makeAvailableOffline(model.session.queue) { done, total in
                Task { @MainActor in offline = total == 0 || done == total ? nil : (done, total) }
            }
        }
        .alert("Something went wrong", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    // MARK: Parts

    var header: some View {
        HStack {
            Button("Done") { finish() }
            Spacer()
            VStack(spacing: 2) {
                Text(title).font(.headline).lineLimit(1)
                Text("\(model.remaining) left · \(model.kept) kept · \(model.rejected) rejected")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                if let offline {
                    Text("Saving previews for offline… \(offline.done)/\(offline.total)")
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            Spacer()
            Button { model.undo(); resetDrag() } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo)
                .keyboardShortcut("z", modifiers: .command)
                .accessibilityLabel("Undo")
        }
        .padding(.horizontal).padding(.vertical, 10)
    }

    func card(_ id: String, isTop: Bool) -> some View {
        let w = drag.width
        return ZStack {
            if let image = images[id] {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    // On the photo itself, so the stamp sits on its corners and edges, not
                    // in the empty space around a landscape photo.
                    .overlay { if isTop && zoom == 1 { stamp } }
                    .scaleEffect(isTop ? zoom : 1, anchor: zoomAnchor)
                    .offset(isTop ? pan : .zero)
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(12)
        .contentShape(Rectangle())
        .offset(isTop ? drag : .zero)
        .rotationEffect(.degrees(isTop ? Double(w / 22) : 0), anchor: .bottom)
        .scaleEffect(isTop ? 1 : 0.94)
        // The next photo is loaded behind (so the switch is instant) but only shows as the
        // current one is dragged away: at rest, a photo of another shape peeking out around
        // the current one was confusing.
        .opacity(isTop ? 1 : nextCardOpacity)
        .allowsHitTesting(isTop)
        .gesture(swipe)
        .simultaneousGesture(magnify)
        .onTapGesture(count: 2) {
            withAnimation(.snappy) {
                if zoom > 1 { zoom = 1; pan = .zero; panStart = .zero } else { zoom = 3 }
                zoomStart = zoom
            }
        }
        .accessibilityElement()
        .accessibilityLabel(library.photos.first { $0.id == id }?.info.filename ?? String(localized: "Photo"))
        .accessibilityHint("Swipe right to keep, left to reject")
        .accessibilityIdentifier(isTop ? "cullCard" : "cullCardNext")
        .accessibilityAction(named: "Keep") { decide(.keep) }
        .accessibilityAction(named: "Reject") { decide(.reject) }
        .accessibilityAction(named: "Skip") { decide(.skip) }
        // The next card, waiting behind, isn't something to act on: without this VoiceOver
        // found two cards, and Keep on the hidden one marked the top photo.
        .accessibilityHidden(!isTop)
    }

    /// How much of the next card shows: none at rest, more as the top card leaves.
    var nextCardOpacity: Double {
        Double(min(1, hypot(drag.width, drag.height) / Self.threshold)) * 0.8
    }

    /// "KEEP" / "REJECT" / "SKIP" while dragging, fading in toward the threshold. Keep and
    /// reject sit on the top corners; skip, a swipe up, sits upright at the bottom edge,
    /// which stays on screen longest, and doesn't change sides with a sideways wobble.
    var stamp: some View {
        let w = drag.width, h = drag.height
        let (text, color, amount): (String, Color, CGFloat) =
            abs(w) >= abs(h) ? (w > 0 ? ("KEEP", .green, w) : ("REJECT", .red, -w)) : ("SKIP", .gray, -h)
        return Text(text)
            .font(.system(size: 34, weight: .heavy, design: .rounded))
            .padding(.horizontal, 14).padding(.vertical, 6)
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(color, lineWidth: 4))
            .foregroundStyle(color)
            .rotationEffect(.degrees(text == "SKIP" ? 0 : w >= 0 ? -12 : 12))
            .opacity(Double(min(1, max(0, amount / Self.threshold))))
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: text == "SKIP" ? .bottom : w >= 0 ? .topLeading : .topTrailing)
            .padding(20)
            .allowsHitTesting(false)
    }

    var swipe: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { g in
                guard !leaving else { return }
                if zoom > 1 {
                    pan = CGSize(width: panStart.width + g.translation.width, height: panStart.height + g.translation.height)
                } else {
                    drag = g.translation
                }
            }
            .onEnded { g in
                if zoom > 1 { panStart = pan; return }
                let t = g.translation, p = g.predictedEndTranslation
                if t.width > Self.threshold || p.width > Self.threshold * 3 { decide(.keep) }
                else if t.width < -Self.threshold || p.width < -Self.threshold * 3 { decide(.reject) }
                else if t.height < -Self.threshold && abs(t.width) < Self.threshold { decide(.skip) }
                else { withAnimation(.spring(duration: 0.3)) { drag = .zero } }
            }
    }

    var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { g in zoom = min(max(zoomStart * g.magnification, 1), 5) }
            .onEnded { _ in
                if zoom < 1.1 { withAnimation(.snappy) { zoom = 1; pan = .zero; panStart = .zero } }
                zoomStart = zoom
            }
    }

    var controls: some View {
        VStack(spacing: 28) {
            // Full-size tap targets in their own capsule, well clear of reject and keep.
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { n in
                    Button { decide(.rate(n)) } label: {
                        Text(String(repeating: "★", count: n))
                            .font(.footnote).lineLimit(1).fixedSize()
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Keep with \(n) stars")
                }
            }
            .foregroundStyle(.yellow)
            .padding(.horizontal, 8)
            .background(.white.opacity(0.08), in: Capsule())
            .padding(.horizontal, 20)
            HStack(spacing: 28) {
                round("xmark", .red, "Reject") { decide(.reject) }
                round("arrow.up", .gray, "Skip", small: true) { decide(.skip) }
                round("checkmark", .green, "Keep") { decide(.keep) }
            }
        }
        .padding(.bottom, 24).padding(.top, 8)
    }

    func round(_ symbol: String, _ color: Color, _ label: LocalizedStringResource, small: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: small ? 20 : 28, weight: .bold))
                .frame(width: small ? 52 : 72, height: small ? 52 : 72)
                .background(color.opacity(0.22), in: Circle())
                .overlay(Circle().stroke(color, lineWidth: 2))
                .foregroundStyle(color)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    var finished: some View {
        ContentUnavailableView {
            Label("All done", systemImage: "checkmark.circle")
        } description: {
            Text("\(model.kept) kept, \(model.rejected) rejected, \(model.total - model.kept - model.rejected) skipped.")
        } actions: {
            Button("Done") { finish() }.buttonStyle(.borderedProminent)
            if model.canUndo { Button("Undo last") { model.undo() } }
        }
    }

    // MARK: Actions

    /// Animates the card off in the decision's direction, then decides.
    func decide(_ d: CullSession.Decision) {
        guard !leaving, !model.isFinished else { return }
        leaving = true
        let target: CGSize = switch d {
        case .reject: CGSize(width: -900, height: drag.height)
        case .skip: CGSize(width: drag.width, height: -1200)
        default: CGSize(width: 900, height: drag.height)
        }
        withAnimation(.easeIn(duration: 0.16)) { drag = target } completion: {
            model.decide(d)
            resetDrag()
        }
    }

    func resetDrag() {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { drag = .zero }
        leaving = false
    }

    func finish() {
        if let onDone { onDone() } else { dismiss() }
    }

    /// Renders the current and next few photos, and lets go of ones already decided.
    func loadImages() async {
        guard let current = model.current else { return }
        let wanted = [current] + model.upcoming(3)
        images = images.filter { wanted.contains($0.key) }
        for id in wanted where images[id] == nil {
            if let image = await library.preview(for: id, maxEdge: Self.previewEdge) { images[id] = image }
        }
    }

    /// Big enough for the screen when the original is here; otherwise the proxy.
    static var previewEdge: Int {
        #if os(iOS)
        let b = UIScreen.main.bounds
        return Int(max(b.width, b.height) * UIScreen.main.scale)
        #else
        return 2048
        #endif
    }
}
