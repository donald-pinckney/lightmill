import AppKit
import LightmillCore
import SwiftUI

/// The command palette (⌘K, or / in Develop): one field, and what it finds. Type to find;
/// ↑ ↓ choose, Return goes, Esc closes (`CommandPalette`). The best match is always the
/// row beside the field, so it doesn't move as the list gets longer or shorter.
///
/// - In Develop it's the box at the bottom of the panel. Opened, it grows upward from
///   there, over the tools and never over the photo. It finds tools, modules and actions.
///   A tool's row is its slider: drag it, or ← → adjust the chosen one, without leaving
///   the search. Going to a tool shows its page and makes it the active control.
/// - In the library, which has no such panel, it floats over the window, field first, and
///   finds actions and places (albums, shoots…).
struct MacCommandBar: View {
    enum Place {
        case panel(EditSession)
        case window
    }

    let place: Place
    let placeholder: LocalizedStringResource
    /// Best first.
    let suggest: (String) -> [CommandSuggestion]
    let run: (EditCommand) -> Void
    @Environment(InspectorState.self) private var state
    @FocusState private var focused: Bool
    /// The chosen result, by rank: 0 is the best match.
    @State private var selected = 0
    @State private var keyMonitor: Any?

    /// The panel's box, closed.
    static let boxHeight: CGFloat = 30

    var session: EditSession? { if case .panel(let session) = place { session } else { nil } }
    var inPanel: Bool { session != nil }
    var isOpen: Bool { state.commandBarOpen }
    var results: CommandResults { CommandResults(suggest(state.commandText), field: inPanel ? .below : .above) }

    var body: some View {
        VStack(spacing: 0) {
            if inPanel {
                if isOpen {
                    VStack(spacing: 0) { list(results); Divider() }.transition(.opacity)
                }
                field
            } else {
                field
                Divider()
                list(results)
            }
        }
        .frame(width: inPanel ? nil : 560)
        .background(Theme.canvas.opacity(isOpen ? 0 : 0.6))
        .background(Theme.surface)
        .clipShape(shape)
        .overlay(shape.strokeBorder(isOpen ? Theme.hairlineStrong : Theme.hairline))
        .shadow(color: .black.opacity(isOpen ? 0.5 : 0), radius: inPanel ? 14 : 30, y: inPanel ? 4 : 16)
        .onChange(of: isOpen, initial: true) { _, open in if open { opened() } else { stopKeys() } }
        .onDisappear { stopKeys() }
        .onChange(of: state.commandText) { selected = 0 }
        // The keyboard went elsewhere (a click on the photo): the search is over.
        .onChange(of: focused) { _, on in if !on, isOpen { state.closeCommandBar() } }
    }

    var shape: RoundedRectangle { RoundedRectangle(cornerRadius: inPanel ? 8 : 14) }

    // MARK: The field

