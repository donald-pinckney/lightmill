import PhotosUI
import LightmillCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The iPhone and iPad app. iPhone: two tabs, Library (all photos, by date) and
/// Collections (shoots, albums, keywords, labels, trash). iPad: the same sidebar as the
/// Mac, whose albums, keywords and labels also accept photos dragged onto them.
struct LibraryView: View {
    @Environment(Library.self) private var library
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var presenter = Presenter()

    var body: some View {
        Group {
            if sizeClass == .regular { PadRoot() } else { PhoneRoot() }
        }
        .newerLibraryNotice(library)
        .background(Theme.canvas.ignoresSafeArea())
        .toasts()
        .environment(presenter)
        .modifier(Presentations(presenter: presenter))
    }
}

/// What the import and account controls open. Kept at the root so that toolbars and
/// empty states anywhere can open them.
///
/// darktable libraries are imported on the Mac only: nobody keeps one on a phone.
@MainActor @Observable
final class Presenter {
    var importingFiles = false
    var pickingPhotos = false
    var showingAccount = false
    var editingImportTemplate = false
}

/// The file importer, Photos picker and sheets the `Presenter` opens.
///
/// The Photos picker is opened with `.photosPicker(isPresented:)` rather than a
/// `PhotosPicker` inside the + menu: a picker inside a `Menu` never opens.
struct Presentations: ViewModifier {
    @Environment(Library.self) private var library
    @Bindable var presenter: Presenter
    @State private var photosSelection: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: $presenter.importingFiles, allowedContentTypes: Platform.importTypes,
                          allowsMultipleSelection: true) {
                if case .success(let urls) = $0 { library.importFiles(urls) }
            }
            .photosPicker(isPresented: $presenter.pickingPhotos, selection: $photosSelection,
                          matching: .images, preferredItemEncoding: .current)
            .onChange(of: photosSelection) { _, items in
                guard !items.isEmpty else { return }
                // Photos takes a while to hand files over (seconds, more from iCloud), so
                // the library shows them as on their way in at once.
                library.importsPending += items.count
                Task {
                    var failed = 0
                    for item in items {
                        // Moved, not copied: the picked file is the app's own temporary copy.
                        if let file = try? await item.loadTransferable(type: PickedFile.self) {
                            library.importOwnedCopy(file.url, move: true)
                        } else {
                            failed += 1
                        }
                        library.importsPending -= 1
                    }
                    if failed > 0 { library.lastError = String(localized: "Photos couldn't hand over \(failed) photos.") }
                    photosSelection = []
                }
            }
            .sheet(isPresented: $presenter.showingAccount) { AccountSheet() }
            .sheet(isPresented: $presenter.editingImportTemplate) {
                NavigationStack { ImportTemplateView(inSheet: true) }
            }
    }
}

/// The account screen as a sheet, with Done.
struct AccountSheet: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            // Without a cloud, the button shows the credits instead.
            (library.cloud.accountView() ?? AnyView(AcknowledgementsView()))
                .navigationTitle(library.cloud.status == .signedOut ? "" : library.cloud.isAvailable ? "Account" : "About")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        .presentationBackground(Theme.canvas)
    }
}

/// A photo to open in the editor, with the list ← → steps through.
struct PhotoRoute: Hashable {
    let id: String
    let neighbours: [String]
}

struct PhoneRoot: View {
    @Environment(Library.self) private var library
    @State private var libraryPath = NavigationPath()

    var body: some View {
        TabView {
            NavigationStack(path: $libraryPath) {
                ScopeView(scope: .allPhotos, path: $libraryPath, showsAppMenu: true)
                    .lightmillDestinations($libraryPath)
            }
            #if DEBUG
            .task(id: library.photos.count) {
                guard !DebugLaunch.arranges, LocalData.debugEditorTab != nil, libraryPath.isEmpty,
                      let first = library.photos.first else { return }
                libraryPath.append(PhotoRoute(id: first.id, neighbours: library.photos.map(\.id)))
            }
            // Launch arguments that arrange the library and open a screen (DebugLaunch):
            // the album, then the editor on a photo, or culling over the album (ScopeView).
            .task {
                guard let arranged = await library.arrangeForDebugLaunch() else { return }
                if let album = arranged.albumID { libraryPath.append(LibraryScope.album(album)) }
                if arranged.cull == nil, LocalData.debugEditorTab != nil, let id = arranged.open ?? arranged.photoIDs.first {
                    try? await Task.sleep(for: .milliseconds(800))
                    libraryPath.append(PhotoRoute(id: id, neighbours: arranged.photoIDs))
                }
                await library.debugLaunchApplied()
            }
            #endif
            .tabItem { Label("Library", systemImage: "photo.on.rectangle") }

            // On iPhone the split view collapses to a stack: choosing a sidebar item
            // pushes it.
            SplitRoot(title: "Collections", initial: nil, showsAppMenu: false, showsEmptyState: true)
                .tabItem { Label("Collections", systemImage: "rectangle.stack") }
        }
    }
}

