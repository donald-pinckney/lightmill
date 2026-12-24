import LightmillCore
import SwiftUI
import UIKit

/// Which tab the editor shows, and the mask whose tools the tabs have (`InspectorPages`).
@MainActor @Observable
final class EditorState: PagesHolder {
    var pages = InspectorPages(page: .group(.light))
}

/// iPhone and iPad editor. On iPhone: the photo, the current tool's controls under it,
/// and the tools in a row at the bottom, in reach of a thumb. On iPad, and on an iPhone
/// held sideways, the controls sit in a sidebar beside the photo. Tapping a slider's name brings it forward as a large dial, and the photo
/// gets the room; the Crop tool crops on the photo itself. Touch and hold the photo to
/// see the default develop.
struct EditorView: View {
    @State var session: EditSession
    /// Photo ids in library order, for keyboard ← → on iPad.
    let neighbours: [String]
    /// Which tab shows; kept by the caller, so it stays put from photo to photo.
    let state: EditorState
    /// Opens another photo in place of this one.
    let go: (String) -> Void
    @Environment(Library.self) private var library
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Compact on an iPhone held sideways.
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var showingOriginal = false
    @State private var exporting = false
    @State private var queuedMessage: String?
    @State private var confirmingReset = false
    @State private var showingInfo = false
    /// The slider brought forward as a dial, if any.
    @State private var focused: FocusedControl?
    /// The slider being dragged, and its value, shown over the photo.
    @State private var adjustingText: String?

    @State private var masks: MaskTool?

    var tab: ToolTab { ToolTab(state.pages.page) }

