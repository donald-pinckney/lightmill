import LightmillCore
import SwiftUI
import UniformTypeIdentifiers

enum MacMode: String { case library, develop, cull, compare }

/// What the window shows, and whether the sidebar shows beside it. That's remembered
/// (between launches too) for Develop apart from the rest of the window: Develop starts
/// without the sidebar, as it's about the library. Someone who opens it there finds it open
/// there next time.
///
/// Together in one value because the split view reports the sidebar hidden through a
/// binding from before Develop opened: that must count for Develop, not for the library.
struct MacLayout {
    var mode: MacMode = .library
    private var library = LocalData.defaults.object(forKey: "sidebar.library") as? Bool ?? true
    private var develop = LocalData.defaults.object(forKey: "sidebar.develop") as? Bool ?? false

    var columns: NavigationSplitViewVisibility {
        get { (mode == .develop ? develop : library) ? .all : .detailOnly }
        set {
            let shows = newValue != .detailOnly
            if mode == .develop { develop = shows } else { library = shows }
            LocalData.defaults.set(shows, forKey: mode == .develop ? "sidebar.develop" : "sidebar.library")
        }
    }
}

/// Sheets the Mac window shows.
enum MacSheet: Identifiable {
    case keywords([String]), album([String]), applyTool, smartAlbum(SmartAlbumDraft), darktable, info(String)
    var id: String {
        switch self {
        case .info: "info"
        case .keywords: "keywords"
        case .album: "album"
        case .applyTool: "apply"
        case .smartAlbum: "smart"
        case .darktable: "darktable"
        }
    }
}

/// Actions the menu bar can trigger in the frontmost window.
struct LightmillActions {
    var importPhotos: () -> Void
    var importDarktable: () -> Void
    var exportSelected: () -> Void
    var writeSidecars: () -> Void
    var showLibrary: () -> Void
    var showDevelop: () -> Void
    var syncNow: () -> Void
    /// ⌘F: the library's search field, or in Develop, which hasn't got it, its tools.
    var find: () -> Void
    var hasSelection: Bool
    /// How many photos are selected (not counting a photo that's only focused).
    var selectedCount: Int
    var selectAll: () -> Void
    var selectNone: () -> Void
    // Organising
    var mode: MacMode
    var undo: () -> Void
    var redo: () -> Void
    var undoName: String?
    var redoName: String?
    var newAlbum: (Album.Kind) -> Void
    var saveSearch: (() -> Void)?
    var addToAlbum: () -> Void
    var addToTarget: (() -> Void)?
    var targetName: String?
    var keywords: () -> Void
    /// Nil unless one photo is chosen.
    var info: (() -> Void)?
    var stack: () -> Void
    var unstack: (() -> Void)?
    /// Move to Trash, or in the Trash, Delete Now (after asking).
    var trash: () -> Void
    /// The Trash is showing: ⌘⌫ deletes for good there (#32).
    var inTrash: Bool
    var emptyTrash: () -> Void
    var cull: () -> Void
    /// "Cull Selected Photos" with two or more selected, else "Cull Unmarked Photos".
    var cullsSelection: Bool
    /// Nil unless 2–6 photos are selected.
    var compare: (() -> Void)?
    var applyMode: () -> Void
    /// False in a library from a newer version: whatever changes it is off.
    var canChange: Bool
    /// In Develop: show an inspector page (⌘0 Edited, ⌘1…⌘6 the groups, ⌘7 Masks).
    var showInspectorPage: ((InspectorState.Page) -> Void)?
    /// The pages there are for the photo in Develop.
    var inspectorPages: [InspectorState.Page]
    /// In Develop: to the Geometry page, where the photo is cropped, or back from it.
    var crop: (() -> Void)?
    /// In Develop, with a mask chosen: its red overlay stays on, or goes.
    var toggleMaskOverlay: (() -> Void)?
    /// Nil unless one photo is chosen.
    var copyEdit: (() -> Void)?
    /// Nil unless an edit was copied and photos are chosen.
    var pasteEdit: (() -> Void)?
}

struct LightmillActionsKey: FocusedValueKey { typealias Value = LightmillActions }
extension FocusedValues {
    var lightmillActions: LightmillActions? {
        get { self[LightmillActionsKey.self] }
        set { self[LightmillActionsKey.self] = newValue }
    }
}

