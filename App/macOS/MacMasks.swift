import AppKit
import LightmillCore
import SwiftUI

/// The chosen mask on the photo: the pointer on its handles, and drawing a new one. The preview
/// (`MetalPreviewView`) gives it the mouse first, so panning, zooming and holding for the before
/// view work everywhere else. What a drag does is the engine's (`MaskOutline`, `MaskDrag`).
@MainActor @Observable
final class MacMaskTool {
    private let session: EditSession
    private let inspector: InspectorState
    /// Where the preview shows the photo.
    private var viewport = Viewport()
    private var view = SIMD2<Double>.zero
    private var drag: MaskDrag?
    /// The handle under the pointer, and the one being dragged.
    private(set) var handle: MaskHandle?
    @ObservationIgnored private var cursor = NSCursor.arrow

    init(_ session: EditSession, _ inspector: InspectorState) { (self.session, self.inspector) = (session, inspector) }

    private var photo: PhotoOnScreen? { session.pointMap.map { PhotoOnScreen($0, viewport, in: view) } }

    var isDragging: Bool { drag != nil }
    /// The gradient that the next drag draws.
    var drawing: ToolID? { inspector.isCropping ? nil : inspector.drawing }
    /// The mask with its handles showing: the chosen one, or the one being drawn.
    var mask: NodeID? { drag?.mask ?? (drawing == nil ? inspector.mask : nil) }
    /// The one with its red overlay showing.
    var overlay: NodeID? { isDragging || inspector.keepsOverlay ? mask : nil }

    var outline: MaskOutline? {
        guard let mask, let shape = MaskShape(of: mask, in: session.graph), let photo else { return nil }
        return MaskOutline(shape, on: photo)
    }

    /// The preview zoomed, panned or changed its size.
    func place(_ viewport: Viewport, in view: SIMD2<Double>) {
        if self.viewport != viewport { self.viewport = viewport }
        if self.view != view { self.view = view }
    }

    func hover(at point: SIMD2<Double>?) {
        let now = session.canEdit && drawing == nil ? point.flatMap { outline?.handle(at: $0) } : nil
        if now != handle { handle = now }
        let new = point != nil && drawing != nil ? NSCursor.crosshair : now != nil ? .openHand : .arrow
        if new != cursor || new != .arrow { new.set() }
        cursor = new
    }

    /// Whether the press is for a mask: on a handle, or anywhere to draw one.
    func press(at point: SIMD2<Double>) -> Bool {
        guard session.canEdit, let photo else { return false }
        if let drawing {
            drag = MaskDrag(drawing: drawing, at: point, on: photo)
        } else if let mask, let shape = MaskShape(of: mask, in: session.graph), let handle = MaskOutline(shape, on: photo).handle(at: point) {
            self.handle = handle
            drag = MaskDrag(handle, of: mask, shape: shape, at: point, on: photo)
        } else {
            return false
        }
        session.endStep()
        return true
    }

    func drag(to point: SIMD2<Double>) {
        guard var drag, let photo else { return }
        // Undone, deleted on another device, or on to another page, in the middle of it.
        guard drawing != nil || inspector.mask == drag.mask else { self.drag = nil; return }
        let shape = drag.shape(at: point, on: photo)
        self.drag = drag
        if let shape { session.setShape(shape, of: drag.mask) }
    }

    func release() {
        guard let drag else { return }
        self.drag = nil
        session.endStep()
        if drawing != nil, session.graph.nodes[drag.mask] != nil { inspector.drew(drag.mask) }
    }

    /// Escape: takes the drag back. What's left of it does nothing.
    func cancel() {
        drag = nil
        session.cancelStep()
    }
}

// MARK: - On the photo

/// The chosen mask's handles and lines, drawn over the photo; and what to do to draw one.
struct MacMaskHandles: View {
    let masks: MacMaskTool

