import LightmillCore
import SwiftUI

/// Every tool in one scrolling column, each section collapsible: how the Mac shows the
/// tools, with room to see several at once. iPhone and iPad use one tab at a time.
struct Inspector: View {
    let session: EditSession
    @AppStorage("inspector.collapsed") private var collapsedRaw = ""

    func isExpanded(_ tab: ToolTab) -> Binding<Bool> {
        Binding(
            get: { !collapsedRaw.split(separator: ",").contains(Substring(tab.rawValue)) },
            set: { open in
                var set = Set(collapsedRaw.split(separator: ",").map(String.init))
                if open { set.remove(tab.rawValue) } else { set.insert(tab.rawValue) }
                collapsedRaw = set.sorted().joined(separator: ",")
            })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(ToolTab.allCases) { tab in
                    DisclosureGroup(isExpanded: isExpanded(tab)) {
                        VStack(alignment: .leading, spacing: 10) {
                            switch tab {
                            case .light: LightPanel(session: session)
                            case .tone: TonePanel(session: session)
                            case .color: ColorPanel(session: session)
                            case .grade: GradePanel(session: session)
                            case .detail: DetailPanel(session: session)
                            case .crop: CropPanel(session: session)
                            }
                        }
                        .padding(.vertical, 8)
                    } label: {
                        Label { Text(tab.title) } icon: { Image(systemName: tab.symbol) }.font(.headline)
                    }
                    Divider()
                }
            }
            .padding(12)
        }
    }
}