/// The Mac window: the sidebar (views, shoots, albums, keywords, labels, trash), and the
/// library grid, the develop view or culling. G and D switch library and develop, as in
/// the tools photographers already use. The search field narrows whatever's showing,
/// and a search can be saved as a smart album.
struct MacRootView: View {
    @Environment(Library.self) private var library
    @Environment(AppUpdates.self) private var updates
    @State private var scope: LibraryScope? = .allPhotos
    @State private var search = SearchState()
    /// The search field has the keyboard.
    @State private var searching = false
    @State private var suggested: [SearchToken] = []
    @State private var results: [PhotoSummary] = []
    @State private var selection: Set<String> = []
    /// The photo being looked at: the last one clicked, and the one Develop shows.
    @State private var focus: String?
    @State private var layout = MacLayout()
    @State private var applyTool: ApplyTool?
    @State private var applyHits: Set<String> = []
    @State private var sheet: MacSheet?
    @State private var cull: CullModel?
    @State private var compare: CompareRequest?
    @State private var creating: Album.Kind?
    @State private var newName = ""
    @State private var confirmEmptyTrash = false
    /// Photos in the Trash to delete now, waiting for the person to confirm.
    @State private var confirmDelete: [String]?
    @State private var importing = false
    @State private var runner: ExportJobRunner?
    /// Develop's inspector, kept across photos: the page, the active control, the last command.
    @State private var inspector = InspectorState()
    /// The export started here: how far it's got, for the toolbar.
    @State private var exporting: (done: Int, total: Int)?

    var current: LibraryScope { scope ?? .allPhotos }
    var mode: MacMode {
        get { layout.mode }
        nonmutating set { layout.mode = newValue }
    }

    struct Reload: Equatable {
        var revision: Int
        var scope: LibraryScope
        var search: SearchState
        var tool: ApplyTool?
    }

