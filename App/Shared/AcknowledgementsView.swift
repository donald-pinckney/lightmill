import LightmillCore
import SwiftUI

/// Credits for the work Lightmill builds on, and the terms it's used under.
struct AcknowledgementsView: View {
    @Environment(\.dismiss) private var dismiss
    /// A Done button, for a sheet; not in the Mac's Settings, where it would become a tab (#31).
    var showsDone = true

    struct Credit: Identifiable {
        var name: String
        var detail: LocalizedStringResource
        var url: String
        var id: String { name }
    }

    static let credits: [Credit] = [
        Credit(name: "lensfun", detail: """
            Lens profiles (distortion, chromatic aberration, vignetting) come from the lensfun database by the lensfun \
            contributors, under CC BY-SA 3.0. Lightmill downloads it from lensfun's site, unmodified, when a photo first needs it.
            """,
               url: "https://lensfun.github.io"),
        Credit(name: "LibRaw", detail: "Raw files are decoded with LibRaw, by LibRaw LLC, under the CDDL 1.0. Its source is included with Lightmill's.",
               url: "https://www.libraw.org"),
        Credit(name: "darktable", detail: "Lightmill reads and writes darktable's edits so they move between the two. darktable is by the darktable developers.",
               url: "https://www.darktable.org"),
    ]

    var body: some View {
        NavigationStack {
            List(Self.credits) { c in
                VStack(alignment: .leading, spacing: 6) {
                    Text(c.name).font(.headline)
                    Text(c.detail).font(.subheadline).foregroundStyle(.secondary)
                    if let url = URL(string: c.url) { Link(c.url.replacingOccurrences(of: "https://", with: ""), destination: url).font(.subheadline) }
                }
                .padding(.vertical, 4)
            }
            .navigationTitle("Credits")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 360)
        #endif
    }
}
