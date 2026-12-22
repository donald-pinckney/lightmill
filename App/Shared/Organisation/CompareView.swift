import LightmillCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Photos to compare, for presenting `CompareView`.
struct CompareRequest: Identifiable {
    let ids: [String]
    let title: String
    var id: String { ids.joined(separator: ",") }
    /// How many photos fit on screen together, sensibly.
    static let maxPhotos = 6
}

/// Side by side, to choose between near-identical shots (a burst, a bracket of framings).
/// Zoom and pan are shared: pinch or double-tap any photo and all of them show the same
/// spot, so focus and expression can be checked like for like. Each photo can be kept
/// (a star if it has none, as in culling) or rejected, which takes it out of the
/// comparison and gives the others the room; "Keep Only This" keeps one and rejects the
/// rest.
///
/// Long-press a photo (iPhone, iPad) for it on its own, large, with Keep Only This, Keep
/// and Reject.
///
/// Keys (iPad keyboard, Mac): ← → choose a photo, 1–5 stars, P keep, X reject, Esc done.
/// The photo the keys act on is outlined, on a Mac always and elsewhere once a key is
/// used: with only touch there's nothing for it to mean.
struct CompareView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let request: CompareRequest
    var onDone: (() -> Void)? = nil

    /// Photos still in the comparison (rejecting takes one out).
    @State private var ids: [String] = []
    @State private var chosen: String?
    @State private var images: [String: CGImage] = [:]
    /// Shared zoom (1: whole photo) and pan, as a fraction of a pane's size.
    @State private var zoom: CGFloat = 1
    @State private var zoomStart: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panStart: CGSize = .zero
    /// A key has been pressed, so the photo keys act on is shown.
    @State private var keyboardUsed = false
    /// Shown until the shared zoom has been found once.
    @AppStorage("compare.zoomLearned") private var zoomLearned = false
    @State private var hintVisible = true

    static let maxZoom: CGFloat = 6

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geo in
                let (cols, rows) = Self.grid(count: ids.count, in: geo.size)
                let gap: CGFloat = 3
                let w = (geo.size.width - gap * CGFloat(cols - 1)) / CGFloat(max(cols, 1))
                let h = (geo.size.height - gap * CGFloat(rows - 1)) / CGFloat(max(rows, 1))
                VStack(spacing: gap) {
                    ForEach(0..<rows, id: \.self) { r in
                        HStack(spacing: gap) {
                            ForEach(0..<cols, id: \.self) { c in
                                let i = r * cols + c
                                if i < ids.count {
                                    pane(ids[i], size: CGSize(width: w, height: h))
                                } else {
                                    Color.clear.frame(width: w, height: h)
                                }
                            }
                        }
                    }
                }
                .animation(.snappy(duration: 0.25), value: ids)
            }
            .overlay(alignment: .top) { zoomHint }
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { key { move(-1) } }
        .onKeyPress(.rightArrow) { key { move(1) } }
        .onKeyPress("x") { key { if let chosen { reject(chosen) } } }
        .onKeyPress("p") { key { if let chosen { keep(chosen) } } }
        .onKeyPress(.escape) { finish(); return .handled }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let n = press.characters.first?.wholeNumberValue, (0...5).contains(n), let chosen else { return .ignored }
            return key { library.setRating(n, for: [chosen]) }
        }
        .onAppear {
            ids = Array(request.ids.prefix(CompareRequest.maxPhotos))
            chosen = ids.first
        }
        .task(id: ids) { await loadImages() }
        .task {
            // The hint goes after a while either way; it comes back next time until zoom
            // has been used.
            try? await Task.sleep(for: .seconds(6))
            withAnimation(.easeOut(duration: 0.4)) { hintVisible = false }
        }
        .onChange(of: zoom) { _, z in
            if z > 1.01 && !zoomLearned { zoomLearned = true }
        }
    }

    /// Runs a key's action, and from then on outlines the photo keys act on.
    func key(_ action: () -> Void) -> KeyPress.Result {
        keyboardUsed = true
        action()
        return .handled
    }

    /// Whether the photo keys act on is outlined.
    var showsChosen: Bool {
        #if os(macOS)
        true
        #else
        keyboardUsed
        #endif
    }

    // MARK: Parts

    var header: some View {
        HStack {
            Button("Done") { finish() }
            Spacer()
            VStack(spacing: 2) {
                Text(request.title).font(.headline).lineLimit(1)
                Text(zoom > 1.01 ? "Comparing \(ids.count) · \(Formats.number(Float(zoom), digits: 1))×" : "Comparing \(ids.count)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            // Only while zoomed in: at 1× there's nothing for it to do.
            Button {
                withAnimation(.snappy(duration: 0.2)) { zoom = 1; pan = .zero; zoomStart = 1; panStart = .zero }
            } label: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
            .opacity(zoom > 1.01 ? 1 : 0)
            .disabled(zoom <= 1.01)
            .animation(.snappy(duration: 0.2), value: zoom > 1.01)
            .accessibilityLabel("Zoom Out")
            .accessibilityHidden(zoom <= 1.01)
        }
        .padding(.horizontal).padding(.vertical, 10)
    }

    func pane(_ id: String, size: CGSize) -> some View {
        let photo = library.photo(id)
        let isChosen = showsChosen && chosen == id && ids.count > 1
        return ZStack {
            Color(white: 0.06)
            if let image = images[id] {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(zoom)
                    .offset(x: pan.width * size.width, y: pan.height * size.height)
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay { if isChosen { Rectangle().strokeBorder(Theme.accent, lineWidth: 2) } }
        .overlay(alignment: .bottom) { marks(id, photo: photo) }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { location in doubleTap(at: location, size: size) }
        // Alongside the double-tap rather than after it fails, so choosing is instant.
        .simultaneousGesture(TapGesture().onEnded { chosen = id })
        .gesture(magnify)
        .simultaneousGesture(panGesture(size: size))
        .contextMenu {
            Group {
                Button { keepOnly(id) } label: { Label("Keep Only This", systemImage: "checkmark.circle") }
                Button { keep(id) } label: { Label("Keep", systemImage: "checkmark") }
                Button(role: .destructive) { reject(id) } label: { Label("Reject", systemImage: "xmark") }
            }
            .disabled(library.isReadOnly)
        } preview: {
            // Long-press: the photo on its own, as large as the screen allows.
            largePreview(id)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.92)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(photo?.info.filename ?? String(localized: "Photo"))
    }

    /// The photo's stars, and reject / keep, along its bottom edge.
    func marks(_ id: String, photo: PhotoSummary?) -> some View {
        let rejected = photo?.rejected ?? false, rating = photo?.rating ?? 0
        let kept = !rejected && rating > 0
        return HStack(spacing: 8) {
            round("xmark", tint: .red, on: rejected, label: "Reject") { reject(id) }
            Spacer(minLength: 0)
            if rating > 0 && !rejected {
                Text(String(repeating: "★", count: rating)).font(.caption.weight(.semibold))
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            Spacer(minLength: 0)
            round("checkmark", tint: .green, on: kept, label: kept ? "Kept" : "Keep") { keep(id) }
        }
        .padding(8)
        .disabled(library.isReadOnly)
    }

    func round(_ symbol: String, tint: Color, on: Bool, label: LocalizedStringResource, action: @escaping () -> Void) -> some View {
        Button {
            action()
            #if os(iOS)
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            #endif
        } label: {
            Image(systemName: symbol).font(.system(size: 13, weight: .bold))
                .foregroundStyle(on ? tint : .white)
                .frame(width: 32, height: 32)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(tint.opacity(on ? 0.8 : 0), lineWidth: 1.5))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// The whole photo, sized to its own shape, for the long-press preview.
    @ViewBuilder func largePreview(_ id: String) -> some View {
        if let image = images[id] {
            let w = CGFloat(image.width), h = CGFloat(image.height)
            // Fit the screen, leaving room for the menu under it.
            #if os(iOS)
            let box = CGSize(width: UIScreen.main.bounds.width - 24, height: UIScreen.main.bounds.height * 0.62)
            #else
            let box = CGSize(width: 900, height: 700)
            #endif
            let s = min(box.width / w, box.height / h)
            Image(decorative: image, scale: 1).resizable().interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: w * s, height: h * s)
        } else {
            Color(white: 0.06).frame(width: 300, height: 200)
        }
    }

    /// Points out the shared zoom until it's been used.
    @ViewBuilder var zoomHint: some View {
        if !zoomLearned && hintVisible && zoom <= 1.01 && ids.count > 1 {
            Label("Pinch or double-tap to zoom all together", systemImage: "plus.magnifyingglass")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 10)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    // MARK: Zoom, shared by every pane

    var magnify: some Gesture {
        MagnifyGesture()
            .onChanged { g in setZoom(zoomStart * g.magnification) }
            .onEnded { _ in zoomStart = zoom }
    }

    func panGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { g in
                guard zoom > 1.01 else { return }
                setPan(CGSize(width: panStart.width + g.translation.width / size.width,
                              height: panStart.height + g.translation.height / size.height))
            }
            .onEnded { _ in panStart = pan }
    }

    /// Double-tap: to 2.5× at that spot (in every pane), or back to the whole photo.
    func doubleTap(at p: CGPoint, size: CGSize) {
        withAnimation(.snappy(duration: 0.25)) {
            if zoom > 1.01 {
                setZoom(1)
            } else {
                setZoom(2.5)
                // Scaling about the pane's centre takes a point at fraction f to
                // 0.5 + (f − 0.5)·zoom + pan; centre the tapped spot.
                setPan(CGSize(width: -(p.x / size.width - 0.5) * zoom, height: -(p.y / size.height - 0.5) * zoom))
            }
        }
        zoomStart = zoom; panStart = pan
    }

    func setZoom(_ z: CGFloat) {
        zoom = min(max(z, 1), Self.maxZoom)
        setPan(pan)
    }

    /// Keeps the photo covering the pane: at most half of the extra size either way.
    func setPan(_ p: CGSize) {
        let limit = (zoom - 1) / 2
        pan = CGSize(width: min(max(p.width, -limit), limit), height: min(max(p.height, -limit), limit))
    }

    // MARK: Decisions

    func keep(_ id: String) {
        let photo = library.photo(id)
        library.setRating(max(photo?.rating ?? 0, 1), for: [id])
    }

    func reject(_ id: String) {
        guard library.canChange() else { return }
        library.setRejected(true, for: [id])
        remove(id)
    }

    func keepOnly(_ id: String) {
        keep(id)
        let others = ids.filter { $0 != id }
        if !others.isEmpty { library.setRejected(true, for: others) }
        withAnimation(.snappy(duration: 0.25)) { ids = [id] }
        chosen = id
    }

    func remove(_ id: String) {
        guard let i = ids.firstIndex(of: id) else { return }
        withAnimation(.snappy(duration: 0.25)) { _ = ids.remove(at: i) }
        if chosen == id { chosen = ids.isEmpty ? nil : ids[min(i, ids.count - 1)] }
        if ids.isEmpty { finish() }
    }

    func move(_ delta: Int) {
        guard !ids.isEmpty else { return }
        let i = chosen.flatMap(ids.firstIndex(of:)) ?? 0
        chosen = ids[(i + delta + ids.count) % ids.count]
    }

    func finish() {
        library.refresh()
        if let onDone { onDone() } else { dismiss() }
    }

    // MARK: Layout and images

    /// Columns and rows for `count` photos in `size`: the arrangement whose panes are
    /// biggest for a typical 3:2 photo, either way up.
    static func grid(count: Int, in size: CGSize) -> (Int, Int) {
        guard count > 1 else { return (1, 1) }
        var best = (1, count), bestArea: CGFloat = 0
        for cols in 1...count {
            let rows = (count + cols - 1) / cols
            let w = size.width / CGFloat(cols), h = size.height / CGFloat(rows)
            // The photo's area inside the pane, for 3:2 landscape and portrait alike.
            let area = [1.5, 1 / 1.5].map { aspect -> CGFloat in
                let fitW = min(w, h * aspect)
                return fitW * fitW / aspect
            }.reduce(0, +)
            if area > bestArea { bestArea = area; best = (cols, rows) }
        }
        return best
    }

    /// Big enough to zoom into on screen (the proxy when the original isn't here).
    func loadImages() async {
        images = images.filter { ids.contains($0.key) }
        for id in ids where images[id] == nil {
            if let image = await library.preview(for: id, maxEdge: Self.previewEdge) { images[id] = image }
        }
    }

    static var previewEdge: Int {
        #if os(iOS)
        let b = UIScreen.main.bounds
        return Int(max(b.width, b.height) * UIScreen.main.scale)
        #else
        return 3000
        #endif
    }
}