    var body: some View {
        ZStack(alignment: .top) {
            if let outline = masks.outline {
                Canvas { context, _ in
                    for line in outline.lines { draw(line, context) }
                    for knob in outline.knobs { draw(knob, context) }
                }
                .accessibilityHidden(true)
                ForEach(outline.knobs, id: \.handle) { knob in
                    Color.clear.frame(width: 22, height: 22)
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
        let radius: CGFloat = switch knob.handle { case .start, .end, .center: 6; default: 4.5 }
        let circle = Path(ellipseIn: CGRect(x: knob.point.x - radius, y: knob.point.y - radius, width: radius * 2, height: radius * 2))
        let color = knob.handle == masks.handle ? Theme.accent : .white
        context.stroke(circle, with: .color(.black.opacity(0.45)), lineWidth: 4)
        // Where a linear one ends there's nothing of it.
        if knob.handle == .end { context.fill(circle, with: .color(.black.opacity(0.35))) } else { context.fill(circle, with: .color(color)) }
        context.stroke(circle, with: .color(color), lineWidth: 2)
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
struct MacMaskBar: View {
    let mask: PhotoMask
    @Environment(InspectorState.self) private var state

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: mask.tool.maskSymbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
            Text(mask.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
            if !mask.isEnabled { Text("Off").font(.system(size: 11)).foregroundStyle(Theme.inkSecondary) }
            Spacer(minLength: 4)
            Button { state.toggleOverlay() } label: {
                Image(systemName: state.keepsOverlay ? "eye.fill" : "eye").foregroundStyle(state.keepsOverlay ? Theme.accent : Theme.inkSecondary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .help("Show where the mask is, in red (O)")
            .accessibilityLabel("Mask Overlay")
            .accessibilityAddTraits(state.keepsOverlay ? .isSelected : [])
            Button { state.choose(nil) } label: {
                Image(systemName: "xmark").foregroundStyle(Theme.inkSecondary).frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .help("Back to the whole photo (Esc)")
            .accessibilityLabel("Back to the Whole Photo")
        }
        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
        .padding(.leading, 14).padding(.trailing, 8).frame(height: 32)
        .background(Theme.accent.opacity(0.14))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.accent.opacity(0.4)).frame(height: 1) }
    }
}

/// The Masks page: adding one, and the photo's.
struct MacMasksPage: View {
    let session: EditSession
    @Environment(InspectorState.self) private var state

    var body: some View {
        let masks = session.graph.masks
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                add(.linearGradient, "Linear")
                add(.radialGradient, "Radial")
            }
            .disabled(!session.canEdit)
            .padding(.top, 8)
            if masks.isEmpty {
                note("Adjusts only part of the photo. Choose a gradient, then drag on the photo: a linear one for a sky, a radial one for a face.")
            }
            VStack(spacing: 4) { ForEach(masks) { MacMaskRow(mask: $0, session: session) } }
            if let mask = state.mask {
                if let inverted = session.isInverted(mask) {
                    Toggle("Invert: everything outside of it", isOn: Binding(get: { inverted }, set: { session.setInverted($0, mask) }))
                        .font(.system(size: 12)).toggleStyle(.checkbox).disabled(!session.canEdit)
                }
                note("The other pages have this mask’s tools now.")
            }
        }
    }

    private func note(_ text: LocalizedStringResource) -> some View {
        Text(text).font(.callout).foregroundStyle(Theme.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }

    private func add(_ tool: ToolID, _ title: LocalizedStringKey) -> some View {
        let on = state.drawing == tool
        return Button { state.draw(tool) } label: {
            Label(title, systemImage: tool.maskSymbol).font(.system(size: 12, weight: .semibold))
                .foregroundStyle(on ? Theme.onAccent : Theme.ink)
                .frame(maxWidth: .infinity).frame(height: 30)
                .background(on ? Theme.accent : Theme.raised, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tool == .linearGradient ? "Draw a linear gradient on the photo" : "Draw a radial gradient on the photo")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// One mask in the list: click it for its tools.
struct MacMaskRow: View {
    let mask: PhotoMask
    let session: EditSession
    @Environment(InspectorState.self) private var state
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let chosen = state.mask == mask.id, renaming = state.renaming == mask.id
        HStack(spacing: 8) {
            Image(systemName: mask.tool.maskSymbol).font(.system(size: 12)).foregroundStyle(chosen ? Theme.accent : Theme.inkSecondary)
            if renaming {
                TextField("Name", text: $name).textFieldStyle(.plain).font(.system(size: 12)).focused($focused)
                    .onAppear { name = mask.name; DispatchQueue.main.async { focused = true } }
                    .onSubmit { state.renaming = nil }
                    .onExitCommand { name = mask.name; state.renaming = nil }
                    .onChange(of: focused) { _, on in if !on { state.renaming = nil } }
                    .onDisappear { if name != mask.name { session.rename(mask.id, name) } }
            } else {
                Button { state.choose(mask.id) } label: {
                    Text(mask.name).font(.system(size: 12)).foregroundStyle(Theme.ink).lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
            Group {
                Button { session.setEnabled(!mask.isEnabled, mask: mask.id) } label: {
                    Image(systemName: "power").font(.system(size: 11, weight: .bold)).foregroundStyle(mask.isEnabled ? Theme.accent : Theme.inkTertiary)
                }
                .help(mask.isEnabled ? "Turn \(mask.name) off" : "Turn \(mask.name) on")
                Menu {
                    Button("Rename") { state.renaming = mask.id }
                    Button("Delete", role: .destructive) { session.delete(mask.id) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.inkSecondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            .disabled(!session.canEdit)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 9).frame(height: 28)
        .background(chosen ? Theme.accent.opacity(0.12) : Theme.raised, in: RoundedRectangle(cornerRadius: 5))
        .overlay { if chosen { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent, lineWidth: 1.5) } }
        .opacity(mask.isEnabled ? 1 : 0.6)
    }
}
