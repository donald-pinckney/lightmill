import AppKit
import LightmillCore
import SwiftUI

/// The command palette (⌘K, or /): one field over the window, like Spotlight. Type to
/// find; ↑ ↓ choose, Return goes, Esc closes (`CommandPalette`). In Develop it finds
/// tools, modules and actions, and going to a tool makes it the active control for the
/// keyboard to nudge; in the library it finds actions and places (albums, shoots…).
struct MacCommandBar: View {
    let placeholder: LocalizedStringResource
    /// The keys line at the bottom.
    let hint: LocalizedStringResource
    let suggest: (String) -> [CommandSuggestion]
    let run: (EditCommand) -> Void
    @Environment(InspectorState.self) private var state
    @FocusState private var focused: Bool
    @State private var selected = 0
    @State private var keyMonitor: Any?

    var suggestions: [CommandSuggestion] { suggest(state.commandText) }

    var body: some View {
        @Bindable var state = state
        let rows = suggestions
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                TextField(String(localized: placeholder), text: $state.commandText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 19))
                    .focused($focused)
                    .onSubmit { go(rows) }
                    .onChange(of: state.commandText) { selected = 0 }
                Text("esc").font(.system(size: 10.5)).foregroundStyle(Theme.inkTertiary)
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            if !rows.isEmpty {
                Divider()
                VStack(spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, s in
                        row(s, selected: i == selected)
                            .contentShape(Rectangle())
                            .onTapGesture { selected = i; go(rows) }
                    }
                }
                .padding(6)
            }
            Divider()
            HStack(spacing: 14) {
                Text("⏎ go"); Text("↑↓ choose"); Text(hint)
                Spacer()
            }
            .font(.system(size: 10.5)).foregroundStyle(Theme.inkSecondary)
            .padding(.horizontal, 16).padding(.vertical, 8)
        }
        .frame(width: 560)
        .background(Theme.surface.opacity(0.98), in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.hairlineStrong))
        .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
        .onAppear {
            DispatchQueue.main.async { focused = true }
            // Arrows and Esc while the field has the keyboard: a field takes them otherwise.
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard state.commandBarOpen else { return event }
                switch event.keyCode {
                case 126: selected = max(selected - 1, 0); return nil                                  // ↑
                case 125: selected = min(selected + 1, max(suggestions.count - 1, 0)); return nil      // ↓
                case 53: close(); return nil                                                             // esc
                default: return event
                }
            }
        }
        .onDisappear { if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil } }
    }

    func row(_ s: CommandSuggestion, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(s.command)).frame(width: 18).foregroundStyle(selected ? Theme.accent : Theme.inkSecondary)
            Text(s.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            Text(s.detail).font(.system(size: 11)).foregroundStyle(Theme.inkSecondary).lineLimit(1)
            Spacer(minLength: 8)
            Text(s.value).font(.system(size: 12.5).monospacedDigit())
                .foregroundStyle(selected ? Theme.accent : Theme.inkSecondary).lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(selected ? Theme.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
    }

    func symbol(_ c: EditCommand) -> String {
        switch c {
        case .focus: "slider.horizontal.3"
        case .reset, .resetModule: "arrow.counterclockwise"
        case .switchModule: "power"
        case .action: "arrow.right.circle"
        }
    }

    func go(_ rows: [CommandSuggestion]) {
        guard rows.indices.contains(selected) else { return }
        let command = rows[selected].command
        close()
        run(command)
    }

    func close() {
        state.commandBarOpen = false
        state.commandText = ""
    }
}

/// The active control's readout over the photo, with its keys.
struct ActiveControlHUD: View {
    let control: EditControl
    let session: EditSession

    var body: some View {
        VStack(spacing: 5) {
            Text(control.title.uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(1).foregroundStyle(Theme.inkSecondary)
            Text(control.format(session.value(control))).font(.system(size: 24, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.accent)
            HStack(spacing: 12) {
                key("← →", "adjust"); key("⇧", "×10"); key("⌥", "fine"); key("↑ ↓", "next"); key("⌫", "reset"); key("=", "type"); key("esc", "done")
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairlineStrong))
        .allowsHitTesting(false)
    }

    func key(_ k: String, _ what: String) -> some View {
        HStack(spacing: 3) {
            Text(k).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.ink)
            Text(what).font(.system(size: 11)).foregroundStyle(Theme.inkSecondary)
        }
    }
}