    var body: some View {
        Group {
            if sizeClass == .regular || verticalSizeClass == .compact {
                // iPad, or an iPhone held sideways: the photo beside the controls, so it
                // keeps the screen's height.
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        photo
                        if showsFilmstrip { filmstrip.padding(.bottom, 4) }
                    }
                    VStack(spacing: 0) {
                        toolBar.padding(.horizontal, 8).padding(.top, 8)
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        controls(panelHeight: nil)
                    }
                    .frame(width: sizeClass == .regular ? 390 : 340)
                    .background(Theme.surface.ignoresSafeArea(edges: [.trailing, .bottom]))
                }
            } else {
                VStack(spacing: 0) {
                    photo
                    if showsFilmstrip { filmstrip }
                    controls(panelHeight: tab == .crop ? 250 : 300)
                        .frame(height: focused != nil ? 150 : tab == .crop ? 250 : 300)
                        .background(Theme.surface)
                    toolBar
                        .padding(.horizontal, 6).padding(.top, 4)
                        .background(Theme.surface)
                }
            }
        }
        // Renaming a mask, the keyboard goes over the controls: the photo stays where it is.
        .ignoresSafeArea(.keyboard)
        .background(Theme.canvas.ignoresSafeArea())
        // The editor has its own tool row; the app's tabs would only crowd it.
        .toolbar(.hidden, for: .tabBar)
        .environment(\.focusControl, { control in withAnimation(.snappy(duration: 0.28)) { focused = control } })
        .environment(\.adjusting, { text in
            if (text == nil) != (adjustingText == nil) { withAnimation(.easeOut(duration: 0.15)) { adjustingText = text } }
            else { adjustingText = text }
        })
        .onChange(of: tab) { _, t in
            focused = nil
            withAnimation(.easeInOut(duration: 0.2)) { session.cropEditing = t == .crop }
        }
        .onAppear {
            // Another photo starts with the whole photo's tools.
            state.pages.choose(nil)
            masks = MaskTool(session, state)
            #if DEBUG
            if let t = LocalData.debugEditorTab.flatMap(ToolTab.init(rawValue:)) { state.pages.show(t.page) }
            #endif
            session.cropEditing = tab == .crop
        }
        .onChange(of: session.tools, initial: true) { state.pages.tools = session.tools }
        .onChange(of: session.graph.masks, initial: true) { state.pages.use(session.graph.masks) }
        .onChange(of: state.pages.mask) { focused = nil }
        .onChange(of: masks?.overlay) { _, mask in session.overlayMask = mask }
        #if DEBUG
        .task {
            guard let name = LocalData.debugFocus else { return }
            try? await Task.sleep(for: .seconds(2))
            if name == "Landscape" {
                // As if the phone were turned sideways.
                let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
                scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
            } else if name == "CropDemo" {
                // A straightened, cropped photo, to see the overlay line up.
                session.straighten(rotation: 3)
                session.setCrop(CGRect(x: 0.12, y: 0.1, width: 0.7, height: 0.75))
            } else if name.hasPrefix("Exposure") {
                focused = FocusedControl(title: "Exposure", value: binding(session, ExposureModule.self, \.exposure), range: -4...4,
                                         defaultValue: 0, format: { Formats.ev($0) })
                if name == "ExposureChange" {
                    // As the dial does: through the focused control's binding.
                    try? await Task.sleep(for: .seconds(1))
                    focused?.value.wrappedValue = 1.85
                }
            } else if let control = DebugLaunch.focusControl {
                // Any control, by its title or id ("Saturation", "color_grading.saturation").
                focused = FocusedControl(title: .verbatim(control.title),
                                         value: binding(session, control),
                                         range: control.range, defaultValue: session.startValue(control), format: control.format)
            }
        }
        #endif
        .onDisappear { session.cropEditing = false }
        .cullingKeys(library, targets: { [session.photoID] }, previous: { step(-1) }, next: { step(1) })
        .navigationTitle(session.filename)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task { await session.load() }
        .onDisappear { session.close() }
        .onChange(of: library.cloud.generation) { session.reloadFromStore() }
        .alert("Something went wrong", isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })) {
            Button("OK") { session.error = nil }
        } message: { Text(session.error ?? "") }
        .sheet(isPresented: $showingInfo) { NavigationStack { PhotoInfoView(photoID: session.photoID) } }
        .confirmationDialog("Reset all edits?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset All Edits", role: .destructive) { session.resetAll() }
        } message: {
            Text("The photo goes back to how it looked when you imported it.")
        }
        .alert(exportAlertTitle, isPresented: Binding(get: { queuedMessage != nil }, set: { if !$0 { queuedMessage = nil } })) {
            Button("OK") { queuedMessage = nil }
        } message: { Text(queuedMessage ?? "") }
    }

    var exportAlertTitle: LocalizedStringKey { library.cloud.isAvailable ? "Export queued" : "Can't export" }

    func step(_ delta: Int) {
        guard let i = neighbours.firstIndex(of: session.photoID) else { return }
        let j = i + delta
        guard neighbours.indices.contains(j) else { return }
        session.saveNow()
        go(neighbours[j])
    }

    /// Not while cropping or with a dial brought forward: the photo needs the room then.
    var showsFilmstrip: Bool { neighbours.count > 1 && tab != .crop && focused == nil }

    var filmstrip: some View {
        EditorFilmstrip(ids: neighbours, current: session.photoID) { id in
            session.saveNow()
            go(id)
        }
        .transition(.opacity)
    }

    var toolBar: some View {
        EditorToolBar(tab: Binding(get: { tab }, set: { state.pages.show($0.page) }),
                      tabs: ToolTab.allCases.filter { state.pages.has($0.page) }, edited: editedTabs)
    }

    /// The tool's controls, or the slider brought forward.
    /// - Parameter panelHeight: the list's own height, kept while the area shrinks for a
    ///   focused dial (nil: it fills the area, which doesn't change).
    func controls(panelHeight: CGFloat?) -> some View {
        ZStack(alignment: .top) {
            // Kept alive (hidden) and at its full height while a dial is brought forward,
            // so going back finds the list scrolled where it was, with its selections (the
            // Color Mixer's colour). A scroll view that shrinks loses its place.
            Color.clear
                .overlay(alignment: .top) {
                    VStack(spacing: 0) {
                        if let mask = session.graph.masks.first(where: { $0.id == state.pages.mask }) { MaskBar(mask: mask, holder: state) }
                        ToolPanel(tab: tab, session: session, holder: state, masks: masks)
                    }
                    .frame(height: panelHeight)
                }
                .clipped()
                .opacity(focused == nil ? 1 : 0)
                .allowsHitTesting(focused == nil)
                .accessibilityHidden(focused != nil)
            if let focused {
                FocusPanel(control: focused) { withAnimation(.snappy(duration: 0.28)) { self.focused = nil } }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .environment(\.endStep, session.endStep)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Theme.surface)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// Tabs with a tool changed from where the photo started, or of the chosen mask.
    var editedTabs: Set<ToolTab> {
        var always: Set<ToolTab> = session.graph.masks.isEmpty ? [] : [.masks]
        if session.isCropTabChanged { always.insert(.crop) }
        if state.pages.mask != nil {
            return always.union(session.changedControls(state.pages.allControls).map { ToolTab(.group($0.group)) })
        }
        let tools: [ToolTab: [ToolID]] = [
            .light: [ExposureModule.tool, HighlightsShadowsModule.tool, SigmoidModule.tool],
            .tone: [ToneEqualizerModule.tool, LocalContrastModule.tool],
            .color: [ColorCalibrationModule.tool, ColorEqualizerModule.tool],
            .grade: [ColorBalanceRGBModule.tool],
            .detail: [DenoiseModule.tool, SharpenModule.tool, LensModule.tool],
        ]
        return always.union(tools.filter { $0.value.contains(where: session.isChanged) }.map(\.key))
    }

    /// The photo's rating, reject and labels: a quick mark while editing (culling has
    /// its own place; this is for the odd one).
    var markMenu: some View {
        let photo = library.photos.first { $0.id == session.photoID }
        let ids = [session.photoID]
        return Menu {
            Section("Rating") {
                ForEach((0...5).reversed(), id: \.self) { s in
                    Button { library.setRating(s, for: ids) } label: {
                        if photo?.rating == s && photo?.rejected != true { Label(s == 0 ? "No Stars" : String(repeating: "★", count: s), systemImage: "checkmark") }
                        else { Text(s == 0 ? "No Stars" : .verbatim(String(repeating: "★", count: s))) }
                    }
                }
                Button(role: .destructive) { library.setRejected(!(photo?.rejected ?? false), for: ids) } label: {
                    Label(photo?.rejected == true ? "Un-reject" : "Reject", systemImage: "xmark.circle")
                }
            }
            Section("Color Label") {
                ForEach(0..<5, id: \.self) { n in
                    Button { library.toggleColorLabel(n, for: ids) } label: {
                        Label { Text(library.labelTitle(n)) } icon: { Thumbnail.labelSwatch(n) }
                    }
                }
            }
        } label: {
            Label("Rating and Labels",
                  systemImage: photo?.rejected == true ? "xmark.circle" : (photo?.rating ?? 0) > 0 ? "star.fill" : "star")
        }
    }

    var photo: some View {
        PhotoCanvas(session: session, showingOriginal: showingOriginal, pressing: $showingOriginal, masks: masks)
            .overlay(alignment: .top) {
                if let adjustingText {
                    Text(adjustingText)
                        .font(.footnote.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 10)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        .allowsHitTesting(false)
                }
            }
    }

    @ToolbarContentBuilder
    var toolbar: some ToolbarContent {
        // Every item has a title: when the bar is too narrow, iOS folds items into a menu
        // that shows their titles (icons alone showed as blank rows). Five items fit an
        // iPhone; the rest live in More.
        ToolbarItemGroup(placement: .topBarTrailing) {
            markMenu.disabled(library.isReadOnly)
            Button { session.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!session.canUndo).keyboardShortcut("z", modifiers: .command)
            Button { session.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!session.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
            Menu {
                ForEach(Exporter.Format.allCases) { format in
                    Button("Export \(format.rawValue)") { export(format) }
                }
            } label: {
                if exporting { ProgressView() } else { Label("Export", systemImage: "square.and.arrow.up") }
            }
            Menu {
                Button { showingInfo = true } label: { Label("Info", systemImage: "info.circle") }
                Button(role: .destructive) { confirmingReset = true } label: {
                    Label("Reset All Edits…", systemImage: "arrow.counterclockwise")
                }
                .disabled(library.isReadOnly)
            } label: { Label("More", systemImage: "ellipsis.circle") }
        }
    }

    func export(_ format: Exporter.Format) {
        session.saveNow()
        exporting = true
        Task {
            defer { exporting = false }
            // The original from this device, or downloaded from Lightmill's storage (paid plan).
            guard let original = await library.fetchOriginal(for: session.photoID) else {
                guard library.cloud.isAvailable else {
                    queuedMessage = String(localized: "The original isn't on this device: \(library.originalDescription(for: session.photoID)).")
                    return
                }
                // Not reachable from here: queue the export for a device that has it.
                let settings = (try? JSONEncoder().encode(Exporter.JobSettings(format: format.rawValue, space: "displayP3"))) ?? Data()
                _ = try? library.store.requestExport(of: session.photoID, settings: settings)
                queuedMessage = String(localized: "\(library.originalDescription(for: session.photoID)). The export will run there next time Lightmill opens.")
                return
            }
            do {
                let url = try await Exporter.export(original: original, filename: session.filename, graph: session.graph,
                                                    format: format, renderer: library.renderer)
                share(url)
            } catch {
                session.error = error.localizedDescription
            }
        }
    }

    func share(_ url: URL) {
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.keyWindow?.rootViewController else { return }
        vc.popoverPresentationController?.sourceView = root.view
        vc.popoverPresentationController?.sourceRect = CGRect(x: root.view.bounds.maxX - 60, y: 60, width: 1, height: 1)
        root.present(vc, animated: true)
    }
}
