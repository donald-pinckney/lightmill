import LightmillCore
import SwiftUI

/// Apply mode: pick a tool (a keyword, label, rating, album or reject), then tap photos
/// to toggle it on each. The banner says what's being applied. Each photo that has it
/// shows it: its own label dot, stars or reject mark grows (one mark per fact, not a
/// second one beside it), and a keyword or album, which photos don't otherwise show,
/// gets a chip naming it. Not a tick, which would read as selecting photos for later.
/// To apply something else, finish and start again.
struct ApplyBanner: View {
    @Environment(Library.self) private var library
    let tool: ApplyTool
    let done: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: library.symbol(of: tool))
                .foregroundStyle(library.tint(of: tool))
            VStack(alignment: .leading, spacing: 1) {
                Text("Applying \(library.title(of: tool))").font(.headline).lineLimit(1)
                Text("Tap or drag across photos to add it or take it off").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Done", action: done).buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }
}

/// What apply mode shows on a photo that has the tool: its own badge, emphasised, or
/// (for keywords and albums) a chip naming the tool.
struct ApplyMark: Equatable {
    /// Badges every photo already shows.
    enum Badge: Equatable { case label(Int), stars, reject }
    /// The photo's own badge that shows the tool; nil for a chip.
    var badge: Badge?
    /// The chip's SF Symbol, drawn in the tint.
    var symbol: String?
    var title: String
    var tint: Color
}

/// How the tools look.
extension Library {
    func symbol(of tool: ApplyTool) -> String {
        switch tool {
        case .keyword: "tag"
        case .colorLabel: "circle.fill"
        case .rating: "star.fill"
        case .album: "rectangle.stack"
        case .reject: "xmark.circle"
        }
    }

    /// The tool's colour: the label's own, red for reject, the accent otherwise.
    func tint(of tool: ApplyTool) -> Color {
        switch tool {
        case .colorLabel(let n): Thumbnail.labelColors[min(n, 4)]
        case .reject: Theme.reject
        case .rating: .yellow
        default: Theme.accent
        }
    }

    /// How apply mode marks the photos that have the tool.
    func mark(of tool: ApplyTool) -> ApplyMark {
        switch tool {
        case .rating(let n): ApplyMark(badge: .stars, title: String(repeating: "★", count: n), tint: tint(of: tool))
        case .reject: ApplyMark(badge: .reject, title: String(localized: "Rejected"), tint: tint(of: tool))
        case .colorLabel(let n): ApplyMark(badge: .label(n), title: title(of: tool), tint: tint(of: tool))
        case .keyword: ApplyMark(symbol: "tag.fill", title: title(of: tool), tint: tint(of: tool))
        case .album: ApplyMark(symbol: "rectangle.stack.fill", title: title(of: tool), tint: tint(of: tool))
        }
    }
}

/// The apply-mode chip, for SwiftUI grids (the iPhone/iPad grid draws its own in UIKit).
struct ApplyChip: View {
    let mark: ApplyMark

    var body: some View {
        HStack(spacing: 3) {
            if let symbol = mark.symbol { Image(systemName: symbol).foregroundStyle(mark.tint) }
            Text(mark.title).foregroundStyle(mark.symbol == nil ? mark.tint : .white).lineLimit(1)
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(.black.opacity(0.62), in: Capsule())
    }
}

/// Chooses the tool for apply mode.
struct ApplyToolPicker: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let pick: (ApplyTool) -> Void
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Rating") {
                    HStack {
                        ForEach(1...5, id: \.self) { n in
                            Button(String(repeating: "★", count: n)) { choose(.rating(n)) }
                                .buttonStyle(.bordered).font(.caption).fixedSize()
                        }
                    }
                    Button { choose(.reject) } label: { Label("Reject", systemImage: "xmark.circle") }
                }
                Section("Color label") {
                    ForEach(0..<5, id: \.self) { n in
                        Button { choose(.colorLabel(n)) } label: {
                            Label { Text(library.labelTitle(n)) } icon: { Circle().fill(Thumbnail.labelColors[n]).frame(width: 12, height: 12) }
                        }
                    }
                }
                Section("Keyword") {
                    KeywordSearchField(text: $text) { path in
                        if let id = try? library.store.ensureKeyword(path: path) {
                            library.refresh()
                            choose(.keyword(id))
                        }
                    } pickExisting: { id in choose(.keyword(id)) }
                    if text.isEmpty {
                        ForEach(library.recentKeywordIDs.filter { library.keyword($0) != nil }, id: \.self) { id in
                            Button { choose(.keyword(id)) } label: { Label(library.keywordTitle(id), systemImage: "clock") }
                        }
                    }
                }
                Section("Album") {
                    ForEach(library.albums.filter { $0.kind == .album }) { a in
                        Button { choose(.album(a.id)) } label: {
                            Label(library.albumPath(a.id), systemImage: a.id == library.targetAlbumID ? "star.square.on.square" : "rectangle.stack")
                        }
                    }
                }
            }
            .navigationTitle("Apply")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 480)
        #endif
    }

    func choose(_ tool: ApplyTool) {
        pick(tool)
        dismiss()
    }
}

