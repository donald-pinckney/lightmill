import LightmillCore
import SwiftUI

/// The Masks tab: adding one, the photo's in a row, and what there is to do with the chosen one.
/// Its shape is changed on the photo (`MaskTool`), and the other tabs have its tools.
struct MasksPanel: View {
    let session: EditSession
    let holder: any PagesHolder
    let tool: MaskTool?
    /// The mask being renamed, and its name as typed.
    @State private var renaming: NodeID?
    @State private var name = ""

    var body: some View {
        let masks = session.graph.masks, chosen = masks.first { $0.id == holder.pages.mask }
        VStack(alignment: .leading, spacing: 18) {
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    Menu {
                        add(.linearGradient, "Linear Gradient")
                        add(.radialGradient, "Radial Gradient")
                    } label: { RoundToolLabel(symbol: "plus", title: "Add") }
                        .menuStyle(.button).buttonStyle(.plain)
                        // The photo has to be read to know where the middle of the screen is on it.
                        .disabled(!session.canEdit || session.sourceSize == nil)
                    ForEach(masks) { mask in
                        let isChosen = mask.id == chosen?.id
                        Button { holder.pages.choose(mask.id) } label: {
                            RoundToolLabel(symbol: mask.tool.maskSymbol, title: .verbatim(mask.name), active: isChosen).frame(maxWidth: 96)
                        }
                        .buttonStyle(.plain)
                        .opacity(mask.isEnabled ? 1 : 0.5)
                        .accessibilityAddTraits(isChosen ? .isSelected : [])
                    }
                }
            }
            .scrollIndicators(.hidden)
            if let chosen {
                HStack(spacing: 12) {
                    button("power", chosen.isEnabled ? "On" : "Off", isOn: chosen.isEnabled) { session.setEnabled(!chosen.isEnabled, mask: chosen.id) }
                    if let isInverted = session.isInverted(chosen.id) {
                        button("circle.righthalf.filled.inverse", "Invert", isOn: isInverted) { session.setInverted(!isInverted, chosen.id) }
                    }
                    button("pencil", "Rename") { (name, renaming) = (chosen.name, chosen.id) }
                    button("trash", "Delete") { session.delete(chosen.id) }
                }
                note("Drag its handles on the photo. The other tabs have this mask’s tools now.")
            } else {
                note(masks.isEmpty ? "Adjusts only part of the photo: a linear gradient for a sky, a radial one for a face." : "Choose a mask to adjust it.")
            }
        }
        .alert("Rename Mask", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { mask in
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { session.rename(mask, name) }
        }
    }

    private func add(_ gradient: ToolID, _ title: LocalizedStringKey) -> some View {
        Button { tool?.add(gradient) } label: { Label(title, systemImage: gradient.maskSymbol) }
    }

    private func button(_ symbol: String, _ title: LocalizedStringResource, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { RoundToolLabel(symbol: symbol, title: title, active: isOn) }
            .buttonStyle(.plain).disabled(!session.canEdit)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func note(_ text: LocalizedStringResource) -> some View {
        Text(text).font(.footnote).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
