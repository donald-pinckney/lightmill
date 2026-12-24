import AppKit
import LightmillCore
import SwiftUI

/// Develop: the photo, the inspector beside it (a rail of tool groups, an Edited view, and
/// the search at the bottom), and a filmstrip below. Nothing covers the photo. Keyboard
/// first:
/// - ⌘K or / opens the search in the inspector (tools, modules, actions);
/// - an active control (clicked, or chosen in the palette) takes ← → (⇧ ×10, ⌥ fine), ↑ ↓
///   move between controls, ⌫ resets it, = types a value, Esc lets go; h j k l too;
/// - with no active control, ← → move through the filmstrip, and ↑ ↓ adjust the slider
///   under the pointer;
/// - C goes to Geometry, where the photo shows the crop's frame, and back;
/// - \ toggles before/after (hold the mouse on the photo for a quick look); rating and
///   label keys work as in the library;
/// - with a mask chosen, all of this is about its tools. O keeps its red overlay on, and Esc goes
///   back to the whole photo, once there's nothing else to let go of.
struct MacDevelopView: View {
    @State var session: EditSession
    let photos: [PhotoSummary]
    @Binding var focus: String?
    @Environment(Library.self) private var library
    @Environment(InspectorState.self) private var inspector
    @State private var showingOriginal = false
    @State private var pressing = false
    @State private var exporting = false
    @State private var masks: MacMaskTool?
    /// The keyboard: Develop's keys work once it has it. Taken on opening, after the
    /// palette closes, and when a slider becomes the active control.
    @FocusState private var keyboard: Bool

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                PhotoCanvas(session: session, showingOriginal: showingOriginal || pressing, pressing: $pressing, masks: masks)
                    .frame(minWidth: 400)
                    // Develop's keys work while the photo has the keyboard: the handlers
                    // below see what it gets. Not the whole view, as that would hand the
                    // keyboard on to the first text field in it.
                    .focusable()
                    .focusEffectDisabled()
                    .focused($keyboard)
                MacInspector(session: session, suggest: { palette.suggestions(for: $0, edit: (session.graph, session.context), limit: 12) }, run: run)
                    .frame(minWidth: 320, idealWidth: 370, maxWidth: 480)
            }
            Divider()
            Filmstrip(photos: photos, focus: $focus)
                .frame(height: 92)
        }
        .cullingKeys(library, targets: { [session.photoID] }, previous: { arrow(-1) }, next: { arrow(1) }, focusable: false)
        .onAppear { takeKeyboard(); masks = MacMaskTool(session, inspector) }
        #if DEBUG
        .onAppear { if let c = DebugLaunch.focusControl { session.show(c.tool) } }
        #endif
        .onChange(of: inspector.typing) { _, id in if id == nil, !inspector.commandBarOpen { takeKeyboard() } }
        .onChange(of: inspector.commandBarOpen) { _, open in if !open { takeKeyboard() } }
        // The Geometry page crops: also when Develop opens on it, or moves to another photo.
        .onChange(of: inspector.isCropping, initial: true) { syncCropping() }
        .onChange(of: session.levelling) { _, on in if on { takeKeyboard() } }
        .onChange(of: session.tools, initial: true) { inspector.use(session.tools) }
        .onChange(of: session.graph.masks, initial: true) { inspector.use(session.graph.masks, of: session) }
        .onChange(of: masks?.overlay) { _, mask in session.overlayMask = mask }
        .onChange(of: inspector.renaming) { _, mask in if mask == nil { takeKeyboard() } }
        .onChange(of: inspector.active) { _, id in if id != nil, !inspector.commandBarOpen { takeKeyboard() } }
        .onKeyPress(.upArrow) { guard !TextEntry.active else { return .ignored }; return vertical(-1) }
        .onKeyPress(.downArrow) { guard !TextEntry.active else { return .ignored }; return vertical(1) }
        .onKeyPress(characters: CharacterSet(charactersIn: "hjkl")) { press in
            guard inspector.active != nil, !TextEntry.active else { return .ignored }
            switch press.characters {
            case "h": arrow(-1)
            case "l": arrow(1)
            case "k": return vertical(-1)
            case "j": return vertical(1)
            default: return .ignored
            }
            return .handled
        }
        .onKeyPress(.escape) {
            guard !TextEntry.active else { return .ignored }
            if session.levelling { session.levelling = false; return .handled }
            switch inspector.escape(isDragging: masks?.isDragging == true) {
            case .drag: masks?.cancel()
            case .control: inspector.active = nil
            case .drawing, .overlay, .mask: break
            case nil: return .ignored
            }
            return .handled
        }
        // The Delete key sends U+007F; SwiftUI's `.delete` is U+0008.
        .onKeyPress(keys: [.delete, "\u{7F}"]) { _ in
            guard let c = activeControl, !TextEntry.active else { return .ignored }
            session.reset(c)
            return .handled
        }
        .onKeyPress(keys: ["=", .return]) { _ in
            guard let c = activeControl, !TextEntry.active else { return .ignored }
            inspector.typing = c.id
            return .handled
        }
        .onKeyPress("/") { guard !TextEntry.active else { return .ignored }; inspector.openCommandBar(); return .handled }
        .onKeyPress("\\") { guard !TextEntry.active else { return .ignored }; showingOriginal.toggle(); return .handled }
        .toolbar {
            ToolbarItemGroup {
                Button { session.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!session.canUndo).keyboardShortcut("z", modifiers: .command)
                Button { session.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .disabled(!session.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
                Toggle(isOn: $showingOriginal) { Label("Before", systemImage: "square.split.2x1") }
                    .help("Show the default develop (\\)")
                Menu {
                    ForEach(Exporter.Format.allCases) { f in Button("Export \(f.rawValue)…") { export(f) } }
                    Divider()
                    Group {
                        Button("Write darktable Sidecar") { session.saveNow(); library.exportDarktableSidecars(for: [session.photoID]) }
                        Divider()
                        Button("Reset All Edits", role: .destructive) { session.resetAll() }
                    }
                    .disabled(library.isReadOnly)
                } label: {
                    if exporting { ProgressView().controlSize(.small) } else { Label("Export", systemImage: "square.and.arrow.up") }
                }
            }
        }
        .task {
            await session.load()
            #if DEBUG
            await DebugLaunch.photoLoaded(session) { showingOriginal = true }
            #endif
        }
        .onDisappear { session.close(); session.cropEditing = false }
        .onChange(of: library.cloud.generation) { session.reloadFromStore() }
        .onChange(of: inspector.editRequest) { _, request in
            guard let request else { return }
            inspector.editRequest = nil
            perform(request == .copy ? "copyEdit" : "pasteEdit")
        }
        .alert("Something went wrong", isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })) {
            Button("OK") { session.error = nil }
        } message: { Text(session.error ?? "") }
    }

    // MARK: Keyboard

    /// None if the one from the photo before isn't for this one.
    var activeControl: EditControl? {
        inspector.active.flatMap(inspector.control).flatMap { session.tools.canAdjust($0) ? $0 : nil }
    }

    /// Gives Develop's keys the keyboard (the photo takes it).
    func takeKeyboard() {
        DispatchQueue.main.async { keyboard = true }
    }

    /// ← →: adjust the active control, or move through the filmstrip.
    func arrow(_ dir: Int) {
        if let c = activeControl {
            session.nudge(c, dir)
        } else {
            move(dir)
        }
    }

    /// ↑ ↓: the previous / next control on the page when one is active; otherwise they
    /// adjust the slider under the pointer (up raises it).
    func vertical(_ dir: Int) -> KeyPress.Result {
        if let id = inspector.active {
            let list = inspector.visibleControls(session).map(\.id)
            guard !list.isEmpty else { return .handled }
            let i = list.firstIndex(of: id) ?? (dir > 0 ? -1 : list.count)
            inspector.activate(list[min(max(i + dir, 0), list.count - 1)])
            return .handled
        }
        if let id = inspector.hovered, let c = inspector.control(id) {
            session.nudge(c, -dir)
            return .handled
        }
        return .ignored
    }

    /// The photo shows the crop's frame exactly while the Geometry page is open.
    func syncCropping() { session.cropEditing = inspector.isCropping }

    /// Opens Geometry for an action that needs the frame (or the whole photo's size) now,
    /// not at the next update.
    func startCropping() {
        inspector.show(.geometry)
        syncCropping()
    }

    // MARK: Commands

    var palette: CommandPalette {
        var actions: [CommandAction] = [
            CommandAction(id: "before", title: String(localized: "Before / After"), aliases: ["before", "after", "original", "compare"], detail: "\\"),
            CommandAction(id: "crop", title: String(localized: "Crop"), aliases: ["crop tool"], detail: "C"),
            CommandAction(id: "rotate", title: String(localized: "Rotate Left"), aliases: ["rotate", "turn"]),
            CommandAction(id: "flip", title: String(localized: "Flip Horizontally"), aliases: ["flip", "mirror"]),
            CommandAction(id: "level", title: String(localized: "Straighten by Drawing a Line"), aliases: ["level", "straighten", "horizon", "draw a line"]),
            CommandAction(id: "undo", title: String(localized: "Undo"), detail: "⌘Z"),
            CommandAction(id: "redo", title: String(localized: "Redo"), detail: "⇧⌘Z"),
            CommandAction(id: "next", title: String(localized: "Next Photo"), aliases: ["next", "forward"], detail: "→"),
            CommandAction(id: "previous", title: String(localized: "Previous Photo"), aliases: ["previous", "prev", "back"], detail: "←"),
            CommandAction(id: "reject", title: String(localized: "Reject"), detail: "X"),
            CommandAction(id: "unreject", title: String(localized: "Un-reject"), aliases: ["unreject"], detail: "U"),
            CommandAction(id: "resetAll", title: String(localized: "Reset All Edits"), aliases: ["revert"]),
            CommandAction(id: "copyEdit", title: String(localized: "Copy Edit"), aliases: ["copy", "copy settings"], detail: "⌘C"),
            CommandAction(id: "pasteEdit", title: String(localized: "Paste Edit"), aliases: ["paste", "paste settings"], detail: "⌘V"),
            CommandAction(id: "sidecar", title: String(localized: "Write darktable Sidecar"), aliases: ["xmp", "sidecar", "darktable"]),
        ]
        for n in 0...5 {
            actions.append(CommandAction(id: "rate.\(n)", title: n == 0 ? String(localized: "No Stars") : String(localized: "Rate \(n) Stars"),
                                         aliases: ["\(n) stars", "rate \(n)"], detail: "\(n)"))
        }
        for aspect in CropAspect.allCases {
            actions.append(CommandAction(id: "aspect.\(aspect)", title: String(localized: "Crop \(aspect.title)"),
                                         aliases: ["aspect \(aspect.title)", aspect.title.lowercased()]))
        }
        for f in Exporter.Format.allCases {
            actions.append(CommandAction(id: "export." + f.rawValue, title: String(localized: "Export \(f.rawValue)…"), aliases: ["export", "save"]))
        }
        for p in inspector.available {
            actions.append(CommandAction(id: "page." + p.key, title: p == .edited ? String(localized: "Show Edited") : p == .masks ? String(localized: "Show Masks") : String(localized: "Show \(p.title) Tools"),
                                         aliases: p == .edited ? ["edited", "changes", "what changed"] : p == .masks ? ["masks", "gradients"] : ["go " + p.title.lowercased()]))
        }
        return CommandPalette(controls: inspector.allControls.filter(session.tools.finds), actions: actions + maskActions)
    }

    /// Adding a mask, going to one, and what there is to do with the chosen one.
    var maskActions: [CommandAction] {
        var actions = [
            CommandAction(id: "draw.linear", title: String(localized: "New Linear Gradient"), aliases: ["linear gradient", "graduated filter", "add mask", "new mask"]),
            CommandAction(id: "draw.radial", title: String(localized: "New Radial Gradient"), aliases: ["radial gradient", "radial filter", "add mask", "new mask"]),
        ]
        for mask in session.graph.masks where mask.id != inspector.mask {
            actions.append(CommandAction(id: "mask." + mask.id.rawValue, title: String(localized: "Adjust \(mask.name)", comment: "A mask's name"), aliases: [mask.name, "mask"]))
        }
        if let mask = inspector.mask {
            actions.append(CommandAction(id: "wholePhoto", title: String(localized: "Back to the Whole Photo"), aliases: ["whole photo", "done"], detail: "esc"))
            actions.append(CommandAction(id: "overlay", title: String(localized: "Mask Overlay"), aliases: ["overlay", "show mask", "red"], detail: "O"))
            if session.isInverted(mask) != nil { actions.append(CommandAction(id: "invertMask", title: String(localized: "Invert Mask"), aliases: ["invert"])) }
            actions.append(CommandAction(id: "deleteMask", title: String(localized: "Delete Mask"), aliases: ["remove mask"]))
        }
        return actions
    }

    /// Runs a palette row: going to a control here, edits through the session.
    func run(_ command: EditCommand) {
        switch command {
        case .focus(let id):
            guard let c = inspector.control(id) else { return }
            session.show(c.tool)
            inspector.use(session.tools)
            inspector.focus(c, changed: session.changedControls(inspector.allControls))
        case .action(let id):
            perform(id)
        case .switchModule(let tool, _):
            let wasThere = inspector.shows(tool)
            session.apply(command, in: inspector.mask)
            // One that wasn't on its page yet: go and see it.
            if !wasThere, session.tools.shows(tool), let group = EditControls.controls(of: tool).first?.group {
                inspector.use(session.tools)
                inspector.show(.group(group))
            }
        default:
            session.apply(command, in: inspector.mask)
        }
    }

    func perform(_ id: String) {
        switch id {
        case "before": showingOriginal.toggle()
        case "crop": startCropping()
        case "rotate": session.turn(.left)
        case "flip": session.turn(.flip)
        case "level": if library.canChange() { startCropping(); session.levelling = true }
        case "undo": session.undo()
        case "redo": session.redo()
        case "next": move(1)
        case "previous": move(-1)
        case "reject": library.setRejected(true, for: [session.photoID])
        case "unreject": library.setRejected(false, for: [session.photoID])
        case "resetAll": session.resetAll()
        case "copyEdit": session.saveNow(); library.copyEdit(from: session.photoID)
        case "pasteEdit": if let source = library.copiedEdit?.edit { session.paste(source) }
        case "draw.linear", "draw.radial":
            guard library.canChange(), session.canEdit else { return }
            let tool: ToolID = id == "draw.linear" ? .linearGradient : .radialGradient
            if inspector.drawing != tool { inspector.draw(tool) }
        case "wholePhoto": inspector.choose(nil)
        case "overlay": inspector.toggleOverlay()
        case "invertMask": if let mask = inspector.mask, let inverted = session.isInverted(mask) { session.setInverted(!inverted, mask) }
        case "deleteMask": if let mask = inspector.mask { session.delete(mask) }
        case "sidecar": session.saveNow(); library.exportDarktableSidecars(for: [session.photoID])
        default:
            if id.hasPrefix("export."), let f = Exporter.Format.allCases.first(where: { "export." + $0.rawValue == id }) {
                export(f)
            } else if id.hasPrefix("rate."), let n = Int(id.dropFirst(5)) {
                library.setRating(n, for: [session.photoID])
            } else if id.hasPrefix("aspect."), let aspect = CropAspect.allCases.first(where: { "aspect.\($0)" == id }) {
                startCropping()
                session.setCropAspect(aspect)
            } else if id.hasPrefix("mask.") {
                inspector.choose(NodeID(rawValue: String(id.dropFirst(5))))
            } else if id.hasPrefix("page.") {
                inspector.show(.from(String(id.dropFirst(5))))
            }
        }
    }

    func move(_ delta: Int) {
        guard let i = photos.firstIndex(where: { $0.id == session.photoID }) else { return }
        let j = i + delta
        guard photos.indices.contains(j) else { return }
        session.saveNow()
        focus = photos[j].id
    }

    func export(_ format: Exporter.Format) {
        session.saveNow()
        exporting = true
        Task {
            defer { exporting = false }
            // The original from this Mac, or downloaded from Lightmill's storage (paid plan).
            guard let original = await library.fetchOriginal(for: session.photoID) else {
                guard library.cloud.isAvailable else {
                    session.error = String(localized: "The original isn't here: \(library.originalDescription(for: session.photoID)).")
                    return
                }
                let settings = (try? JSONEncoder().encode(Exporter.JobSettings(format: format.rawValue, space: "displayP3"))) ?? Data()
                _ = try? library.store.requestExport(of: session.photoID, settings: settings)
                session.error = String(localized: "\(library.originalDescription(for: session.photoID)). The export is queued and will run there.")
                return
            }
            do {
                let temp = try await Exporter.export(original: original, filename: session.filename, graph: session.graph,
                                                     format: format, renderer: library.renderer)
                MacPanels.save(temp)
            } catch {
                session.error = error.localizedDescription
            }
        }
    }
}

/// Thumbnails of the current collection; click to switch photos.
struct Filmstrip: View {
    let photos: [PhotoSummary]
    @Binding var focus: String?

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 4) {
                    ForEach(photos) { p in
                        Thumbnail(photo: p, selected: p.id == focus)
                            .frame(width: 80, height: 80)
                            .id(p.id)
                            .onTapGesture { focus = p.id }
                    }
                }
                .padding(6)
            }
            .onAppear { if let f = focus { scroller.scrollTo(f, anchor: .center) } }
            .onChange(of: focus) { _, f in if let f { withAnimation { scroller.scrollTo(f, anchor: .center) } } }
        }
        .background(.background.secondary)
    }
}

/// Open and save panels.
@MainActor
enum MacPanels {
    static func chooseFolder(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Asks where to save a rendered export, then moves it there.
    static func save(_ temp: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = temp.lastPathComponent
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.moveItem(at: temp, to: dest)
    }
}
