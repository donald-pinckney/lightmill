import LightmillCore
import SwiftUI
import UniformTypeIdentifiers

/// One-time import of a darktable library: pick its `library.db`, then the folder holding
/// the raw files. Edits, ratings, rejects, colour labels and tags come across. To go back
/// to darktable later, use "Write darktable Sidecars" and import the folder in darktable.
struct DarktableImportView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var libraryURL: URL?
    @State private var folderURL: URL?
    @State private var pickingLibrary = false
    @State private var pickingFolder = false
    @State private var result: DarktableTransfer.ImportResult?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { pickingLibrary = true } label: {
                        LabeledContent("Library", value: libraryURL?.lastPathComponent ?? "Choose library.db…")
                    }
                    Button { pickingFolder = true } label: {
                        LabeledContent("Photos folder", value: folderURL?.lastPathComponent ?? "Choose folder…")
                    }
                } footer: {
                    Text("darktable keeps its library in ~/.config/darktable/library.db (on a Mac, ~/.config/darktable or ~/Library/Application Support/darktable). Lightmill finds each photo by file name inside the folder you choose, including subfolders.")
                }
                if let result {
                    Section {
                        Text("Imported \(result.added.count) photo\(result.added.count == 1 ? "" : "s") with their edits.")
                        if !result.alreadyPresent.isEmpty {
                            Text("\(result.alreadyPresent.count) were already in Lightmill and were left as they are.")
                                .foregroundStyle(.secondary)
                        }
                        if !result.missing.isEmpty {
                            Text("\(result.missing.count) weren't in the chosen folder.").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Import darktable Library")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        if let libraryURL, let folderURL {
                            result = library.importDarktable(library: libraryURL, photoFolder: folderURL)
                        }
                    }
                    .disabled(libraryURL == nil || folderURL == nil)
                }
            }
            .fileImporter(isPresented: $pickingLibrary, allowedContentTypes: [UTType(filenameExtension: "db") ?? .data, .data]) {
                if case .success(let url) = $0 { libraryURL = url }
            }
            .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder]) {
                if case .success(let url) = $0 { folderURL = url }
            }
        }
    }
}
