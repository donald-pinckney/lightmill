import AppKit
import LightmillCore
import SwiftUI

/// Capture times are the camera's clock, stored as UTC: show them as they are.
let captureDateTimeStyle: Date.FormatStyle = {
    var s = Date.FormatStyle.dateTime.year().month().day().hour().minute()
    s.timeZone = LightmillStore.captureCalendar.timeZone
    return s
}()

/// The library grid. Click to select, ⌘-click to add or remove, ⇧-click for a range,
/// double-click (or Return) to develop; click the space between photos, or Esc, to select
/// none. Keys: 0–5, X, U, 6–9 apply to the selection,
/// B adds it to the target album, ⌫ moves it to the trash; arrows move. In apply mode a
/// click toggles the tool instead. Drag photos to the sidebar (albums, keywords, labels,
/// Trash), or within an album to reorder it. Drop files or folders from Finder to import.
struct MacLibraryGrid<MenuContent: View>: View {
    let photos: [PhotoSummary]
    /// Grouped by day (false for albums in their own order).
    let grouped: Bool
    @Binding var selection: Set<String>
    @Binding var focus: String?
    var applyHits: Set<String>? = nil
    /// In apply mode: the chip for photos that have the tool.
    var applyMark: ApplyMark? = nil
    var reorderAlbum: String? = nil
    let open: (String) -> Void
    var apply: (String) -> Void = { _ in }
    /// The context menu for a photo, given the photos it applies to.
    @ViewBuilder let menu: (PhotoSummary, [String]) -> MenuContent
    @Environment(Library.self) private var library
    @Environment(InspectorState.self) private var inspector
    @AppStorage("grid.thumbSize") private var thumbSize: Double = 180
    /// Keyboard focus, taken when the grid appears (coming back from Develop) and on every
    /// click, so the arrow and marking keys always reach it.
    @FocusState private var focused: Bool

    struct DaySection: Identifiable {
        var id: String
        var title: String?
        var photos: [PhotoSummary]
    }