struct PadRoot: View {
    var body: some View { SplitRoot(title: "Lightmill", initial: .allPhotos, showsAppMenu: true) }
}

/// Sidebar and library view.
struct SplitRoot: View {
    @Environment(Library.self) private var library
    @Environment(Presenter.self) private var presenter
    let title: LocalizedStringResource
    @State private var scope: LibraryScope?
    @State private var path = NavigationPath()
    let showsAppMenu: Bool
    /// iPhone's Collections tab: with nothing imported, say what goes here instead of
    /// showing empty sections.
    let showsEmptyState: Bool

    init(title: LocalizedStringResource, initial: LibraryScope?, showsAppMenu: Bool, showsEmptyState: Bool = false) {
        self.title = title
        _scope = State(initialValue: initial)
        self.showsAppMenu = showsAppMenu
        self.showsEmptyState = showsEmptyState
    }

    var body: some View {
        NavigationSplitView {
            OrganiserSidebar(scope: $scope)
                .navigationTitle(Text(title))
                .modifier(AppMenu(enabled: showsAppMenu))
                .overlay {
                    // Not while the Trash holds photos: they're still somewhere to go to.
                    if showsEmptyState && library.photos.isEmpty && library.albums.isEmpty && library.trashCount == 0 {
                        // No import button: that's the Library tab's job, and two places to
                        // import from would feel like two apps.
                        EmptyState(symbol: "rectangle.stack", title: "Nothing to organize yet",
                                   message: "Once you've imported photos in Library, their shoots appear here, along with the albums, keywords and color labels you add.")
                            .background(Theme.canvas)
                    }
                }
        } detail: {
            if let scope {
                NavigationStack(path: $path) {
                    ScopeView(scope: scope, path: $path)
                        .lightmillDestinations($path)
                }
                .id(scope)
            } else {
                EmptyState(symbol: "rectangle.stack", title: "Choose a collection",
                           message: "Pick a shoot, album or keyword in the sidebar.")
                    .background(Theme.canvas)
            }
        }
        .onChange(of: scope) { path = NavigationPath() }
    }
}

extension View {
    /// Where library views lead: photos (the editor) and other scopes (a stack, an album).
    func lightmillDestinations(_ path: Binding<NavigationPath>) -> some View {
        navigationDestination(for: PhotoRoute.self) { route in
            PhotoDestination(route: route, path: path)
        }
        .navigationDestination(for: LibraryScope.self) { scope in
            ScopeView(scope: scope, path: path)
        }
    }
}

struct PhotoDestination: View {
    @Environment(Library.self) private var library
    let route: PhotoRoute
    @Binding var path: NavigationPath
    /// The photo shown: the route's, then whichever the filmstrip or keys move to. It
    /// changes in place, without a push for every photo.
    @State private var current: String?
    @State private var tab: ToolTab = .light

    var body: some View {
        let id = current ?? route.id
        if let photo = library.photo(id) ?? (try? library.store.summary(id)) {
            EditorView(session: EditSession(photo: photo, library: library), neighbours: route.neighbours, chosenTab: $tab) { next in
                current = next
            }
            .id(id)
        } else {
            ContentUnavailableView("Photo not found", systemImage: "photo")
        }
    }
}

/// One library view: a scope's photos, narrowed by the search field.
struct ScopeView: View {
    @Environment(Library.self) private var library
    @Environment(Presenter.self) private var presenter
    let scope: LibraryScope
    @Binding var path: NavigationPath
    var showsAppMenu = false

    @State private var search = SearchState()
    @State private var suggested: [SearchToken] = []
    @State private var results: [PhotoSummary] = []
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var applyTool: ApplyTool?
    @State private var applyHits: Set<String> = []
    @State private var sheet: Sheet?
    @State private var cull: CullModel?
    @State private var compare: CompareRequest?
    @State private var confirmEmptyTrash = false

