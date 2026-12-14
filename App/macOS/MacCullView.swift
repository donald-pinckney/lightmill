import AppKit
import LightmillCore
import SwiftUI

/// Culling on the Mac: the photo as big as the window allows, a filmstrip of the queue
/// with each photo's mark, and a bar of labelled buttons with their keys. Deciding moves
/// straight on (a short flash says what was decided), as Lightroom and Photo Mechanic do;
/// the phone's card swipe felt out of place on a desktop (the Mac session, 2026-12-10).
/// Done is in the window's toolbar and Undo in the Edit menu, like any Mac app.
///
/// Keys: → keep, ← or X reject, ↑ or space skip, 1–5 stars, Z or a click to check focus
/// at 100 % (drag to look around), Esc done (the toolbar's Done Culling, so it works
/// wherever the keyboard is; at 100 % it goes back to the fitted view first), ⌘Z undo. Click a photo in the filmstrip to
/// go back to it.
struct MacCullView: View {
    @Environment(Library.self) private var library
    let model: CullModel
    let done: () -> Void

    @State private var images: [String: CGImage] = [:]
    /// Full-size renders for checking focus, of the current photo only.
    @State private var fullSize: [String: CGImage] = [:]
    private var zoomed: Bool {
        get { model.zoomed }
        nonmutating set { model.zoomed = newValue }
    }
    @State private var zoomAnchor: UnitPoint = .center
    @State private var pan: CGSize = .zero
    @State private var panStart: CGSize = .zero
    @State private var flash: Flash?
    @State private var offline: (done: Int, total: Int)?
    @FocusState private var focused: Bool

    struct Flash: Equatable {
        let id = UUID()
        let text: String
        let symbol: String
        let color: Color
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if model.isFinished {
                    finished
                } else if let id = model.current {
                    photo(id)
                }
                if let flash { flashView(flash) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            Divider()
            filmstrip
            Divider()
            bar
        }
        .background(Color.black)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onKeyPress(.rightArrow) { decide(.keep); return .handled }
        .onKeyPress(.leftArrow) { decide(.reject); return .handled }
        .onKeyPress(.upArrow) { decide(.skip); return .handled }
        .onKeyPress(.space) { decide(.skip); return .handled }
        .onKeyPress("x") { decide(.reject); return .handled }
        .onKeyPress("z") { toggleZoom(at: .center); return .handled }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let n = press.characters.first?.wholeNumberValue, (1...5).contains(n) else { return .ignored }
            decide(.rate(n))
            return .handled
        }
        .task(id: model.current) { await loadImages() }
        .task(id: zoomed ? model.current : nil) { await loadFullSize() }
        .task {
            // Fetch every proxy in the queue now, so culling keeps working offline.
            await library.makeAvailableOffline(model.queue) { done, total in
                Task { @MainActor in offline = total == 0 || done == total ? nil : (done, total) }
            }
        }
        // Culling writes marks straight to the store; the grid must read them again.
        .onDisappear { library.refresh() }
        .alert("Something went wrong", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
    }

    // MARK: The photo