    var targets: [String] {
        selection.isEmpty ? (focus.map { [$0] } ?? []) : results.map(\.id).filter(selection.contains)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $layout.columns) {
            OrganiserSidebar(scope: $scope) { syncSection; updateSection }
                .navigationSplitViewColumnWidth(min: 200, ideal: 230)
        } detail: {
            detail.newerLibraryNotice(library).environment(inspector)
        }
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .onChange(of: search.text) { _, text in
            suggested = library.suggestions(for: text).filter { if case .text = $0 { return false }; return true }.map(SearchToken.init)
        }
        .onChange(of: scope) { selection = []; search = SearchState(); if mode == .cull || mode == .compare { mode = .library; compare = nil } }
        // Back from Develop, the photo last developed is the one selected (Develop's
        // filmstrip may have moved on from what was selected before).
        .onChange(of: mode) { old, new in
            if old == .develop { inspector.closeCommandBar() }
            if old == .develop, new == .library, let f = focus, !selection.contains(f) { selection = [f] }
        }
        .task(id: Reload(revision: library.revision, scope: current, search: search, tool: applyTool)) { reload() }
        .toolbar { toolbar }
        .focusedSceneValue(\.lightmillActions, actions)
        .fileImporter(isPresented: $importing, allowedContentTypes: Platform.importTypes + [.folder], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { library.importFolders(urls) }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .keywords(let ids): KeywordEditor(photoIDs: ids)
            case .info(let id): NavigationStack { PhotoInfoView(photoID: id) }.frame(minWidth: 420, minHeight: 520)
            case .album(let ids): AlbumPicker(photoIDs: ids)
            case .applyTool: ApplyToolPicker { applyTool = $0; mode = .library }
            case .smartAlbum(let draft): SmartAlbumEditor(draft: draft) { scope = .album($0) }
            case .darktable: DarktableImportView().frame(minWidth: 480, minHeight: 320)
            }
        }
        .alert(creating == .folder ? "New Folder" : "New Album", isPresented: Binding(get: { creating != nil }, set: { if !$0 { creating = nil } })) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if let kind = creating, let id = library.createAlbum(newName, kind: kind, with: kind == .album && !selection.isEmpty ? targets : []) {
                    scope = .album(id)
                }
                newName = ""
            }
        }
        .confirmationDialog("Delete these photos now?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Now", role: .destructive) { if let ids = confirmDelete { library.deleteNow(ids) }; confirmDelete = nil }
        } message: {
            Text("\(confirmDelete?.count ?? 0) photos will be removed from Lightmill on all your devices. The original files aren't touched.")
        }
        .confirmationDialog("Empty the Trash?", isPresented: $confirmEmptyTrash, titleVisibility: .visible) {
            Button("Empty Trash", role: .destructive) { library.emptyTrash() }
        } message: {
            Text("\(library.trashCount) photos will be removed from Lightmill on all your devices. The original files aren't touched.")
        }
        .overlay(alignment: .top) {
            // Develop's is in its panel, with its tools.
            if inspector.commandBarOpen && mode != .develop {
                MacCommandBar(place: .window, placeholder: "Find an action, album, shoot or keyword",
                              suggest: { CommandPalette(controls: [], actions: libraryCommands).suggestions(for: $0, limit: 9) },
                              run: { if case .action(let id) = $0 { performLibrary(id) } })
                    .environment(inspector)
                    .padding(.top, 12)
            }
        }
        .toasts()
        #if DEBUG
        // UI tests and looks at a screen: open Develop on the first photo at launch
        // ("-LightmillOpenEditor Tone" picks the inspector page too).
        .onChange(of: results.count) { _, n in
            guard n > 0, mode == .library, focus == nil, !DebugLaunch.arranges, let tab = LocalData.debugEditorTab else { return }
            focus = results.first?.id
            selection = focus.map { [$0] } ?? []
            inspector.show(.from(tab))
            mode = .develop
        }
        // Launch arguments that arrange the library and open a screen (DebugLaunch).
        .task {
            guard let arranged = await library.arrangeForDebugLaunch() else { return }
            if let album = arranged.albumID {
                scope = .album(album)
                // After the change of scope has cleared the selection and mode.
                try? await Task.sleep(for: .milliseconds(500))
            }
            if let id = arranged.open {
                focus = id
                selection = [id]
            }
            if let model = arranged.cull {
                cull = model
                mode = .cull
            } else if let tab = LocalData.debugEditorTab, let id = arranged.open ?? arranged.photoIDs.first {
                focus = id
                selection = [id]
                inspector.show(.from(tab))
                mode = .develop
                if let control = DebugLaunch.focusControl { inspector.focus(control, changed: [control]) }
                // The search after it: opening, Develop gives the photo the keyboard, and the
                // search closes when it loses it.
                await DebugLaunch.waitForPhoto()
            }
            if let text = DebugLaunch.command {
                inspector.openCommandBar(text)
            }
            await library.debugLaunchApplied()
        }
        #endif
        .task {
            // Pick up exports other devices queued for photos whose raws are on this Mac.
            let r = ExportJobRunner(library: library)
            runner = r
            await r.runPending()
        }
    }

    @ViewBuilder
    var detail: some View {
        if mode == .develop {
            develop
        } else {
            // The search field is the library's: only here, so Develop's toolbar is about
            // the photo.
            libraryDetail
                .searchable(text: $search.text, tokens: $search.tokens, isPresented: $searching, placement: .toolbar,
                            prompt: Text("Keywords, albums, dates, cameras…")) { token in
                    FilterLabel(filter: token.filter)
                }
                // Choosing a suggestion adds it to the filter bar, in place of the typed text.
                .searchSuggestions {
                    ForEach(suggested) { token in
                        FilterLabel(filter: token.filter).searchCompletion(token)
                    }
                }
                .onDisappear { searching = false }
        }
    }

    /// The photo Develop shows.
    var developing: PhotoSummary? {
        guard let id = focus ?? results.first?.id else { return nil }
        return results.first(where: { $0.id == id }) ?? library.photos.first(where: { $0.id == id })
    }

    @ViewBuilder
    var develop: some View {
        if let photo = developing {
            MacDevelopView(session: EditSession(photo: photo, library: library), photos: results, focus: $focus)
                .id(photo.id)
                .environment(inspector)
        } else {
            ContentUnavailableView("No photo selected", systemImage: "photo")
        }
    }

    @ViewBuilder
    var libraryDetail: some View {
        switch mode {
        case .develop:
            EmptyView()   // `develop`
        case .library:
            VStack(spacing: 0) {
                if !(results.isEmpty && search.isEmpty) {
                    FilterBar(expression: $search.expression)
                    Divider()
                }
                // To Cull is the place culling starts from: say so, with the button.
                if current == .toCull, !results.isEmpty {
                    HStack(spacing: 12) {
                        Image(systemName: "rectangle.stack.badge.play").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(results.count) photos to cull").font(.headline)
                            Text("One at a time: keep, reject or rate each, with the keyboard.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Start Culling") { startCull() }
                            .buttonStyle(.borderedProminent)
                            .disabled(library.isReadOnly)
                            .help("⇧⌘C")
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.bar)
                    Divider()
                }
                if results.isEmpty {
                    emptyView
                } else {
                    MacLibraryGrid(photos: results, grouped: !current.isManualAlbum(library) && current != .trash,
                                   selection: $selection, focus: $focus,
                                   applyHits: applyTool == nil ? nil : applyHits,
                                   applyMark: applyTool.map(library.mark),
                                   reorderAlbum: current.isManualAlbum(library) && !library.isReadOnly ? current.albumID : nil,
                                   open: open,
                                   apply: { id in if let t = applyTool { library.apply(t, to: [id]) } }) { photo, ids in
                        MacPhotoMenu(photo: photo, ids: ids, scope: current, sheet: $sheet,
                                     develop: { focus = photo.id; mode = .develop }, showStack: { scope = .stack($0) })
                    }
                }
                if let tool = applyTool {
                    Divider()
                    ApplyBanner(tool: tool, done: { applyTool = nil })
                }
            }
        case .cull:
            if let cull {
                MacCullView(model: cull) { endCull() }
            }
        case .compare:
            if let compare {
                CompareView(request: compare) { mode = .library; self.compare = nil }
            }
        }
    }

    @ViewBuilder
    var emptyView: some View {
        Group {
            if current == .allPhotos && library.photos.isEmpty && search.isEmpty {
                EmptyState(title: "Start your library",
                           message: "Drag raw files or folders here, or import them. Your originals stay where they are.") {
                    Group {
                        Button { importing = true } label: { Label("Import Photos…", systemImage: "folder") }
                            .buttonStyle(LightmillButtonStyle(.primary))
                        Button("Open a darktable Library…") { sheet = .darktable }
                            .buttonStyle(LightmillButtonStyle(.secondary))
                    }
                    .disabled(library.isReadOnly)
                }
                .dropDestination(for: URL.self) { urls, _ in library.importFolders(urls); return true }
            } else if !search.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "No matches",
                           message: "Nothing here matches that search. Try removing a filter.")
            } else if current == .toCull {
                EmptyState(symbol: "checkmark.circle", title: "All culled",
                           message: "Every photo here has stars or is rejected.")
            } else if current == .trash {
                EmptyState(symbol: "trash", title: "Trash is empty",
                           message: "Photos you delete stay here for 30 days, then go for good.")
            } else {
                EmptyState(symbol: current.symbol(library), title: "No photos", message: "Nothing here yet.")
            }
        }
        .background(Theme.canvas)
    }

    /// The window's title: the photo in Develop, else the place in the library.
    var title: String {
        switch mode {
        case .develop: developing?.info.filename ?? current.title(library)
        case .cull: String(localized: "Culling \(current.title(library))")
        case .library, .compare: current.title(library)
        }
    }

    var subtitle: String {
        if mode == .develop { return developing == nil ? "" : current.title(library) }
        if mode == .cull, let cull {
            return String(localized: "\(cull.remaining) left · \(cull.kept) kept · \(cull.rejected) rejected")
        }
        return String(localized: "\(results.count) photos")
    }

    func endCull() {
        mode = .library
        cull = nil
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Mode", selection: Binding(get: { mode == .cull || mode == .compare ? .library : mode }, set: { mode = $0 })) {
                Text("Library").tag(MacMode.library)
                Text("Develop").tag(MacMode.develop)
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button { inspector.openCommandBar() } label: {
                Label("Commands", systemImage: "command")
            }
            .help(mode == .develop ? "Find a tool, module or action (⌘K)" : "Find an action, album, shoot or keyword (⌘K)")
            .keyboardShortcut("k", modifiers: .command)
            if let exporting {
                HStack(spacing: 6) {
                    ProgressView(value: Double(exporting.done), total: Double(max(exporting.total, 1)))
                        .progressViewStyle(.circular).controlSize(.small)
                    Text("Exporting \(exporting.done + 1) of \(exporting.total)…").monospacedDigit()
                }
                .help("Exporting the photos you chose")
            } else if let running = runner?.running {
                Label("Exporting \(running)", systemImage: "arrow.down.circle").labelStyle(.titleAndIcon)
            }
            if mode == .develop {
                // Only what's about the photo: Develop adds its own items.
                EmptyView()
            } else if mode == .cull {
                // Esc, as the window's shortcut: it ended culling only while the cull view
                // had the keyboard, which it didn't always (#4). At 100 % it leaves 100 %.
                Button("Done Culling") { if cull?.zoomed == true { cull?.zoomed = false } else { endCull() } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
                    .help("Back to the library (Esc)")
            } else {
                Button { startCull() } label: { Label("Cull", systemImage: "rectangle.stack.badge.play") }
                    .help("Cull the selected photos, or the unmarked ones here, one at a time (⇧⌘C)")
                    .disabled(library.isReadOnly)
            }
            if mode != .develop {
                Button { startCompare() } label: { Label("Compare", systemImage: "rectangle.split.2x1") }
                    .help("Compare the selected photos side by side (⌥⌘C)")
                    .disabled(!canCompare)
                Button {
                    if applyTool == nil { sheet = .applyTool } else { applyTool = nil }
                } label: {
                    Label("Apply", systemImage: applyTool == nil ? "hand.tap" : "hand.tap.fill")
                }
                .help("Apply mode: pick a keyword, label, rating or album, then click photos to toggle it")
                .disabled(library.isReadOnly)
            }
        }
    }

    /// A newer version is out (`AppUpdates`): a link to download it, and a way to hide it.
    @ViewBuilder
    var updateSection: some View {
        if let version = updates.available {
            Section("Update") {
                HStack(spacing: 6) {
                    Link(destination: UpdateCheck.downloadURL) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Lightmill \(version.description) is available").foregroundStyle(Theme.ink)
                                Text("Download it from lightmill.app").font(.caption).foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading)
                        } icon: {
                            Image(systemName: "arrow.down.circle")
                        }
                    }
                    .help("Download it from lightmill.app")
                    Spacer(minLength: 0)
                    Button { updates.dismiss() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Don’t mention this version again")
                        .accessibilityLabel("Hide")
                }
                .listItemTint(Theme.accent)
            }
        }
    }

    /// Nothing at all when the build has no cloud.
    @ViewBuilder
    var syncSection: some View {
        if library.cloud.isAvailable {
        Section("Sync") {
            switch library.cloud.status {
            case .unavailable:
                EmptyView()
            case .signedOut:
                SettingsLink { Label("Sign in to sync…", systemImage: "person.crop.circle") }
                    .listItemTint(Theme.accent)
            case .syncing:
                Label("Syncing…", systemImage: "arrow.triangle.2.circlepath")
            case .failed(let why):
                Label(why, systemImage: "exclamationmark.icloud").foregroundStyle(.red).lineLimit(2)
            case .idle(let email):
                Label(email ?? "Up to date", systemImage: "checkmark.icloud").foregroundStyle(.secondary)
            }
        }
        }
    }

    var actions: LightmillActions {
        let ids = targets
        let target = library.album(library.targetAlbumID).flatMap { $0.kind == .album ? $0 : nil }
        let stackID = ids.count == 1 ? results.first(where: { $0.id == ids[0] })?.stackID : nil
        return LightmillActions(
            importPhotos: { importing = true },
            importDarktable: { sheet = .darktable },
            exportSelected: { exportSelected() },
            writeSidecars: { library.exportDarktableSidecars(for: ids) },
            showLibrary: { mode = .library },
            showDevelop: { if focus == nil { focus = ids.first ?? results.first?.id }; mode = .develop },
            syncNow: { Task { await library.cloud.syncNow() } },
            find: { find() },
            hasSelection: !ids.isEmpty,
            selectedCount: selection.count,
            selectAll: { if mode == .library { selection = Set(results.map(\.id)) } },
            selectNone: { selection = [] },
            mode: mode,
            // While culling, Undo takes back the last decision (and goes back to its photo).
            undo: { if mode == .cull, let cull { cull.undo() } else { library.undo() } },
            redo: { library.redo() },
            undoName: mode == .cull ? (cull?.canUndo == true ? String(localized: "Cull Decision", comment: "An undo step") : nil) : library.undoName,
            redoName: mode == .cull ? nil : library.redoName,
            newAlbum: { kind in
                newName = ""
                if kind == .smart { sheet = .smartAlbum(SmartAlbumDraft(albumID: nil, name: "", query: PhotoQuery())) } else { creating = kind }
            },
            saveSearch: search.isEmpty ? nil : { saveSearch() },
            addToAlbum: { sheet = .album(ids) },
            addToTarget: target.map { t in { library.addToAlbum(ids, t.id) } },
            targetName: target?.name,
            keywords: { sheet = .keywords(ids) },
            info: ids.count == 1 ? { sheet = .info(ids[0]) } : nil,
            stack: { library.stack(ids) },
            unstack: stackID.map { s in { library.unstack(s) } },
            trash: { if current == .trash { confirmDelete = ids } else { library.trash(ids) } },
            inTrash: current == .trash,
            emptyTrash: { confirmEmptyTrash = true },
            cull: { startCull() },
            cullsSelection: selection.count >= 2,
            compare: canCompare ? { startCompare() } : nil,
            applyMode: { sheet = .applyTool },
            canChange: !library.isReadOnly,
            showInspectorPage: mode == .develop ? { inspector.show($0) } : nil,
            inspectorPages: inspector.available,
            crop: mode == .develop ? { inspector.toggleCropping() } : nil,
            toggleMaskOverlay: mode == .develop && inspector.mask != nil ? { inspector.toggleOverlay() } : nil,
            copyEdit: ids.count == 1 ? {
                if mode == .develop { inspector.editRequest = .copy } else { library.copyEdit(from: ids[0]) }
            } : nil,
            pasteEdit: library.copiedEdit != nil && !ids.isEmpty ? {
                if mode == .develop { inspector.editRequest = .paste } else { library.pasteEdit(to: ids) }
            } : nil)
    }

    // MARK: The palette in the library

    /// What ⌘K finds outside Develop: the menus' actions for the photos chosen, and places
    /// to go (views, shoots, albums, keywords, labels).
    var libraryCommands: [CommandAction] {
        let a = actions
        var out: [CommandAction] = [
            CommandAction(id: "develop", title: String(localized: "Develop"), aliases: ["edit", "open"], detail: "D"),
            CommandAction(id: "cull", title: a.cullsSelection ? String(localized: "Cull Selected Photos") : String(localized: "Cull Unmarked Photos"), aliases: ["cull"], detail: "⇧⌘C"),
            CommandAction(id: "import", title: String(localized: "Import Photos…"), aliases: ["import", "add photos"], detail: "⇧⌘I"),
            CommandAction(id: "importDarktable", title: String(localized: "Import darktable Library…"), aliases: ["darktable"]),
            CommandAction(id: "newAlbum", title: selection.isEmpty ? String(localized: "New Album…") : String(localized: "New Album with Selection…"), aliases: ["album", "new album"], detail: "⌘N"),
            CommandAction(id: "newSmart", title: String(localized: "New Smart Album…"), aliases: ["smart album"], detail: "⌥⌘N"),
            CommandAction(id: "newFolder", title: String(localized: "New Folder…"), aliases: ["folder"], detail: "⇧⌘N"),
            CommandAction(id: "selectAll", title: String(localized: "Select All"), detail: "⌘A"),
            CommandAction(id: "syncNow", title: String(localized: "Sync Now"), aliases: ["sync"], detail: "⌥⌘S"),
            CommandAction(id: "applyMode", title: String(localized: "Apply Mode…"), aliases: ["apply"], detail: "⇧⌘A"),
            CommandAction(id: "emptyTrash", title: String(localized: "Empty Trash…")),
        ]
        if a.saveSearch != nil { out.append(CommandAction(id: "saveSearch", title: String(localized: "Save Search as Smart Album…"))) }
        if !selection.isEmpty { out.append(CommandAction(id: "selectNone", title: String(localized: "Select None"), detail: "⌥⌘A")) }
        if a.compare != nil { out.append(CommandAction(id: "compare", title: String(localized: "Compare Selected Photos"), aliases: ["compare"], detail: "⌥⌘C")) }
        if a.hasSelection {
            out += [
                CommandAction(id: "export", title: String(localized: "Export Selected…"), aliases: ["export"], detail: "⇧⌘E"),
                CommandAction(id: "addToAlbum", title: String(localized: "Add to Album…"), detail: "⇧⌘B"),
                CommandAction(id: "keywords", title: String(localized: "Keywords…"), aliases: ["tag"], detail: "⇧⌘K"),
                CommandAction(id: "stack", title: String(localized: "Stack"), detail: "⌘G"),
                current == .trash
                    ? CommandAction(id: "trash", title: String(localized: "Delete Now…"), aliases: ["delete"], detail: "⌘⌫")
                    : CommandAction(id: "trash", title: String(localized: "Move to Trash"), aliases: ["delete"], detail: "⌘⌫"),
                CommandAction(id: "reject", title: String(localized: "Reject"), detail: "X"),
                CommandAction(id: "unreject", title: String(localized: "Un-reject"), aliases: ["unreject"], detail: "U"),
                CommandAction(id: "sidecars", title: String(localized: "Write darktable Sidecars"), aliases: ["xmp", "sidecar"]),
            ]
            for n in 0...5 {
                out.append(CommandAction(id: "rate.\(n)", title: n == 0 ? String(localized: "No Stars") : String(localized: "Rate \(n) Stars"),
                                         aliases: ["\(n) stars", "rate \(n)"], detail: "\(n)"))
            }
            for l in 0..<5 {
                out.append(CommandAction(id: "label.\(l)", title: String(localized: "Label \(library.labelTitle(l))"), aliases: [library.labelTitle(l).lowercased()],
                                         detail: "\(l + 6)"))
            }
            for album in library.albums where album.kind == .album {
                out.append(CommandAction(id: "addTo.\(album.id)", title: String(localized: "Add to “\(library.albumPath(album.id))”"), aliases: ["add to " + album.name.lowercased()]))
            }
            if a.info != nil { out.append(CommandAction(id: "info", title: String(localized: "Info…"), detail: "⌘I")) }
            if a.unstack != nil { out.append(CommandAction(id: "unstack", title: String(localized: "Unstack"), detail: "⇧⌘G")) }
            if a.copyEdit != nil { out.append(CommandAction(id: "copyEdit", title: String(localized: "Copy Edit"), aliases: ["copy"], detail: "⌘C")) }
            if a.pasteEdit != nil { out.append(CommandAction(id: "pasteEdit", title: String(localized: "Paste Edit"), aliases: ["paste"], detail: "⌘V")) }
        }
        // Places: every sidebar item, by name.
        for (i, p) in palettePlaces.enumerated() {
            let kind: String = switch p {
            case .shoot: String(localized: "Shoot")
            case .album(let id): library.album(id)?.kind == .smart ? String(localized: "Smart album") : library.album(id)?.kind == .folder ? String(localized: "Folder") : String(localized: "Album")
            case .keyword: String(localized: "Keyword")
            case .label: String(localized: "Color label")
            default: String(localized: "View")
            }
            out.append(CommandAction(id: "go.\(i)", title: String(localized: "Go to \(p.title(library))"), aliases: [p.title(library)], detail: kind))
        }
        return out
    }

    /// The places `libraryCommands` lists, in its order, for its "go.<n>" ids.
    var palettePlaces: [LibraryScope] {
        [.allPhotos, .toCull, .rejected, .trash] + library.shoots.map { .shoot($0.id) } + library.albums.map { .album($0.id) }
            + library.keywords.map { .keyword($0.id) } + (0..<5).map { .label($0) }
    }

    func performLibrary(_ id: String) {
        // Actions that only look, or export: the rest say why they can't run.
        let looks = ["develop", "selectAll", "selectNone", "syncNow", "compare", "export", "info", "copyEdit"]
        guard looks.contains(id) || id.hasPrefix("go.") || library.canChange() else { return }
        let a = actions, ids = targets
        switch id {
        case "develop": a.showDevelop()
        case "cull": a.cull()
        case "import": a.importPhotos()
        case "importDarktable": a.importDarktable()
        case "newAlbum": a.newAlbum(.album)
        case "newSmart": a.newAlbum(.smart)
        case "newFolder": a.newAlbum(.folder)
        case "selectAll": a.selectAll()
        case "selectNone": a.selectNone()
        case "syncNow": a.syncNow()
        case "applyMode": a.applyMode()
        case "emptyTrash": a.emptyTrash()
        case "saveSearch": a.saveSearch?()
        case "compare": a.compare?()
        case "export": a.exportSelected()
        case "addToAlbum": a.addToAlbum()
        case "keywords": a.keywords()
        case "stack": a.stack()
        case "unstack": a.unstack?()
        case "trash": a.trash()
        case "reject": library.setRejected(true, for: ids)
        case "unreject": library.setRejected(false, for: ids)
        case "sidecars": a.writeSidecars()
        case "info": a.info?()
        case "copyEdit": a.copyEdit?()
        case "pasteEdit": a.pasteEdit?()
        default:
            if id.hasPrefix("rate."), let n = Int(id.dropFirst(5)) {
                library.setRating(n, for: ids)
            } else if id.hasPrefix("label."), let n = Int(id.dropFirst(6)) {
                library.toggleColorLabel(n, for: ids)
            } else if id.hasPrefix("addTo.") {
                library.addToAlbum(ids, String(id.dropFirst(6)))
            } else if id.hasPrefix("go."), let n = Int(id.dropFirst(3)), palettePlaces.indices.contains(n) {
                scope = palettePlaces[n]
                mode = .library
            }
        }
    }

    // MARK: Actions

    func reload() {
        results = library.photos(matching: search.query(in: current), collapseStacks: current.collapsesStacks && search.isEmpty)
        applyHits = applyTool.map(library.photosHaving) ?? []
        selection.formIntersection(results.map(\.id))
    }

    func open(_ id: String) {
        if let p = results.first(where: { $0.id == id }), p.stackSize > 1, let stack = p.stackID, current.collapsesStacks {
            scope = .stack(stack)
        } else {
            focus = id
            mode = .develop
        }
    }

    var canCompare: Bool {
        mode == .library && (2...CompareRequest.maxPhotos).contains(selection.count)
    }

    func startCompare() {
        guard canCompare else { return }
        compare = CompareRequest(ids: results.map(\.id).filter(selection.contains), title: current.title(library))
        applyTool = nil
        mode = .compare
    }

    /// Culls the selected photos, when two or more are (marked or not: culling them again
    /// changes their marks); otherwise the unmarked photos here.
    func startCull() {
        let session: CullSession
        if selection.count >= 2 {
            session = CullSession(store: library.store, photoIDs: results.map(\.id).filter(selection.contains))
        } else {
            var q = search.query(in: current)
            q.all.append(.unmarked)
            guard let s = try? CullSession(store: library.store, query: q), !s.queue.isEmpty else {
                library.toast = Toast(message: "Nothing to cull here: every photo has stars or is rejected.", undoable: false)
                return
            }
            session = s
        }
        cull = CullModel(session: session)
        applyTool = nil
        mode = .cull
    }

    func find() {
        if mode == .develop {
            inspector.openCommandBar()
        } else {
            searching = true
        }
    }

    func saveSearch() {
        let q = search.smartAlbumQuery(in: current)
        let name = library.store.describe(search.expression)
        sheet = .smartAlbum(SmartAlbumDraft(albumID: nil, name: name.isEmpty ? search.text : name, query: q))
    }

    /// Folders chosen in the open panel are imported recursively.

    func exportSelected() {
        let ids = targets
        guard !ids.isEmpty, let folder = MacPanels.chooseFolder(prompt: String(localized: "Export Here")) else { return }
        Task {
            exporting = (0, ids.count)
            var written = 0, queued = 0, missing = 0
            defer {
                exporting = nil
                var parts: [String] = []
                // Parts of one sentence, joined with semicolons.
                if written > 0 { parts.append(String(localized: "Exported \(written) photos to \(folder.lastPathComponent)", comment: "Part of an export summary")) }
                if queued > 0 { parts.append(String(localized: "\(queued) photos will export on the device with the original", comment: "Part of an export summary")) }
                if missing > 0 { parts.append(String(localized: "\(missing) originals couldn't be found", comment: "Part of an export summary")) }
                if !parts.isEmpty {
                    let message = parts.joined(separator: String(localized: "; ", comment: "Between the parts of an import summary"))
                    library.toast = Toast(message: .verbatim(message), undoable: false)
                }
            }
            for (i, id) in ids.enumerated() {
                exporting = (i, ids.count)
                guard let photo = results.first(where: { $0.id == id }) ?? library.photos.first(where: { $0.id == id }) else { continue }
                guard let original = library.originalURL(for: id) else {
                    // Without a cloud there's no other device to export it.
                    guard library.cloud.isAvailable else { missing += 1; continue }
                    let settings = (try? JSONEncoder().encode(Exporter.JobSettings(format: "JPEG", space: "displayP3"))) ?? Data()
                    if (try? library.store.requestExport(of: id, settings: settings)) != nil { queued += 1 }
                    continue
                }
                do {
                    let temp = try await Exporter.export(original: original, filename: photo.info.filename,
                                                         graph: library.edit(for: id), format: .jpeg, renderer: library.renderer)
                    try Platform.withAccess(to: folder) { folder in
                        let dest = folder.appendingPathComponent(temp.lastPathComponent)
                        try? FileManager.default.removeItem(at: dest)
                        try FileManager.default.moveItem(at: temp, to: dest)
                    }
                    written += 1
                } catch {
                    library.lastError = String(localized: "Couldn't export \(photo.info.filename): \(error.localizedDescription)")
                }
            }
        }
    }
}

