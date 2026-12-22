import LightmillCore
import SwiftUI

/// A photo's details: what the camera recorded, and its title, caption, creator and
/// copyright, which can be edited here (and come from the import template, darktable or
/// Lightroom).
struct PhotoInfoView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let photoID: String

    @State private var fields: [String: String] = [:]
    @State private var loaded = false

    static let editable: [(key: String, title: LocalizedStringResource)] = [
        ("title", "Title"), ("description", "Caption"), ("creator", "Creator"), ("rights", "Copyright"),
    ]

    var body: some View {
        let info = library.photo(photoID)?.info
        Form {
            Section("Photo") {
                row("File", info?.filename)
                row("Taken", info?.captureTime.map { LightmillStore.captureTimeText($0) })
                row("Camera", info?.camera)
                row("Lens", info?.lens)
                if let w = info?.width, let h = info?.height, w > 0 {
                    row("Size", String(localized: "\(w) × \(h) · \(Formats.number(Float(w * h) / 1e6, digits: 0)) MP", comment: "A photo's size: width × height, and megapixels"))
                }
            }
            Section("Details") {
                ForEach(Self.editable, id: \.key) { f in
                    LabeledContent {
                        TextField(String(localized: f.title), text: Binding(get: { fields[f.key] ?? "" }, set: { fields[f.key] = $0 }),
                                  prompt: Text("None"), axis: f.key == "description" ? .vertical : .horizontal)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Text(f.title)
                    }
                }
            }
            .disabled(library.isReadOnly)
            Section("Keywords") {
                let paths = (try? library.store.keywordPaths(for: photoID)) ?? []
                if paths.isEmpty {
                    Text("None").foregroundStyle(.secondary)
                } else {
                    ForEach(paths.map { $0.joined(separator: " › ") }, id: \.self) { Text($0) }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Info")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button("Done") { save(); dismiss() }.bold() }
        }
        .onAppear {
            guard !loaded else { return }
            for f in Self.editable { fields[f.key] = (try? library.store.metadata(f.key, for: photoID)) ?? "" }
            loaded = true
        }
    }

    func row(_ title: LocalizedStringResource, _ value: String?) -> some View {
        LabeledContent { Text(value ?? "—").foregroundStyle(.secondary).textSelection(.enabled) } label: { Text(title) }
    }

    func save() {
        guard !library.isReadOnly else { return }
        library.setMetadata(fields, for: photoID)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
