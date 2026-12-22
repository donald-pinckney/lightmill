import LightmillCore
import SwiftUI

/// The metadata every newly imported photo gets: creator, copyright and keywords. Synced,
/// so each device imports alike. It only fills in: a photo that already has a creator or
/// copyright keeps its own.
struct ImportTemplateView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    /// Shown as a sheet (iPhone, iPad): with Cancel and Save. In Mac Settings: saves as
    /// you type.
    var inSheet = false

    @State private var template = ImportTemplate()
    @State private var keywordsText = ""
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                Toggle("Add to new photos", isOn: $template.enabled)
            } footer: {
                Text("Given to photos as they're imported. Photos that already have a creator or copyright keep their own.")
            }
            Section("Metadata") {
                LabeledContent("Creator") {
                    TextField("Creator", text: $template.creator, prompt: Text("Your name"))
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Copyright") {
                    TextField("Copyright", text: $template.rights, prompt: Text("© {year} Your Name"))
                        .multilineTextAlignment(.trailing)
                }
            }
            .disabled(!template.enabled)
            Section {
                TextField("Keywords", text: $keywordsText, prompt: Text("Places › Spain, travel"), axis: .vertical)
            } header: {
                Text("Keywords")
            } footer: {
                Text("Separate keywords with commas; use › (or |) for a keyword inside another. {year} in the copyright becomes the year the photo was taken.")
            }
            .disabled(!template.enabled)
        }
        .formStyle(.grouped)
        .disabled(library.isReadOnly)
        .navigationTitle("New Photos")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if inSheet {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(); dismiss() }.bold() }
            }
        }
        .onAppear {
            guard !loaded else { return }
            template = library.importTemplate
            keywordsText = template.keywordsText
            loaded = true
        }
        .onChange(of: template) { if !inSheet && loaded { save() } }
        .onChange(of: keywordsText) { if !inSheet && loaded { save() } }
    }

    func save() {
        guard !library.isReadOnly else { return }
        var t = template
        t.keywords = ImportTemplate.keywords(fromText: keywordsText)
        library.setImportTemplate(t)
    }
}