    enum Sheet: Identifiable {
        case keywords([String]), album([String]), applyTool, smartAlbum(SmartAlbumDraft)
        var id: String {
            switch self {
            case .keywords: "keywords"
            case .album: "album"
            case .applyTool: "apply"
            case .smartAlbum: "smart"
            }
        }
    }

    struct Reload: Equatable {
        var revision: Int
        var search: SearchState
        var tool: ApplyTool?
    }

    var selected: [String] { results.map(\.id).filter(selection.contains) }

    var body: some View {
        VStack(spacing: 0) {
            if !(results.isEmpty && search.isEmpty) {
                FilterBar(expression: $search.expression, count: search.isEmpty ? nil : results.count)
                    .background(Theme.canvas)
            }
            content
        }
            .background(Theme.canvas.ignoresSafeArea())
            .navigationTitle(scope.title(library))
            // A compact title and a search field that's always there: a collapsing large
            // title and a search field that hides on scroll made the navigation bar resize
            // during scrolls, snapping the grid mid-gesture.
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Theme.canvas, for: .navigationBar)
            .searchable(text: $search.text, tokens: $search.tokens,
                        placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Keywords, albums, dates, cameras…")) { token in
                FilterLabel(filter: token.filter)
            }
            // Suggestions as rows (suggested tokens didn't show while typing on iOS 26);
            // choosing one adds it to the filter bar in place of the typed text.
            .searchSuggestions {
                ForEach(suggested) { token in
                    FilterLabel(filter: token.filter).searchCompletion(token)
                }
            }
            .onChange(of: search.text) { _, text in
                suggested = library.suggestions(for: text).filter { if case .text = $0 { return false }; return true }
                    .map(SearchToken.init)
            }
            .task(id: Reload(revision: library.revision, search: search, tool: applyTool)) { reload() }
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom) {
                if let tool = applyTool {
                    ApplyBanner(tool: tool, done: { applyTool = nil })
                }
            }
            .sheet(item: $sheet) { s in
                switch s {
                case .keywords(let ids): KeywordEditor(photoIDs: ids)
                case .album(let ids): AlbumPicker(photoIDs: ids)
                case .applyTool: ApplyToolPicker { applyTool = $0; selecting = false }
                case .smartAlbum(let draft): SmartAlbumEditor(draft: draft) { _ in }
                }
            }
            .fullScreenCover(item: $cull) { model in CullView(model: model, title: scope.title(library)) }
            #if DEBUG
            .task {
                // -LightmillCull: culling over the album, its decisions made (DebugLaunch).
                guard case .album(let id) = scope, cull == nil else { return }
                try? await Task.sleep(for: .milliseconds(800))
                if let arranged = DebugLaunch.arranged, arranged.albumID == id { cull = arranged.cull }
            }
            #endif
            .fullScreenCover(item: $compare) { request in CompareView(request: request) }
            .confirmationDialog("Empty the Trash?", isPresented: $confirmEmptyTrash, titleVisibility: .visible) {
                Button("Empty Trash", role: .destructive) { library.emptyTrash() }
            } message: {
                Text("Photos in the Trash are removed from Lightmill on all your devices. The original files aren't touched.")
            }
            .modifier(AppMenu(enabled: showsAppMenu))
            // The selection's toolbar takes the bottom of the screen, as in Photos.
            .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
    }

    @ViewBuilder
    var content: some View {
        if results.isEmpty {
            empty.background(Theme.canvas)
        } else {
            VStack(spacing: 0) {
                if scope == .trash {
                    Text("Photos are deleted 30 days after they're moved to the Trash.")
                        .font(.footnote).foregroundStyle(.secondary).padding(8)
                }
                PhotoGrid(photos: results, grouped: !scope.isManualAlbum(library) && scope != .trash,
                          selection: $selection, selecting: selecting, applyHits: applyTool == nil ? nil : applyHits,
                          applyMark: applyTool.map(library.mark), applyTool: applyTool,
                          applyMany: { ids, add in if let t = applyTool { library.apply(t, to: ids, add: add) } },
                          reorderAlbum: scope.isManualAlbum(library) && !library.isReadOnly ? scope.albumID : nil,
                          open: open, apply: { id in if let t = applyTool { library.apply(t, to: [id]) } },
                          menu: { photo, ids in contextMenu(for: photo, ids: ids) },
                          editsRevision: library.editsRevision)
                    // Photos scroll under the tab bar; the grid insets its content itself.
                    .ignoresSafeArea(edges: .bottom)
            }
        }
    }

    @ViewBuilder
    var empty: some View {
        if scope == .allPhotos && library.photos.isEmpty && search.isEmpty {
            EmptyState(title: "Start your library",
                       message: "Bring in raw files from Files or Photos. Your originals stay where they are.") {
                Group {
                    Button { presenter.importingFiles = true } label: { Label("Import from Files", systemImage: "folder") }
                        .buttonStyle(LightmillButtonStyle(.primary))
                    Button { presenter.pickingPhotos = true } label: { Label("Import from Photos", systemImage: "photo.on.rectangle") }
                        .buttonStyle(LightmillButtonStyle(.secondary))
                }
                .disabled(library.isReadOnly)
                if library.cloud.status == .signedOut {
                    Button("Sign In to Bring Your Library Across") { presenter.showingAccount = true }
                        .buttonStyle(LightmillButtonStyle(.quiet))
                }
            }
        } else if !search.isEmpty {
            EmptyState(symbol: "magnifyingglass", title: "No matches",
                       message: "Nothing here matches that search.") {
                Button("Clear Search") { search = SearchState() }.buttonStyle(LightmillButtonStyle(.secondary))
            }
        } else {
            switch scope {
            case .toCull:
                EmptyState(symbol: "checkmark.circle", title: "All culled",
                           message: "Every photo here has stars or is rejected.")
            case .rejected:
                EmptyState(symbol: "xmark.circle", title: "No rejects",
                           message: "Photos you reject while culling collect here, out of the way.")
            case .trash:
                EmptyState(symbol: "trash", title: "Trash is empty",
                           message: "Photos you delete stay here for 30 days, then go for good.")
            case .album(let id) where library.album(id)?.kind == .album:
                EmptyState(symbol: "rectangle.stack", title: "An empty album",
                           message: "Select photos and choose Add to Album, or use Apply Mode to tap them in.")
            default:
                EmptyState(symbol: scope.symbol(library), title: "No photos",
                           message: "Nothing here yet.")
            }
        }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(!results.isEmpty && selection.count == results.count ? "Deselect All" : "Select All") {
                    selection = selection.count == results.count ? [] : Set(results.map(\.id))
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { selecting = false; selection = [] }.bold()
            }
            ToolbarItemGroup(placement: .bottomBar) { selectionActions }
        }
        if !selecting && applyTool == nil && !results.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") { selecting = true }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    let unmarked = results.filter { $0.rating == 0 && !$0.rejected }.count
                    Button { startCull() } label: { Label("Cull \(unmarked) Unmarked Photos", systemImage: "rectangle.stack.badge.play") }
                        .disabled(unmarked == 0)
                    Button { sheet = .applyTool } label: { Label("Apply Mode…", systemImage: "hand.tap") }
                    if !search.isEmpty {
                        Button { saveSearch() } label: { Label("Save as Smart Album…", systemImage: "gearshape") }
                    }
                    if case .album(let id) = scope, let a = library.album(id), a.kind == .smart {
                        Button { sheet = .smartAlbum(SmartAlbumDraft(albumID: id, name: a.name, query: a.query ?? PhotoQuery())) } label: {
                            Label("Edit Smart Album…", systemImage: "slider.horizontal.3")
                        }
                    }
                    if scope == .trash {
                        Button(role: .destructive) { confirmEmptyTrash = true } label: { Label("Empty Trash…", systemImage: "trash.slash") }
                    }
                    if let undo = library.undoName {
                        Divider()
                        Button { library.undo() } label: { Label("Undo \(undo)", systemImage: "arrow.uturn.backward") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .disabled(library.isReadOnly)
            }
        }
    }

    @ViewBuilder
    var selectionActions: some View {
        let ids = selected
        if library.isReadOnly {
            Spacer()
            compareButton(ids)
            Spacer()
        } else if scope == .trash {
            Button("Put Back") { library.restore(ids); endSelecting() }.disabled(ids.isEmpty)
            Spacer()
            Button("Delete Now", role: .destructive) { library.deleteNow(ids); endSelecting() }.disabled(ids.isEmpty)
        } else {
            Button { sheet = .album(ids) } label: { Image(systemName: "rectangle.stack.badge.plus") }
                .accessibilityLabel("Add to Album")
            if let target = library.album(library.targetAlbumID), target.kind == .album {
                Button("+ \(target.name)") { library.addToAlbum(ids, target.id) }.lineLimit(1)
            }
            Spacer()
            compareButton(ids)
            Spacer()
            Button { sheet = .keywords(ids) } label: { Image(systemName: "tag") }.accessibilityLabel("Keywords")
            Menu {
                ForEach((0...5).reversed(), id: \.self) { s in
                    Button(s == 0 ? String(localized: "No Stars") : String(repeating: "★", count: s)) { library.setRating(s, for: ids) }
                }
                Button("Reject") { library.setRejected(true, for: ids) }
                Divider()
                ForEach(0..<5, id: \.self) { n in
                    Button { library.toggleColorLabel(n, for: ids) } label: { Label { Text(library.labelTitle(n)) } icon: { Thumbnail.labelSwatch(n) } }
                }
            } label: { Image(systemName: "star") }
            .accessibilityLabel("Rate and label")
            Spacer()
            if ids.count > 1 || isManualAlbum || isStack {
                Menu {
                    if ids.count > 1 { Button { library.stack(ids) } label: { Label("Stack", systemImage: "square.stack") } }
                    if case .album(let id) = scope, isManualAlbum {
                        Button { library.removeFromAlbum(ids, id); endSelecting() } label: { Label("Remove from Album", systemImage: "rectangle.stack.badge.minus") }
                    }
                    if isStack {
                        Button { library.removeFromStack(ids); endSelecting() } label: { Label("Remove from Stack", systemImage: "square.stack") }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
            Button(role: .destructive) { library.trash(ids); endSelecting() } label: { Image(systemName: "trash") }
                .accessibilityLabel("Move to Trash")
        }
    }

    /// Side by side, to choose between near-identical shots.
    func compareButton(_ ids: [String]) -> some View {
        Button { compare = CompareRequest(ids: ids, title: scope.title(library)) } label: {
            Image(systemName: "rectangle.split.2x1")
        }
        .accessibilityLabel("Compare")
        .disabled(!(2...CompareRequest.maxPhotos).contains(ids.count))
    }

    var isManualAlbum: Bool { scope.isManualAlbum(library) }
    var isStack: Bool { if case .stack = scope { return true }; return false }

    // MARK: Actions

    func reload() {
        results = library.photos(matching: search.query(in: scope), collapseStacks: scope.collapsesStacks && search.isEmpty)
        applyHits = applyTool.map(library.photosHaving) ?? []
        selection.formIntersection(results.map(\.id))
        // Nothing left to select (everything trashed, say): leave Select mode.
        if results.isEmpty { selecting = false }
    }

    /// After an action that takes the selected photos out of this view (Trash, Delete
    /// Now, Put Back, Remove from Album or Stack), Select mode ends, as in Photos.
    func endSelecting() {
        selection = []
        selecting = false
    }

    func open(_ id: String) {
        if let p = results.first(where: { $0.id == id }), p.stackSize > 1, let stack = p.stackID, scope.collapsesStacks {
            path.append(LibraryScope.stack(stack))
        } else {
            path.append(PhotoRoute(id: id, neighbours: results.map(\.id)))
        }
    }

    func startCull() {
        var q = search.query(in: scope)
        q.all.append(.unmarked)
        if let session = try? CullSession(store: library.store, query: q) { cull = CullModel(session: session) }
    }

    func saveSearch() {
        let q = search.smartAlbumQuery(in: scope)
        let name = library.store.describe(search.expression)
        sheet = .smartAlbum(SmartAlbumDraft(albumID: nil, name: name.isEmpty ? search.text : name, query: q))
    }
}

extension ScopeView {
    /// A photo's context menu (for it, or for the selection it's part of), as UIKit's
    /// menu for the grid.
    func contextMenu(for photo: PhotoSummary, ids: [String]) -> UIMenu {
        func action(_ title: LocalizedStringResource, _ symbol: String? = nil, destructive: Bool = false,
                    _ run: @escaping () -> Void) -> UIAction {
            UIAction(title: String(localized: title), image: symbol.flatMap { UIImage(systemName: $0) },
                     attributes: destructive ? .destructive : []) { _ in run() }
        }
        if library.isReadOnly {
            // Only what looks at the photo.
            return UIMenu(children: photo.stackID.map { stack in
                [action("Show Stack", "square.stack") { path.append(LibraryScope.stack(stack)) }]
            } ?? [])
        }
        if scope == .trash {
            return UIMenu(children: [
                action("Put Back", "arrow.uturn.backward") { library.restore(ids) },
                action("Delete Now", "trash.slash", destructive: true) { library.deleteNow(ids) },
            ])
        }
        let rating = UIMenu(title: String(localized: "Rating"), image: UIImage(systemName: "star"), children: (0...5).reversed().map { s in
            action(s == 0 ? "No Stars" : .verbatim(String(repeating: "★", count: s))) { library.setRating(s, for: ids) }
        })
        let label = UIMenu(title: String(localized: "Color Label"), image: UIImage(systemName: "circle.hexagongrid"), children: (0..<5).map { n in
            UIAction(title: library.labelTitle(n), image: Thumbnail.labelSwatchImage(n),
                     state: photo.colorLabels.contains(n) ? .on : .off) { _ in library.toggleColorLabel(n, for: ids) }
        })
        let marks: [UIMenuElement] = [
            rating,
            action(photo.rejected ? "Un-reject" : "Reject", "xmark.circle") { library.setRejected(!photo.rejected, for: ids) },
            label,
        ]

        var organise: [UIMenuElement] = [action("Add to Album…", "rectangle.stack.badge.plus") { sheet = .album(ids) }]
        if let target = library.album(library.targetAlbumID), target.kind == .album {
            organise.append(action("Add to “\(target.name)”", "plus") { library.addToAlbum(ids, target.id) })
        }
        organise.append(action("Keywords…", "tag") { sheet = .keywords(ids) })
        if let stack = photo.stackID {
            organise.append(action("Show Stack", "square.stack") { path.append(LibraryScope.stack(stack)) })
            organise.append(action("Make Stack Cover", "star.square") { library.setStackCover(photo.id) })
            organise.append(action("Unstack", "square.stack.3d.down.right") { library.unstack(stack) })
        }
        if case .album(let id) = scope, library.album(id)?.kind == .album {
            organise.append(action("Make Album Cover", "photo") { library.setCover(photo.id, forAlbum: id) })
            organise.append(action("Remove from Album", "rectangle.stack.badge.minus") { library.removeFromAlbum(ids, id) })
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: marks),
            UIMenu(options: .displayInline, children: organise),
            UIMenu(options: .displayInline, children: [
                action("Move to Trash", "trash", destructive: true) { library.trash(ids) },
            ]),
        ])
    }
}

