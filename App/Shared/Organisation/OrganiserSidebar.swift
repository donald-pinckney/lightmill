import LightmillCore
import SwiftUI

/// A node of the album or keyword tree, for `OutlineGroup`.
struct TreeNode: Identifiable, Hashable {
    let id: String
    var children: [TreeNode]?
}

/// The library's sidebar, on the Mac and iPad (and as the Albums tab on iPhone): views,
/// shoots, albums and folders, keywords, colour labels and the trash. Albums, keywords,
/// labels, Rejected and Trash accept dragged photos.
struct OrganiserSidebar<Footer: View>: View {
    @Environment(Library.self) private var library
    @Binding var scope: LibraryScope?
    @ViewBuilder var footer: () -> Footer

    @State private var renaming: Renaming?
    @State private var newName = ""
    @State private var creating: (kind: Album.Kind, parent: String?)?
    @State private var smartDraft: SmartAlbumDraft?
    @State private var deleting: LibraryScope?
    @AppStorage("sidebar.shoots") private var showShoots = true
    @AppStorage("sidebar.albums") private var showAlbums = true
    @AppStorage("sidebar.keywords") private var showKeywords = false
    @AppStorage("sidebar.labels") private var showLabels = false

    enum Renaming: Identifiable {
        case album(String), keyword(String), shoot(String), label(Int)
        var id: String {
            switch self {
            case .album(let s): "a" + s
            case .keyword(let s): "k" + s
            case .shoot(let s): "s" + s
            case .label(let n): "l\(n)"
            }
        }
    }

