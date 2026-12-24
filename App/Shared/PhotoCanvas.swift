import LightmillCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Pinch to zoom, drag to pan, double-tap to toggle fit / 100 %.
struct ZoomableImage: View {
    let image: CGImage
    var maxScale: CGFloat = 8
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .scaleEffect(scale)
            .offset(offset)
            .gesture(MagnifyGesture()
                .onChanged { scale = min(max(lastScale * $0.magnification, 1), maxScale) }
                .onEnded { _ in lastScale = scale; if scale == 1 { offset = .zero; lastOffset = .zero } })
            .simultaneousGesture(DragGesture()
                .onChanged { g in
                    guard scale > 1 else { return }
                    offset = CGSize(width: lastOffset.width + g.translation.width, height: lastOffset.height + g.translation.height)
                }
                .onEnded { _ in lastOffset = offset })
            .onTapGesture(count: 2) {
                withAnimation(.snappy) {
                    if scale > 1 { scale = 1; offset = .zero } else { scale = min(3, maxScale) }
                    lastScale = scale; lastOffset = offset
                }
            }
    }
}

/// Tells the user, briefly, when the result differs from darktable's.
struct NotesBanner: View {
    let notes: [RenderNote]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { withAnimation { expanded.toggle() } } label: {
                Label(summary, systemImage: "info.circle").font(.caption)
            }
            if expanded {
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                    Text("• \(note.description)").font(.caption2)
                }
            }
        }
        .padding(8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    var summary: String {
        let missing = notes.filter { $0.kind == .moduleMissing || $0.kind == .unreadable }.count
        if missing > 0 { return String(localized: "\(missing) darktable modules not applied") }
        return String(localized: "Some settings shown approximately")
    }
}

/// The photo area of the editor: the preview, the before view while held, and notes.
///
/// On a Metal device the preview is drawn straight from the GPU (`MetalPreview`);
/// otherwise rendered images are shown.
struct PhotoCanvas: View {
    let session: EditSession
    var showingOriginal: Bool
    /// Set while the photo is touched and held (clicked and held), for the before view.
    var pressing: Binding<Bool>? = nil
    #if os(macOS)
    /// The chosen mask's handles, and drawing one.
    var masks: MacMaskTool? = nil
    #endif

    /// A proxy can't show fine detail, so don't pretend: zoom stops at 2×. Cropping is at
    /// fit.
    var maxZoom: Double { session.cropEditing ? 1 : session.proxyOf == nil ? 8 : 2 }

    /// Space around the photo while cropping, so the crop's handles are in reach.
    static let cropMargin: CGFloat = 26
    /// Space around the photo at fit. On the Mac it's the crop's, so going in and out of
    /// cropping doesn't move the photo; an iPhone's screen is too small to give any up.
    #if os(macOS)
    static let margin = cropMargin
    #else
    static let margin: CGFloat = 0
    #endif

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.surround
            if let unavailable = session.unavailable {
                ContentUnavailableView {
                    Label("Original not on this device", systemImage: "externaldrive.badge.questionmark")
                } description: {
                    Text("\(unavailable). Its preview hasn't synced yet; edits you make elsewhere still sync here.")
                }
                .foregroundStyle(.white)
            } else if session.hasPreview || session.preview != nil {
                // The photo with its margin, and what's drawn on it lined up with it.
                ZStack {
                    if let surface = session.surface, session.hasPreview {
                        #if os(macOS)
                        MetalPreview(surface: surface, showsBefore: showingOriginal && session.hasOriginal,
                                     maxZoom: maxZoom, margin: Self.margin, pressing: pressing,
                                     onDetail: { session.requestDetail($0) }, masks: showingOriginal ? nil : masks)
                        if let masks, !showingOriginal { MacMaskHandles(masks: masks) }
                        #else
                        MetalPreview(surface: surface, showsBefore: showingOriginal && session.hasOriginal,
                                     maxZoom: maxZoom, margin: Self.margin, pressing: pressing,
                                     onDetail: { session.requestDetail($0) })
                        #endif
                    } else if let image = showingOriginal ? session.original : session.preview {
                        ZoomableImage(image: image, maxScale: CGFloat(maxZoom))
                            .padding(Self.margin)
                            .onLongPressGesture(minimumDuration: 0.15, perform: {}, onPressingChanged: { held in
                                if let pressing { pressing.wrappedValue = held }
                            })
                    }
                    if session.cropEditing, let size = session.shownSize {
                        Group {
                            if session.levelling {
                                LevelOverlay(imageSize: size, image: session.levelImage) { session.level(from: $0, to: $1) }
                                    .transition(.opacity)
                            } else {
                                CropOverlay(imageSize: size, crop: session.cropRect,
                                            ratio: session.cropAspect.ratio(imageAspect: size.width / max(size.height, 1))) {
                                    // Each time it's dragged is a step.
                                    session.endStep()
                                    session.setCrop($0)
                                    session.endStep()
                                }
                                    .transition(.opacity)
                            }
                        }
                        .padding(Self.margin)
                    }
                }
                .padding(session.cropEditing ? Self.cropMargin - Self.margin : 0)
                .animation(.snappy(duration: 0.25), value: session.cropEditing)
                .animation(.easeInOut(duration: 0.15), value: session.levelling)
            } else if session.isLoading {
                ProgressView().tint(.white)
            }
            VStack(spacing: 8) {
                if let where_ = session.proxyOf {
                    Label("Proxy · 512 px — original \(where_.prefix(1).lowercased() + where_.dropFirst())", systemImage: "photo.badge.exclamationmark")
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .help("Edits made here apply to the original. Export runs on a device that has it.")
                }
                if session.graph.isNewer {
                    Label("Edited with a newer version of Lightmill, which you need to change it. It may look different here.", systemImage: "lock.fill")
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if let problem = session.knownProblem, !session.cropEditing {
                    // The whole line opens the issue that tracks the problem.
                    let line = HStack(spacing: 6) {
                        Label(problem.note, systemImage: "exclamationmark.circle")
                        if problem.issueURL != nil { Image(systemName: "arrow.up.right").imageScale(.small) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    if let url = problem.issueURL, let issue = problem.issue {
                        Link(destination: url) { line }
                            .buttonStyle(.plain)
                            .help("Issue #\(issue) on GitHub")
                            #if os(macOS)
                            .onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
                            #endif
                    } else {
                        line
                    }
                }
                if session.cropEditing {
                    EmptyView()
                } else if showingOriginal {
                    Text("Before").font(.caption.bold()).padding(6).background(.ultraThinMaterial, in: Capsule())
                } else if !session.notes.isEmpty {
                    NotesBanner(notes: session.notes)
                }
            }
            .padding()
        }
    }
}