    @ViewBuilder
    var field: some View {
        @Bindable var state = state
        if isOpen {
            HStack(spacing: inPanel ? 7 : 10) {
                Image(systemName: "magnifyingglass").font(.system(size: inPanel ? 12 : 15, weight: .semibold)).foregroundStyle(Theme.accent)
                TextField(String(localized: placeholder), text: $state.commandText)
                    .textFieldStyle(.plain)
                    .font(.system(size: inPanel ? 13 : 19))
                    .focused($focused)
                    .onSubmit { go(selected) }
                Text("esc").font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, inPanel ? 10 : 16)
            .frame(height: inPanel ? Self.boxHeight : 48)
        } else {
            // Closed it's a button, not a field, so it never takes the keyboard by itself.
            Button { state.openCommandBar() } label: {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12))
                    Text(placeholder).font(.system(size: 12))
                    Spacer(minLength: 4)
                    Text(verbatim: "⌘K").font(.system(size: 10.5))
                }
                .foregroundStyle(Theme.inkTertiary)
                .padding(.horizontal, 10)
                .frame(height: Self.boxHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Find a tool, module or action (⌘K)")
        }
    }

    // MARK: The results

    @ViewBuilder
    func list(_ results: CommandResults) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if inPanel, !results.ranked.isEmpty { keys(results) }
            if !results.ranked.isEmpty {
                // Scrolls only when the window is too short for all of them.
                ViewThatFits(in: .vertical) {
                    rows(results)
                    ScrollViewReader { scroller in
                        ScrollView { rows(results) }
                            .defaultScrollAnchor(inPanel ? .bottom : .top)
                            .onChange(of: selected) { _, rank in scroller.scrollTo(rank) }
                    }
                }
            } else if !state.commandText.trimmingCharacters(in: .whitespaces).isEmpty {
                note("Nothing called that.")
            } else if inPanel {
                note("Tools, modules and actions: “exposure”, “blue sat”, “crop 4:5”.")
            }
            if !inPanel { keys(results) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func rows(_ results: CommandResults) -> some View {
        VStack(spacing: 4) {
            ForEach(results.rows, id: \.rank) { rank, s in
                CommandRow(suggestion: s, selected: rank == selected, session: session) { go(rank) }.id(rank)
            }
        }
    }

    func note(_ text: LocalizedStringResource) -> some View {
        Text(text).font(.system(size: 11.5)).foregroundStyle(Theme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9).padding(.bottom, 4)
    }

    func keys(_ results: CommandResults) -> some View {
        HStack(spacing: 12) {
            KeyHint("↑ ↓", "choose")
            if chosenControl(results) != nil { KeyHint("← →", "adjust") }
            KeyHint("⏎", "go")
        }
        .padding(.horizontal, 9)
    }

    /// The chosen result's control, when it's a tool.
    func chosenControl(_ results: CommandResults) -> EditControl? {
        guard results.ranked.indices.contains(selected), case .focus(let id) = results.ranked[selected].command else { return nil }
        return EditControls.control(id)
    }

    // MARK: Keys

    func opened() {
        selected = 0
        DispatchQueue.main.async { focused = true }
        guard keyMonitor == nil else { return }
        // Arrows and Esc while the field has the keyboard: a field takes them otherwise.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // An input method choosing characters keeps its keys.
            guard state.commandBarOpen, (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
            switch event.keyCode {
            case 126: selected = results.rank(from: selected, moving: .up); return nil
            case 125: selected = results.rank(from: selected, moving: .down); return nil
            case 123, 124:   // ← →
                guard let session, let control = chosenControl(results), !event.modifierFlags.contains(.command) else { return event }
                session.nudge(control, event.keyCode == 124 ? 1 : -1)
                return nil
            case 53: state.closeCommandBar(); return nil   // esc
            default: return event
            }
        }
    }

    func stopKeys() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }

    func go(_ rank: Int) {
        let ranked = results.ranked
        guard ranked.indices.contains(rank) else { return }
        state.closeCommandBar()
        run(ranked[rank].command)
    }
}

/// One result. A tool is its own slider, with the value now; a module or an action is a
/// plain row, with what it does or its shortcut on the right.
struct CommandRow: View {
    let suggestion: CommandSuggestion
    let selected: Bool
    let session: EditSession?
    let go: () -> Void

    var body: some View {
        if let session, case .focus(let id) = suggestion.command, let control = EditControls.control(id) {
            MacSlider(control: control, session: session, result: .init(selected: selected, choose: go))
                .help(suggestion.detail)
        } else {
            HStack(spacing: 7) {
                Text(suggestion.title).font(.system(size: 12)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 4)
                if let group = suggestion.group { Text(group.title).font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary).lineLimit(1) }
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(selected ? Theme.accent : Theme.inkSecondary)
                } else {
                    Text(suggestion.detail).font(.system(size: 11)).foregroundStyle(Theme.inkSecondary).lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: MacSlider.height)
            .background(selected ? Theme.accent.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .overlay { if selected { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent, lineWidth: 1.5) } }
            .contentShape(Rectangle())
            .onTapGesture(perform: go)
            .help(suggestion.detail)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        }
    }

    var symbol: String? {
        switch suggestion.command {
        case .focus, .action: nil
        case .reset, .resetModule: "arrow.counterclockwise"
        case .switchModule: "power"
        }
    }
}

