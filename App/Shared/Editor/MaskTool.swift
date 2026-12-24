import LightmillCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Has Develop's pages of tools: the Mac's inspector, or the iPhone's tabs.
@MainActor
protocol PagesHolder: AnyObject {
    var pages: InspectorPages { get set }
}

/// The chosen mask on the photo: the pointer or fingers on its handles, and making a new one. The
/// preview (`MetalPreviewView`) gives it each press first, so panning, zooming and holding for the
/// before view work everywhere else. What a drag does is the engine's (`MaskOutline`, `MaskDrag`).
@MainActor @Observable
final class MaskTool {
    #if os(macOS)
    static let pointer = MaskOutline.Pointer.mouse
    #else
    static let pointer = MaskOutline.Pointer.finger
    #endif

    private let session: EditSession
    private let holder: any PagesHolder
    /// Where the preview shows the photo.
    private var viewport = Viewport()
    private var view = SIMD2<Double>.zero
    private var drag: MaskDrag?
    /// The handle under the mouse, or the one being dragged.
    private(set) var handle: MaskHandle?

    init(_ session: EditSession, _ holder: any PagesHolder) { (self.session, self.holder) = (session, holder) }

    private var pages: InspectorPages { holder.pages }
    private var photo: PhotoOnScreen? { view == .zero ? nil : session.pointMap.map { PhotoOnScreen($0, viewport, in: view) } }

    var isDragging: Bool { drag != nil }
    /// The gradient that the next drag draws.
    var drawing: ToolID? { pages.isCropping ? nil : pages.drawing }
    /// The mask with its handles showing: the chosen one, or the one being drawn.
    var mask: NodeID? { drag?.mask ?? (drawing == nil ? pages.mask : nil) }
    /// The one with its red overlay showing.
    var overlay: NodeID? { isDragging || pages.keepsOverlay ? mask : nil }

    var outline: MaskOutline? {
        guard let mask, let shape = MaskShape(of: mask, in: session.graph), let photo else { return nil }
        return MaskOutline(shape, on: photo, for: Self.pointer)
    }

    /// The preview zoomed, panned or changed its size.
    func place(_ viewport: Viewport, in view: SIMD2<Double>) {
        if self.viewport != viewport { self.viewport = viewport }
        if self.view != view { self.view = view }
    }

    /// Puts a new mask in the middle of what's on screen, and turns the pages to it.
    func add(_ tool: ToolID) {
        guard session.canEdit, let photo else { return }
        let mask = NodeID.random(tool)
        session.endStep()
        session.setShape(MaskShape(placing: tool, on: photo), of: mask)
        session.endStep()
        holder.pages.drew(mask)
    }

    /// Whether the press is for a mask: on one, or anywhere to draw one. A second finger can join
    /// the first.
    func press(at points: [SIMD2<Double>]) -> Bool {
        guard session.canEdit, let photo else { return false }
        if let drawing {
            drag = MaskDrag(drawing: drawing, at: points[0], on: photo)
        } else {
            guard let mask, let shape = MaskShape(of: mask, in: session.graph),
                  let taken = MaskDrag(points, of: mask, shape: shape, on: photo, for: Self.pointer) else { return false }
            drag = taken
            handle = taken.handle
        }
        session.endStep()
        return true
    }

    func drag(to points: [SIMD2<Double>]) {
        guard var drag, let photo else { return }
        // Undone, deleted on another device, or on to another page, in the middle of it.
        guard drawing != nil || pages.mask == drag.mask else { self.drag = nil; return }
        let shape = drag.shape(at: points, on: photo)
        self.drag = drag
        if let shape { session.setShape(shape, of: drag.mask) }
    }

    func release() {
        if Self.pointer == .finger { handle = nil }
        guard let drag else { return }
        self.drag = nil
        session.endStep()
        if drawing != nil, session.graph.nodes[drag.mask] != nil { holder.pages.drew(drag.mask) }
    }

    #if os(macOS)
    @ObservationIgnored private var cursor = NSCursor.arrow

    func hover(at point: SIMD2<Double>?) {
        let now = session.canEdit && drawing == nil ? point.flatMap { outline?.handle(at: $0) } : nil
        if now != handle { handle = now }
        let new = point != nil && drawing != nil ? NSCursor.crosshair : now != nil ? .openHand : .arrow
        if new != cursor || new != .arrow { new.set() }
        cursor = new
    }

    /// Escape: takes the drag back. What's left of it does nothing.
    func cancel() {
        drag = nil
        session.cancelStep()
    }
    #endif
}

// MARK: - On the photo

/// The chosen mask's handles and lines, drawn over the photo; and what to do to draw one.
struct MaskHandles: View {
    let masks: MaskTool
    /// Larger for a finger, and the one that's held has a ring that shows around it.
    private static let isTouch = MaskTool.pointer == .finger