/// A photo's context menu in the Mac grid.
struct MacPhotoMenu: View {
    @Environment(Library.self) private var library
    let photo: PhotoSummary
    let ids: [String]
    let scope: LibraryScope
    @Binding var sheet: MacSheet?
    let develop: () -> Void
    let showStack: (String) -> Void

    var body: some View {
        if library.isReadOnly {
            // Only what looks at the photo.
            Button("Develop") { develop() }
            if let stack = photo.stackID { Button("Show Stack") { showStack(stack) } }
            if let url = library.originalURL(for: photo.id) {
                Button("Show Original in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
        } else if scope == .trash {
            Button("Put Back") { library.restore(ids) }
            Button("Delete Now", role: .destructive) { library.deleteNow(ids) }
        } else {
            Button("Develop") { develop() }
            Divider()
            Menu("Rating") {
                ForEach(0...5, id: \.self) { s in
                    Button(s == 0 ? String(localized: "No Stars") : String(repeating: "★", count: s)) { library.setRating(s, for: ids) }
                }
            }
            Button(photo.rejected ? "Un-reject" : "Reject") { library.setRejected(!photo.rejected, for: ids) }
            Menu("Color Label") {
                ForEach(0..<5, id: \.self) { l in
                    Button { library.toggleColorLabel(l, for: ids) } label: { Label { Text(library.labelTitle(l)) } icon: { Thumbnail.labelSwatch(l) } }
                }
            }
            Divider()
            Button("Add to Album…") { sheet = .album(ids) }
            if let target = library.album(library.targetAlbumID), target.kind == .album {
                Button("Add to “\(target.name)”") { library.addToAlbum(ids, target.id) }
            }
            Button("Keywords…") { sheet = .keywords(ids) }
            if ids.count > 1 { Button("Stack") { library.stack(ids) } }
            if let stack = photo.stackID {
                Button("Show Stack") { showStack(stack) }
                Button("Make Stack Cover") { library.setStackCover(photo.id) }
                Button("Unstack") { library.unstack(stack) }
            }
            if case .album(let id) = scope, library.album(id)?.kind == .album {
                Button("Make Album Cover") { library.setCover(photo.id, forAlbum: id) }
                Button("Remove from Album") { library.removeFromAlbum(ids, id) }
            }
            Divider()
            Button("Copy Edit") { library.copyEdit(from: photo.id) }
            if library.copiedEdit != nil {
                Button(ids.count > 1 ? "Paste Edit to \(ids.count) Photos" : "Paste Edit") { library.pasteEdit(to: ids) }
            }
            Divider()
            Button("Write darktable Sidecars") { library.exportDarktableSidecars(for: ids) }
            if let url = library.originalURL(for: photo.id) {
                Button("Show Original in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Divider()
            Button("Move to Trash", role: .destructive) { library.trash(ids) }
        }
    }
}

extension Library {
    /// Imports these files, and the photos in these folders (and their subfolders). A
    /// folder's files are only readable while the folder's access is open, so it stays
    /// open until they're imported and bookmarked.
    /// Listing the folders and reading the files happen off the main thread.
    func importFolders(_ urls: [URL]) {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        Task {
            defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
            let files = await Task.detached(priority: .userInitiated) { Self.photoFiles(in: urls) }.value
            await importFilesInBackground(files)
        }
    }

    nonisolated static func photoFiles(in urls: [URL]) -> [URL] {
        urls.flatMap { url -> [URL] in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [url] }
            let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.contentTypeKey],
                                                   options: [.skipsHiddenFiles, .skipsPackageDescendants])
            // By type, or for raws macOS has no type for (GoPro's .GPR), by extension (#34).
            return (e?.allObjects as? [URL] ?? []).filter { f in
                if PhotoInfo.isRaw(filename: f.lastPathComponent) { return true }
                guard let type = try? f.resourceValues(forKeys: [.contentTypeKey]).contentType else { return false }
                return type.conforms(to: .rawImage) || type.conforms(to: .image)
            }.sorted { $0.path < $1.path }
        }
    }
}