    var body: some View {
        // Sections appear once they have something in them, so a new library isn't a
        // page of empty headings.
        let hasPhotos = !library.photos.isEmpty
        List(selection: $scope) {
            Section("Library") {
                row(.allPhotos, count: library.photos.filter { !$0.rejected }.count)
                if hasPhotos {
                    row(.toCull, count: library.photos.filter { $0.rating == 0 && !$0.rejected }.count)
                    row(.rejected, count: library.photos.filter(\.rejected).count)
                }
            }
            // A shoot whose photos are all in the Trash (or gone) isn't listed; Put Back
            // brings it back (#33).
            let shoots = library.shoots.filter { $0.photoCount > 0 }
            if !shoots.isEmpty {
                Section("Shoots", isExpanded: $showShoots) {
                    ForEach(shoots) { s in
                        row(.shoot(s.id), count: s.photoCount)
                            .changesMenu(library) {
                                Button("Rename…") { startRename(.shoot(s.id), s.name) }
                                Button("Delete…", role: .destructive) { deleting = .shoot(s.id) }
                            }
                    }
                }
            }
            if hasPhotos || !library.albums.isEmpty {
                Section(isExpanded: $showAlbums) {
                    if library.albums.isEmpty {
                        Button { newName = ""; creating = (.album, nil) } label: {
                            Label("New Album", systemImage: "plus")
                        }
                        // The icon in the button's colour: a sidebar tints icons with the
                        // system accent, which left a blue plus beside orange text.
                        .listItemTint(Theme.accent)
                        .disabled(library.isReadOnly)
                    }
                    OutlineGroup(albumTree(nil), children: \.children) { node in
                        albumRow(node.id)
                    }
                } header: {
                    HStack {
                        Text("Albums")
                        Spacer()
                        newMenu(in: nil)
                    }
                }
            }
            if !library.keywords.isEmpty {
                Section("Keywords", isExpanded: $showKeywords) {
                    OutlineGroup(keywordTree(nil), children: \.children) { node in
                        keywordRow(node.id)
                    }
                }
            }
            if hasPhotos {
                Section("Color Labels", isExpanded: $showLabels) {
                    ForEach(0..<5, id: \.self) { n in
                        row(.label(n), count: library.photos.filter { $0.colorLabels.contains(n) }.count) {
                            Circle().fill(Thumbnail.labelColors[n]).frame(width: 10, height: 10)
                        }
                        .changesMenu(library) { Button("Rename…") { startRename(.label(n), library.labelTitle(n)) } }
                    }
                }
            }
            if hasPhotos || library.trashCount > 0 {
                Section {
                    row(.trash, count: library.trashCount)
                        .changesMenu(library) {
                            Button("Empty Trash…", role: .destructive) { deleting = .trash }.disabled(library.trashCount == 0)
                        }
                }
            }
            footer()
        }
        .listStyle(.sidebar)
        #if os(iOS)
        .lightmillList()
        #endif
        .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { target in
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { rename(target) }
        }
        .alert(creating?.kind == .folder ? "New Folder" : "New Album",
               isPresented: Binding(get: { creating != nil }, set: { if !$0 { creating = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if let c = creating, let id = library.createAlbum(newName, kind: c.kind, in: c.parent) { scope = .album(id) }
                newName = ""
            }
        }
        .sheet(item: $smartDraft) { draft in SmartAlbumEditor(draft: draft) { id in scope = .album(id) } }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(deleteButton, role: .destructive) { confirmDelete() }
        } message: {
            Text(deleteMessage)
        }
    }

    // MARK: Rows

    func row(_ s: LibraryScope, count: Int) -> some View {
        row(s, count: count) { Image(systemName: s.symbol(library)) }
    }

    func row(_ s: LibraryScope, count: Int?, @ViewBuilder icon: () -> some View) -> some View {
        let icon = icon()
        return SidebarDropRow(scope: s) {
            Label {
                HStack {
                    Text(s.title(library)).lineLimit(1)
                    Spacer()
                    if let count, count > 0 { Text("\(count)").foregroundStyle(.secondary).monospacedDigit() }
                }
            } icon: { icon }
        }
        .tag(s)
    }

    func albumRow(_ id: String) -> some View {
        let a = library.album(id)
        return row(.album(id), count: a?.kind == .folder ? nil : library.count(PhotoQuery(all: [.album(id)]))) {
            Image(systemName: LibraryScope.album(id).symbol(library))
        }
        .changesMenu(library) {
            if a?.kind == .folder {
                newMenuItems(in: id)
                Divider()
            }
            Button("Rename…") { startRename(.album(id), a?.name ?? "") }
            if a?.kind == .smart, let a {
                Button("Edit Smart Album…") { smartDraft = SmartAlbumDraft(albumID: id, name: a.name, query: a.query ?? PhotoQuery()) }
            }
            if a?.kind == .album, library.targetAlbumID != id {
                Button("Use for “Add to Album”") { library.targetAlbumID = id }
            }
            Menu("Move To") {
                Button("Top Level") { library.moveAlbum(id, into: nil) }
                ForEach(library.albums.filter { $0.kind == .folder && $0.id != id }) { f in
                    Button(library.albumPath(f.id)) { library.moveAlbum(id, into: f.id) }
                }
            }
            Divider()
            Button("Delete…", role: .destructive) { deleting = .album(id) }
        }
    }

    func keywordRow(_ id: String) -> some View {
        row(.keyword(id), count: library.keywordCounts[id] ?? 0)
            .changesMenu(library) {
                Button("Rename…") { startRename(.keyword(id), library.keyword(id)?.name ?? "") }
                Menu("Merge Into") {
                    ForEach(library.keywords.filter { $0.id != id }.sorted { library.keywordTitle($0.id) < library.keywordTitle($1.id) }) { k in
                        Button(library.keywordTitle(k.id)) { library.mergeKeyword(id, into: k.id) }
                    }
                }
                Menu("Move Under") {
                    Button("Top Level") { library.moveKeyword(id, under: nil) }
                    ForEach(library.keywords.filter { $0.id != id }.sorted { library.keywordTitle($0.id) < library.keywordTitle($1.id) }) { k in
                        Button(library.keywordTitle(k.id)) { library.moveKeyword(id, under: k.id) }
                    }
                }
                Divider()
                Button("Delete…", role: .destructive) { deleting = .keyword(id) }
            }
    }

    func newMenu(in parent: String?) -> some View {
        Menu { newMenuItems(in: parent) } label: { Image(systemName: "plus") }
            #if os(macOS)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            #endif
            .fixedSize()
            .disabled(library.isReadOnly)
            .accessibilityLabel("New album, smart album or folder")
    }

    @ViewBuilder
    func newMenuItems(in parent: String?) -> some View {
        Button("New Album…") { newName = ""; creating = (.album, parent) }
        Button("New Smart Album…") { smartDraft = SmartAlbumDraft(albumID: nil, name: "", query: PhotoQuery(), parent: parent) }
        Button("New Folder…") { newName = ""; creating = (.folder, parent) }
    }

    // MARK: Trees

    func albumTree(_ parent: String?) -> [TreeNode] {
        let ids = Set(library.albums.map(\.id))
        return library.albums
            .filter { a in (a.parentID.flatMap { ids.contains($0) ? $0 : nil }) == parent }
            .map { a in
                let kids = a.kind == .folder ? albumTree(a.id) : []
                return TreeNode(id: a.id, children: kids.isEmpty ? nil : kids)
            }
    }

    func keywordTree(_ parent: String?) -> [TreeNode] {
        let ids = Set(library.keywords.map(\.id))
        return library.keywords
            .filter { k in (k.parentID.flatMap { ids.contains($0) ? $0 : nil }) == parent }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .map { k in
                let kids = keywordTree(k.id)
                return TreeNode(id: k.id, children: kids.isEmpty ? nil : kids)
            }
    }

    // MARK: Actions

    func startRename(_ target: Renaming, _ current: String) {
        newName = current
        renaming = target
    }

    func rename(_ target: Renaming) {
        switch target {
        case .album(let id): library.renameAlbum(id, to: newName)
        case .keyword(let id): library.renameKeyword(id, to: newName)
        case .shoot(let id): library.renameShoot(id, to: newName)
        case .label(let n): library.setLabelName(n, newName)
        }
        renaming = nil
    }

    var deleteButton: LocalizedStringKey {
        switch deleting {
        case .trash: "Empty Trash"
        case .shoot: "Move to Trash"
        default: "Delete"
        }
    }

    var deleteTitle: String {
        switch deleting {
        case .trash: String(localized: "Empty the Trash?")
        case .album(let id): String(localized: "Delete “\(library.album(id)?.name ?? "")”?")
        case .keyword(let id): String(localized: "Delete the keyword “\(library.keyword(id)?.name ?? "")”?")
        case .shoot(let id): String(localized: "Delete the shoot “\(library.shoots.first { $0.id == id }?.name ?? "")”?")
        default: ""
        }
    }

    var deleteMessage: String {
        switch deleting {
        case .trash: String(localized: "\(library.trashCount) photos will be removed from Lightmill on all your devices. The original files aren't touched. This can't be undone.")
        case .album(let id) where library.album(id)?.kind == .folder: String(localized: "Everything in the folder is deleted too. The photos stay in your library.")
        case .album: String(localized: "The photos stay in your library.")
        case .keyword: String(localized: "It's removed from every photo, along with the keywords under it.")
        case .shoot(let id): String(localized: "Its \(library.shoots.first { $0.id == id }?.photoCount ?? 0) photos move to the Trash. The original files aren't touched.")
        default: ""
        }
    }

    func confirmDelete() {
        switch deleting {
        case .trash: library.emptyTrash()
        case .album(let id): if scope == .album(id) { scope = .allPhotos }; library.deleteAlbum(id)
        case .keyword(let id): if scope == .keyword(id) { scope = .allPhotos }; library.deleteKeyword(id)
        case .shoot(let id): if scope == .shoot(id) { scope = .allPhotos }; library.trashShoot(id)
        default: break
        }
        deleting = nil
    }
}

/// A sidebar row that takes dropped photos anywhere across it, and shows that it will. The
/// drop area was the row's text alone, so the row lit up only near its edges (the Mac
/// session, 2026-12-10).
struct SidebarDropRow<Content: View>: View {
    @Environment(Library.self) private var library
    let scope: LibraryScope
    @ViewBuilder var content: () -> Content
    @State private var targeted = false

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .background {
                if targeted && library.acceptsDrop(on: scope) {
                    RoundedRectangle(cornerRadius: 6).fill(Theme.accent.opacity(0.25))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.accent, lineWidth: 2))
                        .padding(-4)
                }
            }
            .dropDestination(for: String.self) { items, _ in
                library.drop(PhotoDrag.ids(items), on: scope)
            } isTargeted: { targeted = $0 }
    }
}

