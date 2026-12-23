import SwiftUI

/// The editor's tools: an icon and a name for each tab, the current one in the accent.
/// Under the photo on iPhone (in reach of a thumb), at the top of the sidebar on iPad.
struct EditorToolBar: View {
    @Binding var tab: ToolTab
    /// The tabs with something on them for this photo.
    let tabs: [ToolTab]
    /// Tabs whose modules differ from the photo's starting develop get a dot.
    var edited: Set<ToolTab> = []

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { t in
                let on = tab == t
                Button {
                    guard tab != t else { return }
                    withAnimation(.snappy(duration: 0.22)) { tab = t }
                    #if os(iOS)
                    UISelectionFeedbackGenerator().selectionChanged()
                    #endif
                } label: {
                    VStack(spacing: 5) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: t.symbol)
                                .font(.system(size: 19, weight: on ? .semibold : .regular))
                                .frame(width: 44, height: 30)
                            if edited.contains(t) {
                                Circle().fill(Theme.accent).frame(width: 5, height: 5).offset(x: -4, y: 2)
                            }
                        }
                        Text(t.title).font(.caption2.weight(on ? .semibold : .medium))
                    }
                    .foregroundStyle(on ? Theme.accent : Theme.inkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(t.title))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}
