import LightmillCore
import SwiftUI

/// The Masks page: adding one, and the photo's.
struct MacMasksPage: View {
    let session: EditSession
    @Environment(InspectorState.self) private var state

    var body: some View {
        let masks = session.graph.masks
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                add(.linearGradient, "Linear")
                add(.radialGradient, "Radial")
            }
            .disabled(!session.canEdit)
            .padding(.top, 8)
            if masks.isEmpty {
                note("Adjusts only part of the photo. Choose a gradient, then drag on the photo: a linear one for a sky, a radial one for a face.")
            }
            VStack(spacing: 4) { ForEach(masks) { MacMaskRow(mask: $0, session: session) } }
            if let mask = state.mask {
                if let inverted = session.isInverted(mask) {
                    Toggle("Invert: everything outside of it", isOn: Binding(get: { inverted }, set: { session.setInverted($0, mask) }))
                        .font(.system(size: 12)).toggleStyle(.checkbox).disabled(!session.canEdit)
                }
                note("The other pages have this mask’s tools now.")
            }
        }
    }

    private func note(_ text: LocalizedStringResource) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func add(_ tool: ToolID, _ title: LocalizedStringKey) -> some View {
        let on = state.drawing == tool
        return Button { state.draw(tool) } label: {
            Label(title, systemImage: tool.maskSymbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(on ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tool == .linearGradient ? "Draw a linear gradient on the photo" : "Draw a radial gradient on the photo")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One mask in the list: click it for its tools.
struct MacMaskRow: View {
    let mask: PhotoMask
    let session: EditSession
    @Environment(InspectorState.self) private var state
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let chosen = state.mask == mask.id, renaming = state.renaming == mask.id
        HStack(spacing: 8) {
            Image(systemName: mask.tool.maskSymbol).font(.system(size: 12)).foregroundStyle(chosen ? Theme.accent : Theme.inkSecondary)
            if renaming {
                TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 12)).focused($focused)
                    .onAppear { name = mask.name; DispatchQueue.main.async { focused = true } }
                    .onSubmit { state.renaming = nil }
                    .onExitCommand { name = mask.name; state.renaming = nil }
                    .onChange(of: focused) { _, on in if !on { state.renaming = nil } }
                    .onDisappear { if name != mask.name { session.rename(mask.id, name) } }
            } else {
                Button { state.choose(mask.id) } label: {
                    Text(mask.name).font(.system(size: 12)).foregroundStyle(Theme.ink).lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
            Group {
                Button { session.setEnabled(!mask.isEnabled, mask: mask.id) } label: {
                    Image(systemName: "power").font(.system(size: 11, weight: .bold)).foregroundStyle(mask.isEnabled ? Theme.accent : Theme.inkTertiary)
                }
                .help(mask.isEnabled ? "Turn \(mask.name) off" : "Turn \(mask.name) on")
                Menu {
                    Button("Rename") { state.renaming = mask.id }
                    Button("Delete", role: .destructive) { session.delete(mask.id) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.inkSecondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .disabled(!session.canEdit)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 9).frame(height: 28)
        .background(chosen ? Theme.accent.opacity(0.12) : Theme.raised, in: RoundedRectangle(cornerRadius: 5))
        .overlay { if chosen { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent, lineWidth: 1.5) } }
        .opacity(mask.isEnabled ? 1 : 0.6)
    }
}