    var sections: [DaySection] {
        guard grouped else { return [DaySection(id: "all", title: nil, photos: photos)] }
        let byID = Dictionary(photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var style = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide).year()
        style.timeZone = LightmillStore.captureCalendar.timeZone
        return DateGrouping.group(photos, by: .day, calendar: LightmillStore.captureCalendar).map { g in
            DaySection(id: g.start.map { "\($0.timeIntervalSince1970)" } ?? "undated",
                       title: g.start.map { $0.formatted(style) } ?? "No date",
                       photos: g.photoIDs.compactMap { byID[$0] })
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroller in
                GeometryReader { viewport in
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: thumbSize, maximum: thumbSize * 1.5), spacing: 6)],
                                  spacing: 6, pinnedViews: [.sectionHeaders]) {
                            ForEach(sections) { section in
                                Section {
                                    ForEach(section.photos) { cell($0) }
                                } header: {
                                    if let title = section.title {
                                        Text(title).font(.headline)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 4).padding(.vertical, 4)
                                            .background(.background)
                                    }
                                }
                            }
                        }
                        .padding(8)
                        // At least as tall as the window, so the space below the last row
                        // counts too.
                        .frame(minHeight: viewport.size.height, alignment: .top)
                        // A click between or below the photos selects none. Each photo's own
                        // click wins over this one.
                        .contentShape(Rectangle())
                        .onTapGesture { selection = []; focused = true }
                    }
                }
                .onChange(of: focus) { _, id in if let id { withAnimation { scroller.scrollTo(id) } } }
                // Back from Develop (or another view): where the last photo looked at is,
                // with the keys working.
                .onAppear {
                    if let f = focus { scroller.scrollTo(f, anchor: .center) }
                    DispatchQueue.main.async { focused = true }
                }
            }
            .cullingKeys(library, targets: { targets }, previous: { move(-1) }, next: { move(1) })
            .focused($focused)
            // The keys come back to the grid when the palette closes.
            .onChange(of: inspector.commandBarOpen) { _, open in if !open { focused = true } }
            .onKeyPress(.escape) {
                guard !selection.isEmpty else { return .ignored }
                selection = []
                return .handled
            }
            .onKeyPress(.return) { if let f = focus { open(f) }; return .handled }
            .onKeyPress(.upArrow) { move(-columnsGuess); return .handled }
            .onKeyPress(.downArrow) { move(columnsGuess); return .handled }
            .onKeyPress("b") { library.addToTargetAlbum(targets); return .handled }
            .onKeyPress(.delete) { if !targets.isEmpty { library.trash(targets) }; return .handled }
            .dropDestination(for: URL.self) { urls, _ in
                library.importFolders(urls)
                return true
            }
            Divider()
            infoBar
        }
    }

    func cell(_ photo: PhotoSummary) -> some View {
        GridThumbnail(photo: photo, selection: $selection, applied: applyHits?.contains(photo.id) == true ? applyMark : nil)
            .accessibilityIdentifier("photoCell")
            .id(photo.id)
            // One gesture for single and double clicks: a separate double-tap gesture made
            // every single click wait for the double-click interval (half a second) before
            // selecting. The first click of a double click selects; the second opens.
            .onTapGesture {
                focused = true
                if applyHits != nil { apply(photo.id); return }
                if NSApp.currentEvent?.clickCount ?? 1 >= 2 { open(photo.id) } else { click(photo.id) }
            }
            .contextMenu { menu(photo, selection.contains(photo.id) ? targets : [photo.id]) }
            .draggable(PhotoDrag.payload(selection.contains(photo.id) ? targets : [photo.id])) {
                Thumbnail(photo: photo).frame(width: 96, height: 96)
            }
            .dropDestination(for: String.self) { items, _ in
                guard let album = reorderAlbum else { return false }
                let ids = PhotoDrag.ids(items).filter { $0 != photo.id }
                guard !ids.isEmpty else { return false }
                library.movePhotos(ids, inAlbum: album, before: photo.id)
                return true
            }
    }

    /// The selection in grid order, or the focused photo.
    var targets: [String] {
        selection.isEmpty ? (focus.map { [$0] } ?? []) : photos.map(\.id).filter(selection.contains)
    }

    /// Rough number of columns, for ↑ ↓.
    var columnsGuess: Int { max(1, Int((NSApp.keyWindow?.frame.width ?? 1200) - 220) / Int(thumbSize + 6)) }

    func click(_ id: String) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if flags.contains(.shift), let anchor = focus,
                  let a = photos.firstIndex(where: { $0.id == anchor }), let b = photos.firstIndex(where: { $0.id == id }) {
            selection.formUnion(photos[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = [id]
        }
        focus = id
    }

    func move(_ delta: Int) {
        guard !photos.isEmpty else { return }
        let i = focus.flatMap { f in photos.firstIndex { $0.id == f } } ?? 0
        let j = min(max(i + delta, 0), photos.count - 1)
        focus = photos[j].id
        if !NSEvent.modifierFlags.contains(.shift) { selection = [photos[j].id] } else { selection.insert(photos[j].id) }
    }

    var infoBar: some View {
        HStack(spacing: 12) {
            if let id = focus, let p = photos.first(where: { $0.id == id }) {
                Text(p.info.filename).bold()
                if let camera = p.info.camera { Text(camera) }
                if let lens = p.info.lens { Text(lens) }
                if let date = p.info.captureTime {
                    Text(date, format: captureDateTimeStyle)
                }
                Text(library.originalDescription(for: id)).foregroundStyle(.secondary)
            } else {
                Text("\(photos.count) photos").foregroundStyle(.secondary)
            }
            Spacer()
            if selection.count > 1 { Text("\(selection.count) selected").foregroundStyle(.secondary) }
            if let target = library.album(library.targetAlbumID), target.kind == .album {
                Text("B adds to “\(target.name)”").foregroundStyle(.secondary)
            }
            Image(systemName: "square.grid.3x3").foregroundStyle(.secondary)
            Slider(value: $thumbSize, in: 100...360).frame(width: 120).controlSize(.small)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}

/// A grid cell that reads the selection itself, so it redraws whenever the selection
/// changes. Handed `selected` by the grid, cells the lazy grid kept across a change of
/// album kept their old outline after the selection was cleared (#9).
private struct GridThumbnail: View {
    let photo: PhotoSummary
    @Binding var selection: Set<String>
    var applied: ApplyMark?

    var body: some View {
        Thumbnail(photo: photo, selected: selection.contains(photo.id), applied: applied)
    }
}