/// A key and what it does, in a line of them.
struct KeyHint: View {
    let key: String
    let what: LocalizedStringResource
    init(_ key: String, _ what: LocalizedStringResource) { self.key = key; self.what = what }

    var body: some View {
        HStack(spacing: 3) {
            Text(verbatim: key).font(.system(size: 10.5, weight: .bold)).foregroundStyle(Theme.inkSecondary)
            Text(what).font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary)
        }
        .fixedSize()
    }
}

/// The active control, at the foot of the panel over the search box: its name, its value
/// (click it, or press =, to type one) and the keys that work on it. Off the photo, and
/// the one place to type a value for a fader or a wheel.
struct ActiveControlReadout: View {
    let control: EditControl
    let session: EditSession
    @Environment(InspectorState.self) private var state

    var body: some View {
        let typing = state.typing == control.id
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(control.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 4)
                if typing {
                    ValueField(control: control, session: session) { state.typing = nil }.id(control.id)
                } else {
                    Button { state.typing = control.id } label: {
                        Text(control.format(session.value(control))).font(.system(size: 15, weight: .medium).monospacedDigit())
                            .foregroundStyle(Theme.accent).lineLimit(1)
                    }
                    .buttonStyle(.plain).help("Type a value (=)")
                }
            }
            .frame(height: 22)
            if typing {
                HStack(spacing: 12) { KeyHint("⏎", "set"); KeyHint("esc", "cancel") }
            } else {
                // All of them where they fit; on a narrow panel, without the variations and
                // then without =, which clicking the value does too.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        KeyHint("← →", "adjust"); KeyHint("⇧", "×10"); KeyHint("⌥", "fine"); KeyHint("↑ ↓", "next")
                        KeyHint("⌫", "reset"); KeyHint("=", "type"); KeyHint("esc", "done")
                    }
                    HStack(spacing: 9) {
                        KeyHint("← →", "adjust"); KeyHint("↑ ↓", "next"); KeyHint("⌫", "reset"); KeyHint("=", "type"); KeyHint("esc", "done")
                    }
                    HStack(spacing: 9) {
                        KeyHint("← →", "adjust"); KeyHint("↑ ↓", "next"); KeyHint("⌫", "reset"); KeyHint("esc", "done")
                    }
                }
                .help("⇧ adjusts ten times faster, ⌥ ten times finer.")
            }
        }
        .padding(.horizontal, 14).padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

/// A field to type a control's value in: Return sets it, Esc or a click elsewhere doesn't.
struct ValueField: View {
    let control: EditControl
    let session: EditSession
    let done: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(control.title, text: $text)
            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            .font(.system(size: 13).monospacedDigit())
            .frame(width: 90)
            .focused($focused)
            .onAppear {
                text = control.display.typed(session.value(control))
                DispatchQueue.main.async { focused = true }
            }
            .onSubmit {
                if let n = control.display.parse(text) { session.set(control, n) }
                done()
            }
            .onExitCommand(perform: done)
            .onChange(of: focused) { _, on in if !on { done() } }
    }
}

extension EditSession {
    /// One keyboard step up or down, with ⇧ ten times bigger and ⌥ ten times finer.
    func nudge(_ control: EditControl, _ direction: Int) {
        let flags = NSEvent.modifierFlags
        let step = control.step * (flags.contains(.shift) ? 10 : flags.contains(.option) ? 0.1 : 1)
        set(control, control.stepped(value(control), by: Float(direction) * step))
    }
}