    var body: some View {
        ZStack(alignment: .top) {
            if let outline = masks.outline {
                Canvas { context, _ in
                    for line in outline.lines { draw(line, context) }
                    for knob in outline.knobs { draw(knob, context) }
                }
                .accessibilityHidden(true)
                ForEach(outline.knobs, id: \.handle) { knob in
                    Color.clear.frame(width: Self.isTouch ? 44 : 22, height: Self.isTouch ? 44 : 22)
                        .accessibilityElement()
                        .accessibilityLabel(knob.handle.title)
                        .position(CGPoint(x: knob.point.x, y: knob.point.y))
                }
            }
            if let drawing = masks.drawing, !masks.isDragging {
                Text(drawing == .linearGradient ? "Drag on the photo, from where the mask is strongest to where it ends"
                     : "Drag on the photo, from the middle of the mask to its edge")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
    }

    /// White on a dark edge, to be seen on any photo.
    private func draw(_ line: MaskOutline.Line, _ context: GraphicsContext) {
        let path = Path { $0.addLines(line.points.map { CGPoint(x: $0.x, y: $0.y) }) }
        let dash: [CGFloat] = line.handle == .feather ? [5, 4] : []
        let isHeld = line.handle != nil && line.handle == masks.handle
        context.stroke(path, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: dash))
        context.stroke(path, with: .color(isHeld ? Theme.accent : .white.opacity(line.handle == nil ? 0.6 : 0.95)),
                       style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: dash))
    }

    private func draw(_ knob: MaskOutline.Knob, _ context: GraphicsContext) {
        let radius: CGFloat = switch knob.handle { case .start, .end, .center: Self.isTouch ? 9 : 6; default: Self.isTouch ? 7 : 4.5 }
        func circle(_ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: knob.point.x - radius, y: knob.point.y - radius, width: radius * 2, height: radius * 2))
        }
        let isHeld = knob.handle == masks.handle, color = isHeld ? Theme.accent : .white, dot = circle(radius)
        if isHeld, Self.isTouch { context.stroke(circle(32), with: .color(color), lineWidth: 2) }
        context.stroke(dot, with: .color(.black.opacity(0.45)), lineWidth: 4)
        // Where a linear one ends there's nothing of it.
        if knob.handle == .end { context.fill(dot, with: .color(.black.opacity(0.35))) } else { context.fill(dot, with: .color(color)) }
        context.stroke(dot, with: .color(color), lineWidth: 2)
    }
}

extension MaskHandle {
    /// For VoiceOver.
    var title: LocalizedStringResource {
        switch self {
        case .start: "Where the mask is strongest"
        case .end: "Where the mask ends"
        case .line: "Moves the mask"
        case .center: "Middle of the mask"
        case .edge, .side: "Edge of the mask"
        case .rotation: "Turns the mask"
        case .feather: "Feather of the mask"
        }
    }
}

// MARK: - In the inspector

extension ToolID {
    /// A mask's picture in lists.
    var maskSymbol: String { self == .linearGradient ? "square.tophalf.filled" : "smallcircle.filled.circle" }
}

/// Over the pages while they have a mask's tools: which one, whether its red overlay stays on,
/// and back to the whole photo.
struct MaskBar: View {
    let mask: PhotoMask
    let holder: any PagesHolder
    #if os(macOS)
    private static let font: CGFloat = 12, height: CGFloat = 32, button: CGFloat = 22
    #else
    private static let font: CGFloat = 15, height: CGFloat = 44, button: CGFloat = 44
    #endif

    var body: some View {
        let keepsOverlay = holder.pages.keepsOverlay
        HStack(spacing: 8) {
            Image(systemName: mask.tool.maskSymbol).font(.system(size: Self.font, weight: .semibold)).foregroundStyle(Theme.accent)
            Text(mask.name).font(.system(size: Self.font, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            if !mask.isEnabled { Text("Off").font(.system(size: Self.font - 1)).foregroundStyle(Theme.inkSecondary) }
            Spacer(minLength: 4)
            Button { holder.pages.toggleOverlay() } label: {
                Image(systemName: keepsOverlay ? "eye.fill" : "eye").foregroundStyle(keepsOverlay ? Theme.accent : Theme.inkSecondary)
                    .frame(width: Self.button, height: Self.button).contentShape(Rectangle())
            }
            .help("Show where the mask is, in red (O)")
            .accessibilityLabel("Mask Overlay")
            .accessibilityAddTraits(keepsOverlay ? .isSelected : [])
            Button { holder.pages.choose(nil) } label: {
                Image(systemName: "xmark").foregroundStyle(Theme.inkSecondary).frame(width: Self.button, height: Self.button).contentShape(Rectangle())
            }
            .help("Back to the whole photo (Esc)")
            .accessibilityLabel("Back to the Whole Photo")
        }
        .buttonStyle(.plain).font(.system(size: Self.font, weight: .semibold))
        .padding(.leading, 14).padding(.trailing, 8).frame(height: Self.height)
        .background(Theme.accent.opacity(0.14))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.accent.opacity(0.4)).frame(height: 1) }
    }
}