/// A text field that suggests existing keywords (as full paths) and offers to create a
/// new one. Typing "Places > Iceland" creates the hierarchy.
struct KeywordSearchField: View {
    @Environment(Library.self) private var library
    @Binding var text: String
    let create: ([String]) -> Void
    let pickExisting: (String) -> Void
    /// Typing goes straight in: the field is what the sheet is for.
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Find or create a keyword", text: $text)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #else
            // In a Mac list a plain field reads as a label; a bordered one as a field.
            .textFieldStyle(.roundedBorder)
            #endif
            .focused($focused)
            .onAppear { DispatchQueue.main.async { focused = true } }
            .onSubmit(submit)
        let path = Library.keywordPath(typed: text)
        if !path.isEmpty {
            let matches = library.suggestKeywords(path.last!)
            ForEach(matches, id: \.last?.id) { match in
                Button { pickExisting(match.last!.id); text = "" } label: {
                    Label(match.map(\.name).joined(separator: " › "), systemImage: "tag")
                }
            }
            let exists = matches.contains { m in m.map { LightmillStore.normalizedKeywordName($0.name) } == path.map(LightmillStore.normalizedKeywordName) }
            if !exists {
                Button { create(path); text = "" } label: {
                    Label("Create “\(path.joined(separator: " › "))”", systemImage: "plus")
                }
            }
        }
    }

    func submit() {
        let path = Library.keywordPath(typed: text)
        guard !path.isEmpty else { return }
        if let first = library.suggestKeywords(path.last!).first,
           first.map({ LightmillStore.normalizedKeywordName($0.name) }) == path.map(LightmillStore.normalizedKeywordName)
            || (path.count == 1 && LightmillStore.normalizedKeywordName(first.last!.name) == LightmillStore.normalizedKeywordName(path[0])) {
            pickExisting(first.last!.id)
        } else {
            create(path)
        }
        text = ""
    }
}

/// Keywords for a selection: what's on the photos (tap one that only some have to add it
/// to all; × removes it from all), a search to add more, and recent keywords.
struct KeywordEditor: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let photoIDs: [String]
    @State private var text = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    KeywordSearchField(text: $text) { path in
                        library.addKeyword(typed: path.joined(separator: " > "), to: photoIDs)
                    } pickExisting: { id in
                        library.addKeyword(id, to: photoIDs)
                    }
                }
                let usage = library.keywordUsage(on: photoIDs)
                if !usage.isEmpty {
                    Section(photoIDs.count == 1 ? "On this photo" : "On these photos") {
                        ForEach(usage, id: \.keyword.id) { item in
                            HStack {
                                Button {
                                    if item.count < photoIDs.count { library.addKeyword(item.keyword.id, to: photoIDs) }
                                } label: {
                                    VStack(alignment: .leading) {
                                        Text(library.keywordTitle(item.keyword.id))
                                        if item.count < photoIDs.count {
                                            Text("On \(item.count) of \(photoIDs.count) — tap to add to all")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                Button { library.removeKeyword(item.keyword.id, from: photoIDs) } label: {
                                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(item.keyword.name)")
                            }
                        }
                    }
                }
                let recent = library.recentKeywordIDs.filter { id in library.keyword(id) != nil && !usage.contains { $0.keyword.id == id } }
                if text.isEmpty && !recent.isEmpty {
                    Section("Recent") {
                        ForEach(recent, id: \.self) { id in
                            Button { library.addKeyword(id, to: photoIDs) } label: { Label(library.keywordTitle(id), systemImage: "plus.circle") }
                        }
                    }
                }
            }
            .navigationTitle(photoIDs.count == 1 ? "Keywords" : "Keywords for \(photoIDs.count) Photos")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 440)
        #endif
    }
}

/// "Add to Album": the target album first, then every album (searchable), and a new one.
struct AlbumPicker: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let photoIDs: [String]
    @State private var search = ""
    @State private var naming = false
    @State private var newName = ""

    var albums: [Album] {
        library.albums.filter { $0.kind == .album }
            .filter { search.isEmpty || library.albumPath($0.id).localizedCaseInsensitiveContains(search) }
            .sorted { library.albumPath($0.id).localizedStandardCompare(library.albumPath($1.id)) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { naming = true } label: { Label("New Album…", systemImage: "plus.rectangle.on.rectangle") }
                }
                if let target = library.album(library.targetAlbumID), target.kind == .album, search.isEmpty {
                    Section("Last used") { row(target) }
                }
                Section("Albums") { ForEach(albums) { row($0) } }
            }
            .searchable(text: $search, prompt: "Albums")
            .navigationTitle("Add \(photoIDs.count) Photos to Album")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New Album", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Cancel", role: .cancel) { newName = "" }
                Button("Create") {
                    library.createAlbum(newName, with: photoIDs)
                    newName = ""
                    dismiss()
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 440)
        #endif
    }

    func row(_ a: Album) -> some View {
        Button {
            library.addToAlbum(photoIDs, a.id)
            dismiss()
        } label: {
            HStack {
                Label(library.albumPath(a.id), systemImage: "rectangle.stack")
                Spacer()
                Text("\(library.count(PhotoQuery(all: [.album(a.id)])))").foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}
