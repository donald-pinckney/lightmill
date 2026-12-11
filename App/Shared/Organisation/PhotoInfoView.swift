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

    static let editable: [(key: String, title: String)] = [
        ("title", "Title"), ("description", "Caption"), ("creator", "Creator"), ("rights", "Copyright"),
    ]

    var body: some View {
        let info = library.photo(photoID)?.info
        Form {
            Section("Photo") {
                row("File", info?.filename)
                row("Taken", info?.captureTime.map { $0.formatted(date: .abbreviated, time: .shortened) })
                row("Camera", Self.camera(maker: info?.maker, model: info?.model))
                row("Lens", info?.lens)
                if let w = info?.width, let h = info?.height, w > 0 {
                    row("Size", "\(w) × \(h) · \(String(format: "%.0f", Double(w * h) / 1e6)) MP")
                }
            }
            Section("Details") {
                ForEach(Self.editable, id: \.key) { f in
                    LabeledContent(f.title) {
                        TextField(f.title, text: Binding(get: { fields[f.key] ?? "" }, set: { fields[f.key] = $0 }),
                                  prompt: Text("None"), axis: f.key == "description" ? .vertical : .horizontal)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }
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

    /// "Canon EOS R50", not "Canon Canon EOS R50": many cameras repeat the make in the model.
    static func camera(maker: String?, model: String?) -> String? {
        guard let model, !model.isEmpty else { return maker }
        guard let maker, !maker.isEmpty, !model.lowercased().hasPrefix(maker.lowercased().split(separator: " ").first.map(String.init) ?? maker.lowercased()) else { return model }
        return maker + " " + model
    }

    func row(_ title: String, _ value: String?) -> some View {
        LabeledContent(title) { Text(value ?? "—").foregroundStyle(.secondary).textSelection(.enabled) }
    }

    func save() {
        library.setMetadata(fields, for: photoID)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
