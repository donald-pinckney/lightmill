import AppKit
import LightmillCore
import SwiftUI

/// The menu bar. Everything has a menu item and a shortcut, as Mac users expect.
struct LightmillCommands: Commands {
    @FocusedValue(\.lightmillActions) private var actions

    var inLibrary: Bool { actions?.mode == .library }
    /// The library is from a newer version, so everything that changes it is off.
    var locked: Bool { actions?.canChange == false }

    /// Whether a text field has the keyboard (its field editor is the first responder).
    static var typing: Bool { TextEntry.active }

    var body: some Commands {
        // Library undo (albums, keywords, marks, stacks, trash). In Develop, the edit's
        // own undo (the toolbar buttons) handles ⌘Z.
        CommandGroup(replacing: .undoRedo) {
            Button(actions?.undoName.map { "Undo \($0)" } ?? "Undo") { actions?.undo() }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(actions?.undoName == nil || actions?.mode == .develop)
            Button(actions?.redoName.map { "Redo \($0)" } ?? "Redo") { actions?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(actions?.redoName == nil || actions?.mode == .develop)
        }
        CommandGroup(replacing: .newItem) {
            Group {
                // As in Photos: with photos selected, the new album starts with them.
                Button((actions?.selectedCount ?? 0) > 0 ? "New Album with Selection…" : "New Album…") { actions?.newAlbum(.album) }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Smart Album…") { actions?.newAlbum(.smart) }.keyboardShortcut("n", modifiers: [.command, .option])
                Button("New Folder…") { actions?.newAlbum(.folder) }.keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Save Search as Smart Album…") { actions?.saveSearch?() }.disabled(actions?.saveSearch == nil)
            }
            .disabled(locked)
        }
        CommandGroup(after: .newItem) {
            Divider()
            Button("Import Photos…") { actions?.importPhotos() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(locked)
            Button("Import darktable Library…") { actions?.importDarktable() }
                .disabled(locked)
            Divider()
            Button("Export Selected…") { actions?.exportSelected() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(actions?.hasSelection != true)
            Button("Write darktable Sidecars for Selected") { actions?.writeSidecars() }
                .disabled(actions?.hasSelection != true || locked)
        }
        // Edit's clipboard items, re-made so they can mean photos: in a text field Copy,
        // Paste and Select All work on the text, as always; elsewhere Copy and Paste copy
        // a photo's edit onto others, and Select All selects every photo showing.
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) }
                .keyboardShortcut("x", modifiers: .command)
            Button("Copy") {
                if !Self.typing, let copy = actions?.copyEdit { copy() } else {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
            }
            .keyboardShortcut("c", modifiers: .command)
            Button("Paste") {
                if !Self.typing, let paste = actions?.pasteEdit { paste() } else {
                    NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                }
            }
            .keyboardShortcut("v", modifiers: .command)
            Button("Select All") {
                if Self.typing {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                } else {
                    actions?.selectAll()
                }
            }
            .keyboardShortcut("a", modifiers: .command)
            Button("Select None") { actions?.selectNone() }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled((actions?.selectedCount ?? 0) == 0)
        }
        CommandGroup(replacing: .textEditing) {
            Button(actions?.mode == .develop ? "Find a Tool…" : "Find") { actions?.find() }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(actions == nil)
        }
        CommandGroup(after: .saveItem) {
            Button("Sync Now") { actions?.syncNow() }.keyboardShortcut("s", modifiers: [.command, .option])
        }
        // In the system's View menu, above its toolbar and sidebar items: a second
        // CommandMenu("View") would add another View menu beside it.
        CommandGroup(before: .toolbar) {
            Button("Library") { actions?.showLibrary() }.keyboardShortcut("g", modifiers: [])
            Button("Develop") { actions?.showDevelop() }.keyboardShortcut("d", modifiers: [])
            Divider()
            Button(actions?.cullsSelection == true ? "Cull Selected Photos" : "Cull Unmarked Photos") { actions?.cull() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(locked)
            Button("Compare Selected Photos") { actions?.compare?() }.keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(actions?.compare == nil)
            Button("Apply Mode…") { actions?.applyMode() }.keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(locked)
            Divider()
            // Develop's tool groups, as Lightroom's ⌘1–⌘7 open its panels.
            Button("Edited Tools") { actions?.showInspectorPage?(.edited) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(actions?.showInspectorPage == nil)
            ForEach(Array(ToolGroup.allCases.enumerated()), id: \.element) { i, g in
                Button("\(g.title) Tools") { actions?.showInspectorPage?(.group(g)) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                    .disabled(actions?.showInspectorPage == nil || actions?.inspectorPages.contains(.group(g)) != true)
            }
            Button("Masks") { actions?.showInspectorPage?(.masks) }
                .keyboardShortcut("7", modifiers: .command)
                .disabled(actions?.showInspectorPage == nil)
            Button("Mask Overlay") { actions?.toggleMaskOverlay?() }
                .keyboardShortcut("o", modifiers: [])
                .disabled(actions?.toggleMaskOverlay == nil)
            Button("Crop") { actions?.crop?() }
                .keyboardShortcut("c", modifiers: [])
                .disabled(actions?.crop == nil)
            Divider()
        }
        CommandMenu("Photo") {
            Button("Add to Album…") { actions?.addToAlbum() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(actions?.hasSelection != true || locked)
            Button(actions?.targetName.map { "Add to “\($0)”   B" } ?? "Add to Last Album   B") { actions?.addToTarget?() }
                .disabled(actions?.addToTarget == nil || actions?.hasSelection != true || locked)
            // ⌘C and ⌘V do these when no text field has the keyboard.
            Button("Copy Edit   ⌘C") { actions?.copyEdit?() }
                .disabled(actions?.copyEdit == nil)
            Button("Paste Edit   ⌘V") { actions?.pasteEdit?() }
                .disabled(actions?.pasteEdit == nil || locked)
            Divider()
            // ⌘K is the command palette, as in most apps now.
            Button("Keywords…") { actions?.keywords() }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(actions?.hasSelection != true || locked)
            Button("Info…") { actions?.info?() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(actions?.info == nil)
            Divider()
            Button("Stack") { actions?.stack() }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(actions?.hasSelection != true || !inLibrary || locked)
            Button("Unstack") { actions?.unstack?() }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(actions?.unstack == nil || locked)
            Divider()
            Button(actions?.inTrash == true ? LocalizedStringKey("Delete Now…") : LocalizedStringKey("Move to Trash")) { actions?.trash() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(actions?.hasSelection != true || !inLibrary || locked)
            Button("Empty Trash…") { actions?.emptyTrash() }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(locked)
            Divider()
            Text("Rate: 0–5   Reject: X   Un-reject: U")
            Text("Color labels: 6 red, 7 yellow, 8 green, 9 blue")
            Text("Before/after: \\   Next/previous: → ←")
        }
    }
}

/// Mac settings window.
struct MacSettings: View {
    @Environment(Library.self) private var library

    var body: some View {
        TabView {
            if let account = library.cloud.accountView() {
                account.tabItem { Label("Account", systemImage: "person.crop.circle") }
            }
            ImportTemplateView().tabItem { Label("Import", systemImage: "square.and.arrow.down") }
            MacExportSettings().tabItem { Label("Export", systemImage: "square.and.arrow.up") }
            MacUpdateSettings().tabItem { Label("Updates", systemImage: "arrow.down.circle") }
            AcknowledgementsView(showsDone: false).tabItem { Label("Credits", systemImage: "heart") }
        }
        .frame(width: 520, height: 640)
    }
}

/// Whether the app asks GitHub once a day for a newer version (`AppUpdates`).
struct MacUpdateSettings: View {
    @Environment(AppUpdates.self) private var updates
    @AppStorage(AppUpdates.enabledKey) private var enabled = true

    var body: some View {
        Form {
            Toggle("Tell me when a new version is out", isOn: $enabled)
                .onChange(of: enabled) { Task { await updates.start() } }
                .disabled(updates.current == nil)
            Group {
                if let current = updates.current {
                    Text("This is version \(current.description).")
                } else {
                    Text("This build was made from source, so it doesn’t check for new versions.")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
    }
}

struct MacExportSettings: View {
    @State private var folder = ExportJobRunner.destination

    var body: some View {
        Form {
            LabeledContent("Export folder") {
                HStack {
                    Text(folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Choose…") {
                        if let url = MacPanels.chooseFolder(prompt: String(localized: "Use This Folder")) {
                            try? ExportJobRunner.setDestination(url)
                            folder = url
                        }
                    }
                }
            }
            Text("Exports queued on your other devices, for photos whose originals are on this Mac, are saved here.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
    }
}