/// The account button and the + (import) menu. What they open is in `Presentations`.
struct AppMenu: ViewModifier {
    var enabled = true
    @Environment(Library.self) private var library
    @Environment(Presenter.self) private var presenter

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { presenter.showingAccount = true } label: {
                        switch library.cloud.status {
                        case .unavailable: Image(systemName: "info.circle")
                        case .signedOut: Image(systemName: "person.crop.circle")
                        case .syncing: Image(systemName: "arrow.triangle.2.circlepath")
                        case .failed: Image(systemName: "exclamationmark.icloud")
                        case .idle: Image(systemName: "checkmark.icloud")
                        }
                    }
                    .accessibilityLabel(library.cloud.isAvailable ? "Account and sync" : "About Lightmill")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { presenter.importingFiles = true } label: { Label("From Files", systemImage: "folder") }
                        Button { presenter.pickingPhotos = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
                        Divider()
                        Button { presenter.editingImportTemplate = true } label: {
                            Label("Metadata for New Photos…", systemImage: "text.badge.plus")
                        }
                    } label: { Image(systemName: "plus") }
                    .disabled(library.isReadOnly)
                    .accessibilityLabel("Add photos")
                }
            }
        } else {
            content
        }
    }
}

/// A file handed over by the Photos picker, copied out before the picker deletes it.
/// The raw is preferred when the photo has one (RAW, RAW+JPEG, ProRAW); otherwise the
/// image as it is in Photos (`preferredItemEncoding: .current` keeps HEIC as HEIC).
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .rawImage) { received in try copy(received.file) }
        FileRepresentation(importedContentType: .image) { received in try copy(received.file) }
    }

    /// Each file gets its own folder, so two photos with the same name don't collide.
    static func copy(_ file: URL) throws -> PickedFile {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: dest)
        return PickedFile(url: dest)
    }
}