    @ViewBuilder
    func photo(_ id: String) -> some View {
        if let image = (zoomed ? fullSize[id] : nil) ?? images[id] {
            GeometryReader { geo in
                let fit = Self.fitted(CGSize(width: image.width, height: image.height), in: geo.size)
                let scale = zoomed ? Self.actualSizeScale(image: image, full: library.photo(id)?.info, fitted: fit) : 1
                Image(decorative: image, scale: 1)
                    .resizable()
                    .interpolation(zoomed ? .medium : .high)
                    .frame(width: fit.width, height: fit.height)
                    .scaleEffect(scale, anchor: zoomAnchor)
                    .offset(zoomed ? pan : .zero)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { location in
                        // Where on the photo was clicked, so 100 % shows that spot.
                        let origin = CGPoint(x: (geo.size.width - fit.width) / 2, y: (geo.size.height - fit.height) / 2)
                        let u = UnitPoint(x: min(max((location.x - origin.x) / fit.width, 0), 1),
                                          y: min(max((location.y - origin.y) / fit.height, 0), 1))
                        toggleZoom(at: u)
                    }
                    .gesture(DragGesture(minimumDistance: 2).onChanged { g in
                        guard zoomed else { return }
                        pan = CGSize(width: panStart.width + g.translation.width, height: panStart.height + g.translation.height)
                    }.onEnded { _ in panStart = pan })
            }
            .padding(zoomed ? 0 : 16)
            .overlay(alignment: .topLeading) { markBadge(id) }
            .overlay(alignment: .topTrailing) {
                if zoomed {
                    Text(fullSize[id] == nil ? "Loading 100 %…" : "100 %")
                        .font(.caption.weight(.semibold)).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: Capsule()).foregroundStyle(.white).padding(12)
                }
            }
        } else {
            ProgressView().controlSize(.large)
        }
    }

    /// The size a photo of `size` takes fitted in `box`.
    static func fitted(_ size: CGSize, in box: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, box.width > 0, box.height > 0 else { return box }
        let s = min(box.width / size.width, box.height / size.height)
        return CGSize(width: size.width * s, height: size.height * s)
    }

    /// The zoom that shows the photo's pixels one to one with the screen's.
    static func actualSizeScale(image: CGImage, full: PhotoInfo?, fitted: CGSize) -> CGFloat {
        let backing = NSScreen.main?.backingScaleFactor ?? 2
        let pixels = CGFloat(max(full?.width ?? 0, image.width))
        return max(pixels / backing / max(fitted.width, 1), 1)
    }

    /// The photo's mark now: what this session decided, or what it had already.
    @ViewBuilder
    func markBadge(_ id: String) -> some View {
        let _ = model.revision
        let summary = try? library.store.summary(id)
        HStack(spacing: 6) {
            if summary?.rejected == true {
                Label("Rejected", systemImage: "xmark.circle.fill").foregroundStyle(.red)
            } else if let r = summary?.rating, r > 0 {
                Text(String(repeating: "★", count: r)).foregroundStyle(.yellow)
            }
        }
        .font(.callout.weight(.semibold))
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(.black.opacity(0.55), in: Capsule())
        .padding(24)
        .opacity(summary?.rejected == true || (summary?.rating ?? 0) > 0 ? 1 : 0)
    }

    func flashView(_ f: Flash) -> some View {
        Label(f.text, systemImage: f.symbol)
            .font(.system(size: 28, weight: .bold, design: .rounded))
            .foregroundStyle(f.color)
            .padding(.horizontal, 22).padding(.vertical, 12)
            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 14))
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
            .allowsHitTesting(false)
    }

    var finished: some View {
        ContentUnavailableView {
            Label("All done", systemImage: "checkmark.circle")
        } description: {
            Text("\(model.kept) kept, \(model.rejected) rejected, \(model.total - model.kept - model.rejected) skipped.")
        } actions: {
            Button("Done") { done() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            if model.canUndo { Button("Undo Last") { model.undo() } }
        }
        .foregroundStyle(.white)
    }

    // MARK: Filmstrip and bar

    var filmstrip: some View {
        ScrollViewReader { scroller in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 4) {
                    ForEach(Array(model.queue.enumerated()), id: \.offset) { i, id in
                        filmstripCell(i, id)
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 6)
            }
            .frame(height: 84)
            .onAppear { scroller.scrollTo(model.position, anchor: .center) }
            .onChange(of: model.position) { _, p in withAnimation(.snappy) { scroller.scrollTo(p, anchor: .center) } }
        }
        .background(Color(white: 0.08))
    }

    @ViewBuilder
    func filmstripCell(_ i: Int, _ id: String) -> some View {
        let _ = model.revision
        if let summary = try? library.store.summary(id) {
            Thumbnail(photo: summary, selected: i == model.position)
                .frame(width: 72, height: 72)
                .opacity(i == model.position ? 1 : 0.75)
                .id(i)
                .onTapGesture { zoomed = false; model.move(to: i); focused = true }
                .help(summary.info.filename)
        }
    }

    var bar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.current.flatMap { library.photo($0)?.info.filename } ?? " ").bold().lineLimit(1)
                    .accessibilityIdentifier("cullFilename")
                Text(status).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    .accessibilityIdentifier("cullStatus")
            }
            .frame(minWidth: 200, alignment: .leading)
            Spacer()
            Group {
                Button { decide(.reject) } label: { Label("Reject", systemImage: "xmark") }
                    .tint(.red).help("Reject (← or X)")
                Button { decide(.skip) } label: { Label("Skip", systemImage: "arrow.up") }
                    .help("Skip for now (↑ or Space)")
                Button { decide(.keep) } label: { Label("Keep", systemImage: "checkmark") }
                    .tint(.green).help("Keep, with a star if it has none (→)")
                Divider().frame(height: 18)
                ForEach(1...5, id: \.self) { n in
                    Button("\(n)★") { decide(.rate(n)) }
                        .help(String(localized: "Keep with \(n) stars") + " (\(n))")
                }
            }
            .buttonStyle(.bordered)
            .disabled(model.isFinished)
            Spacer()
            Button(zoomed ? "Fit" : "100 %") { toggleZoom(at: .center) }
                .buttonStyle(.bordered)
                .help("Check focus at 100 % (Z, or click the photo)")
                .disabled(model.isFinished)
                .frame(minWidth: 200, alignment: .trailing)
        }
        .controlSize(.large)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.bar)
        .environment(\.colorScheme, .dark)
    }

    var status: String {
        var parts = [model.isFinished ? String(localized: "Finished") : String(localized: "\(model.position + 1) of \(model.total)"),
                     String(localized: "\(model.kept) kept · \(model.rejected) rejected")]
        if let offline { parts.append(String(localized: "saving previews \(offline.done)/\(offline.total)")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Actions

    func decide(_ d: CullSession.Decision) {
        guard !model.isFinished else { return }
        model.decide(d)
        zoomed = false
        pan = .zero; panStart = .zero
        let f: Flash = switch d {
        case .keep: Flash(text: "Kept", symbol: "checkmark", color: .green)
        case .reject: Flash(text: "Rejected", symbol: "xmark", color: .red)
        case .skip: Flash(text: "Skipped", symbol: "arrow.up", color: .gray)
        case .rate(let n): Flash(text: String(repeating: "★", count: min(max(n, 1), 5)), symbol: "checkmark", color: .yellow)
        }
        withAnimation(.easeOut(duration: 0.12)) { flash = f }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            if flash == f { withAnimation(.easeIn(duration: 0.2)) { flash = nil } }
        }
    }

    func toggleZoom(at anchor: UnitPoint) {
        guard !model.isFinished else { return }
        if zoomed {
            zoomed = false
        } else {
            zoomAnchor = anchor
            zoomed = true
        }
        pan = .zero; panStart = .zero
    }

    /// Renders the current and next few photos, and lets go of ones out of reach.
    func loadImages() async {
        guard let current = model.current else { return }
        let wanted = [current] + model.upcoming(3)
        images = images.filter { wanted.contains($0.key) }
        fullSize = fullSize.filter { $0.key == current }
        for id in wanted where images[id] == nil {
            if let image = await library.preview(for: id, maxEdge: 2560) { images[id] = image }
        }
    }

    /// The current photo at full size, for 100 %: from the original when it's here.
    func loadFullSize() async {
        guard zoomed, let id = model.current, fullSize[id] == nil else { return }
        let edge = library.photo(id).map { max($0.info.width, $0.info.height) } ?? 0
        if edge > 2560, let image = await library.preview(for: id, maxEdge: edge) { fullSize[id] = image }
    }
}
