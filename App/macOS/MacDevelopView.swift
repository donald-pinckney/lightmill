import AppKit
import LightmillCore
import SwiftUI

/// Develop: the photo, the inspector beside it (a rail of tool groups, Find, and an Edited
/// view), and a filmstrip below. Keyboard first:
/// - ⌘K or / opens the command palette (tools, modules, actions);
/// - an active control (clicked, or chosen in the palette) takes ← → (⇧ ×10, ⌥ fine), ↑ ↓
///   move between controls, ⌫ resets it, = types a value, Esc lets go; h j k l too;
/// - with no active control, ← → move through the filmstrip, and ↑ ↓ adjust the slider
///   under the pointer;
/// - C goes to Geometry, where the photo shows the crop's frame, and back;
/// - \ toggles before/after (hold the mouse on the photo for a quick look); rating and
///   label keys work as in the library.
struct MacDevelopView: View {
    @State var session: EditSession
    let photos: [PhotoSummary]
    @Binding var focus: String?
    @Environment(Library.self) private var library
    @Environment(InspectorState.self) private var inspector
    @State private var showingOriginal = false
    @State private var pressing = false
    @State private var exporting = false
    /// Show highlights in HDR on screens that can.
    @AppStorage("editor.hdr") private var hdr = true
    /// The keyboard: Develop's keys work once it has it. Taken on opening, after the
    /// palette closes, and when a slider becomes the active control.
    @FocusState private var keyboard: Bool

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                PhotoCanvas(session: session, showingOriginal: showingOriginal || pressing, pressing: $pressing)
                    .frame(minWidth: 400)
                    // Develop's keys work while the photo has the keyboard: the handlers
                    // below see what it gets. Not the whole view, as that would hand the
                    // keyboard on to the first text field in it, Find.
                    .focusable()
                    .focusEffectDisabled()
                    .focused($keyboard)
                    .overlay(alignment: .top) {
                        if let id = inspector.active, let control = EditControls.control(id) {
                            ActiveControlHUD(control: control, session: session).padding(.top, 14)
                        }
                    }
                MacInspector(session: session)
                    .frame(minWidth: 320, idealWidth: 370, maxWidth: 480)
            }
            Divider()
            Filmstrip(photos: photos, focus: $focus)
                .frame(height: 92)
        }
        .overlay(alignment: .top) {
            if inspector.commandBarOpen {
                MacCommandBar(placeholder: "Find a tool, module or action",
                              hint: "on a tool: ← → nudge · ↑↓ next tool · = type · esc done",
                              suggest: { palette.suggestions(for: $0, edit: (session.history, session.context), limit: 9) }, run: run)
                    .padding(.top, 60)
                    .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .animation(.snappy(duration: 0.15), value: inspector.commandBarOpen)
        .cullingKeys(library, targets: { [session.photoID] }, previous: { arrow(-1) }, next: { arrow(1) }, focusable: false)
        .onAppear { takeKeyboard() }
        .onChange(of: inspector.keyboardReturned) { takeKeyboard() }
        .onChange(of: inspector.commandBarOpen) { _, open in if !open { takeKeyboard() } }
        // The Geometry page crops: also when Develop opens on it, or moves to another photo.
        .onChange(of: inspector.isCropping, initial: true) { syncCropping() }
        .onChange(of: session.levelling) { _, on in if on { takeKeyboard() } }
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
            guard inspector.active != nil else { return .ignored }
            inspector.active = nil
            return .handled
        }
        .onKeyPress(.delete) {
            guard let c = activeControl, !TextEntry.active else { return .ignored }
            session.apply([.reset(control: c.id)])
            return .handled
        }
        .onKeyPress(keys: ["=", .return]) { _ in
            guard let c = activeControl, !TextEntry.active else { return .ignored }
            inspector.typing = c.id
            return .handled
        }
        .onKeyPress("/") { guard !TextEntry.active else { return .ignored }; openBar(""); return .handled }
        .task(id: hdr) { session.hdr = hdr && Platform.supportsHDR }
        .onKeyPress("\\") { guard !TextEntry.active else { return .ignored }; showingOriginal.toggle(); return .handled }
        .toolbar {
            ToolbarItemGroup {
                Button { session.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .disabled(!session.canUndo).keyboardShortcut("z", modifiers: .command)
                Button { session.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .disabled(!session.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
                Toggle(isOn: $showingOriginal) { Label("Before", systemImage: "square.split.2x1") }
                    .help("Show the default develop (\\)")
                if Platform.supportsHDR {
                    Toggle(isOn: $hdr) { Label("HDR", systemImage: "sun.max") }
                        .help("Show highlights in HDR on this screen. Exports are SDR for now.")
                }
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
        .task { await session.load() }
        .onDisappear { session.saveNow(); session.cropEditing = false }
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

    var activeControl: EditControl? { inspector.active.flatMap(EditControls.control) }

    /// Gives Develop's keys the keyboard (the photo takes it).
    func takeKeyboard() {
        DispatchQueue.main.async { keyboard = true }
    }

    /// The keyboard step, with ⇧ ten times bigger and ⌥ ten times finer.
    func step(_ c: EditControl) -> Float {
        let flags = NSEvent.modifierFlags
        return c.step * (flags.contains(.shift) ? 10 : flags.contains(.option) ? 0.1 : 1)
    }

    /// ← →: adjust the active control, or move through the filmstrip.
    func arrow(_ dir: Int) {
        if let c = activeControl {
            session.set(c, session.value(c) + Float(dir) * step(c))
        } else {
            move(dir)
        }
    }

    /// ↑ ↓: the previous / next control on the page when one is active; otherwise they
    /// adjust the slider under the pointer (up raises it).
    func vertical(_ dir: Int) -> KeyPress.Result {
        if let id = inspector.active {
            let list = inspector.visibleControls
            guard !list.isEmpty else { return .handled }
            let i = list.firstIndex(of: id) ?? (dir > 0 ? -1 : list.count)
            inspector.active = list[min(max(i + dir, 0), list.count - 1)]
            return .handled
        }
        if let id = inspector.hovered, let c = EditControls.control(id) {
            session.set(c, session.value(c) - Float(dir) * step(c))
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

    func openBar(_ text: String) {
        inspector.commandText = text
        inspector.commandBarOpen = true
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
        if Platform.supportsHDR { actions.append(CommandAction(id: "hdr", title: String(localized: "HDR Preview"), aliases: ["hdr"])) }
        for f in Exporter.Format.allCases {
            actions.append(CommandAction(id: "export." + f.rawValue, title: String(localized: "Export \(f.rawValue)…"), aliases: ["export", "save"]))
        }
        for p in InspectorState.Page.all {
            actions.append(CommandAction(id: "page." + p.key, title: p == .edited ? String(localized: "Show Edited") : String(localized: "Show \(p.title) Tools"),
                                         aliases: p == .edited ? ["edited", "changes", "what changed"] : ["go " + p.title.lowercased()]))
        }
        return CommandPalette(controls: EditControls.all.filter { session.isSceneReferred || !$0.rawOnly }, actions: actions)
    }

    /// Runs a palette row: going to a control here, edits through the session.
    func run(_ command: EditCommand) {
        switch command {
        case .focus(let id):
            if let c = EditControls.control(id), !inspector.visibleControls.contains(id) {
                inspector.show(.group(c.group))
            }
            inspector.active = id
        case .action(let id):
            perform(id)
        default:
            session.apply([command])
        }
    }

    func perform(_ id: String) {
        switch id {
        case "before": showingOriginal.toggle()
        case "crop": startCropping()
        case "rotate": session.rotateLeft()
        case "flip": session.flipHorizontally()
        case "level": if library.canChange() { startCropping(); session.levelling = true }
        case "undo": session.undo()
        case "redo": session.redo()
        case "next": move(1)
        case "previous": move(-1)
        case "reject": library.setRejected(true, for: [session.photoID])
        case "unreject": library.setRejected(false, for: [session.photoID])
        case "resetAll": session.resetAll()
        case "copyEdit": session.saveNow(); library.copyEdit(from: session.photoID)
        case "pasteEdit": if let source = library.copiedEdit?.history { session.paste(source) }
        case "sidecar": session.saveNow(); library.exportDarktableSidecars(for: [session.photoID])
        case "hdr": hdr.toggle()
        default:
            if id.hasPrefix("export."), let f = Exporter.Format.allCases.first(where: { "export." + $0.rawValue == id }) {
                export(f)
            } else if id.hasPrefix("rate."), let n = Int(id.dropFirst(5)) {
                library.setRating(n, for: [session.photoID])
            } else if id.hasPrefix("aspect."), let aspect = CropAspect.allCases.first(where: { "aspect.\($0)" == id }) {
                startCropping()
                session.setCropAspect(aspect)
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
                let temp = try await Exporter.export(original: original, filename: session.filename, history: session.history,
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