extension OrganiserSidebar where Footer == EmptyView {
    init(scope: Binding<LibraryScope?>) {
        self.init(scope: scope, footer: { EmptyView() })
    }
}

// MARK: - Smart albums

/// A smart album being created or edited.
struct SmartAlbumDraft: Identifiable {
    var albumID: String?
    var name: String
    var query: PhotoQuery
    var parent: String? = nil
    var id: String { albumID ?? "new" }
}

/// Edits a smart album's rules: the filter bar's sentence (choices combined with and /
/// or / but not, read left to right), plus typed suggestions. Rules from before sentences
/// existed are folded into the sentence when they can be said exactly; otherwise they
/// show apart, and can be removed.
struct SmartAlbumEditor: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let draft: SmartAlbumDraft
    let saved: (String) -> Void
    @State private var name: String
    @State private var expression: FilterExpression
    @State private var all: [PhotoFilter]
    @State private var any: [[PhotoFilter]]
    @State private var text = ""

    init(draft: SmartAlbumDraft, saved: @escaping (String) -> Void) {
        self.draft = draft
        self.saved = saved
        let q = draft.query.folded() ?? draft.query
        _name = State(initialValue: draft.name)
        _expression = State(initialValue: q.expression)
        _all = State(initialValue: q.all)
        _any = State(initialValue: q.any.filter { !$0.isEmpty })
    }

    var query: PhotoQuery {
        PhotoQuery(all: all, any: any.filter { !$0.isEmpty }, expression: expression, sort: draft.query.sort, descending: draft.query.descending)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name", text: $name) }
                Section {
                    FilterBar(expression: $expression)
                        .listRowInsets(EdgeInsets())
                    TextField("Or type a keyword, album, year, camera, ★…", text: $text)
                        .autocorrectionDisabled()
                    ForEach(library.suggestions(for: text), id: \.self) { f in
                        Button { expression.add(f); text = "" } label: { FilterLabel(filter: f) }
                    }
                } header: {
                    Text("Photos")
                } footer: {
                    Text("Tap and, or or but not to change how a choice combines. The sentence reads left to right.")
                }
                if !all.isEmpty {
                    Section("…and all of") { rules($all) }
                }
                ForEach(any.indices, id: \.self) { i in
                    Section("…and any of") { rules($any[i]) }
                }
                Section {
                    Text("\(library.count(query)) photos match").foregroundStyle(.secondary)
                }
            }
            .navigationTitle(draft.albumID == nil ? "New Smart Album" : "Edit Smart Album")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (expression.isEmpty && all.isEmpty && any.allSatisfy(\.isEmpty)))
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    @ViewBuilder
    func rules(_ list: Binding<[PhotoFilter]>) -> some View {
        ForEach(Array(list.wrappedValue.enumerated()), id: \.offset) { i, f in
            HStack {
                FilterLabel(filter: f)
                Spacer()
                Button { list.wrappedValue.remove(at: i) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.red) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove rule")
            }
        }
    }

    func save() {
        if let id = draft.albumID {
            if name != draft.name { library.renameAlbum(id, to: name) }
            library.setQuery(query, forSmartAlbum: id)
            saved(id)
        } else if let id = library.createAlbum(name, kind: .smart, in: draft.parent, query: query) {
            saved(id)
        }
        dismiss()
    }
}
