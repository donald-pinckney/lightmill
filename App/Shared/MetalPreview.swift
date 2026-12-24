import Metal
import QuartzCore
import LightmillCore
import SwiftUI

/// The editor's photo, drawn straight from the GPU (`PreviewSurface`) into a Metal layer:
/// no image comes back to the CPU, and nothing waits on SwiftUI.
///
/// - Pinch (or trackpad pinch) zooms about the fingers; drag (or scroll) pans when zoomed.
/// - Double-tap (double-click) toggles between fit and 3×.
/// - Touch and hold (click and hold) shows the before view while held.
/// - Zoomed in past the preview's resolution, it asks for the visible part at screen
///   resolution (`onDetail`), which is drawn over the preview: true zoom.
struct MetalPreview {
    let surface: PreviewSurface
    /// Show the before develop instead of the edit.
    let showsBefore: Bool
    let maxZoom: Double
    /// Space around the photo at fit, in points; zoomed in, the photo covers it.
    let margin: Double
    /// Set while the photo is held, for the before view.
    let pressing: Binding<Bool>?
    /// Asks for the visible region at screen resolution, or nil when the preview is enough.
    let onDetail: (EditSession.DetailRequest?) -> Void
    /// Takes the pointer, or fingers, where they're for a mask rather than for panning and zooming.
    var masks: MaskTool? = nil
}

/// Behaviour shared by the iOS and Mac views.
@MainActor
protocol PreviewDrawing: AnyObject {
    var surface: PreviewSurface { get }
    var metalLayer: CAMetalLayer { get }
    var viewport: Viewport { get set }
    var slot: PreviewSurface.Slot { get }
    var maxZoom: Double { get }
    /// The view's size in points.
    var viewSize: SIMD2<Double> { get }
    /// Screen pixels per point.
    var screenScale: Double { get }
    var onDetail: ((EditSession.DetailRequest?) -> Void)? { get }
    /// The last detail request sent, so the same one isn't sent again.
    var sentDetail: EditSession.DetailRequest? { get set }
    func redraw()
}

extension PreviewDrawing {
    func configureLayer() {
        metalLayer.device = surface.device
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        // 8-bit Display P3: the same bytes an export holds.
        metalLayer.pixelFormat = PreviewSurface.format
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
    }

    func draw() {
        surface.draw(slot, in: metalLayer, viewport: viewport, view: viewSize)
    }

    var imageSize: SIMD2<Double>? { surface.imageSize(slot) ?? surface.imageSize(.edited) }

    func zoom(by factor: Double, about point: SIMD2<Double>) {
        guard let image = imageSize else { return }
        viewport.zoom(by: factor, about: point - viewSize / 2, image: image, view: viewSize, maxZoom: maxZoom)
        redraw()
    }

    func pan(by delta: SIMD2<Double>) {
        guard let image = imageSize, viewport.zoom > 1 else { return }
        viewport.pan(by: delta, image: image, view: viewSize)
        redraw()
    }

    /// Fit, or 3× about `point`.
    func toggleZoom(at point: SIMD2<Double>) {
        if viewport.zoom > 1 {
            viewport.fit()
            redraw()
        } else {
            zoom(by: min(3, maxZoom), about: point)
        }
        checkDetail()
    }

    /// Applies the view's settings. Cropping (`maxZoom` 1) shows the photo at fit: any zoom
    /// is dropped.
    func fit(margin: Double, maxZoom: Double) {
        let old = viewport
        viewport.margin = margin
        if maxZoom <= 1 { viewport.fit() }
        if viewport != old { redraw() }
    }

    /// When the photo on screen has more pixels than the preview, asks for the visible
    /// part (with a little around it, for panning) at screen resolution.
    func checkDetail() {
        guard slot == .edited, let image = surface.imageSize(.edited) else { return }
        let onScreen = viewport.displayedSize(image, in: viewSize).x * screenScale
        var request: EditSession.DetailRequest?
        if onScreen > image.x * 1.05 {
            let visible = viewport.visibleRegion(image: image, view: viewSize)
            let padX = visible.width * 0.1, padY = visible.height * 0.1
            let region = NormalizedRect(x: visible.x - padX, y: visible.y - padY,
                                        width: visible.width + 2 * padX, height: visible.height + 2 * padY).clamped
            request = EditSession.DetailRequest(region: region, photoWidthOnScreen: onScreen)
        }
        guard request != sentDetail else { return }
        sentDetail = request
        onDetail?(request)
    }
}

#if os(iOS)
import UIKit
import UIKit.UIGestureRecognizerSubclass

extension MetalPreview: UIViewRepresentable {
    func makeUIView(context: Context) -> MetalPreviewView {
        MetalPreviewView(surface: surface)
    }

    func updateUIView(_ view: MetalPreviewView, context: Context) {
        view.maxZoom = maxZoom
        view.fit(margin: margin, maxZoom: maxZoom)
        view.onDetail = onDetail
        view.masks = masks
        if let pressing { view.onPressing = { pressing.wrappedValue = $0 } } else { view.onPressing = nil }
        view.slot = showsBefore ? .before : .edited
    }
}

final class MetalPreviewView: UIView, PreviewDrawing, UIGestureRecognizerDelegate {
    override class var layerClass: AnyClass { CAMetalLayer.self }

    let surface: PreviewSurface
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    var viewport = Viewport()
    var maxZoom: Double = 8
    var onPressing: ((Bool) -> Void)?
    var onDetail: ((EditSession.DetailRequest?) -> Void)?
    var sentDetail: EditSession.DetailRequest?
    var slot: PreviewSurface.Slot = .edited {
        didSet { if slot != oldValue { redraw() } }
    }
    var viewSize: SIMD2<Double> { SIMD2(Double(bounds.width), Double(bounds.height)) }
    var screenScale: Double { Double(contentScaleFactor) }

    var masks: MaskTool? {
        didSet { masks?.place(viewport, in: viewSize) }
    }

    func redraw() {
        draw()
        masks?.place(viewport, in: viewSize)
    }

    /// Touch and hold, for the before view.
    private let hold = UILongPressGestureRecognizer()

    init(surface: PreviewSurface) {
        self.surface = surface
        super.init(frame: .zero)
        backgroundColor = UIColor(Theme.surround)
        configureLayer()
        surface.onChange { [weak self] in
            self?.redraw()
            self?.checkDetail()
        }

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        hold.addTarget(self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.15
        let masking = MaskTouch(target: self, action: #selector(masked(_:)))
        masking.tool = { [weak self] in self?.masks }
        for g in [masking, pinch, pan, doubleTap, hold] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Photo")
        accessibilityHint = String(localized: "Touch and hold to see it before your edits")
    }

    required init?(coder: NSCoder) { fatalError("MetalPreviewView is created in code") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? traitCollection.displayScale
        contentScaleFactor = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if let image = imageSize { viewport.clamp(image: image, view: viewSize) }
        redraw()
        checkDetail()
    }

    func point(_ g: UIGestureRecognizer) -> SIMD2<Double> {
        let p = g.location(in: self)
        return SIMD2(Double(p.x), Double(p.y))
    }

    @objc func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .changed || g.state == .ended else { return }
        zoom(by: Double(g.scale), about: point(g))
        g.scale = 1
        if g.state == .ended { checkDetail() }
    }

    @objc func panned(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        pan(by: SIMD2(Double(t.x), Double(t.y)))
        g.setTranslation(.zero, in: self)
        if g.state == .ended || g.state == .cancelled { checkDetail() }
    }

    @objc func doubleTapped(_ g: UITapGestureRecognizer) {
        toggleZoom(at: point(g))
    }

    @objc func held(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began: onPressing?(true)
        case .ended, .cancelled, .failed: onPressing?(false)
        default: break
        }
    }

    /// Fingers held on a mask and then moved: no before view, but the mask's drag.
    @objc func masked(_ g: MaskTouch) {
        guard g.state == .began else { return }
        hold.isEnabled = false
        hold.isEnabled = true
    }

    /// Panning only means something when zoomed in; otherwise the drag goes to whatever
    /// contains the photo. A mask's handle that's held isn't for the before view.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === hold, let masks { return !masks.isDragging && masks.outline?.handle(at: point(g)) == nil }
        if g is UIPanGestureRecognizer && !(g is UIPinchGestureRecognizer) { return viewport.zoom > 1 }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // What's a mask's is only the mask's, or the before view's until it moves.
        !(g is MaskTouch || other is MaskTouch) || g === hold || other === hold
    }
}

/// Fingers on the chosen mask: one on a handle, or on the mask to move it, and two to resize and
/// turn it (`MaskTool`). The photo's own pan and pinch wait until this has failed, as it does once
/// fingers move that aren't on the mask.
final class MaskTouch: UIGestureRecognizer {
    var tool: () -> MaskTool? = { nil }
    /// Kept while fingers are down, also if the before view shows meanwhile.
    private var masks: MaskTool?
    private var fingers: [(touch: UITouch, start: SIMD2<Double>)] = []

    private func point(_ touch: UITouch) -> SIMD2<Double> {
        let p = touch.location(in: view)
        return SIMD2(Double(p.x), Double(p.y))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if fingers.isEmpty { masks = tool() }
        guard let masks, masks.mask != nil else { state = .failed; return }
        for touch in touches {
            let point = point(touch)
            if state == .possible {
                if fingers.count == 2 { state = .failed; return }
                fingers.append((touch, point))
            } else if fingers.count == 1, masks.press(at: [self.point(fingers[0].touch), point]) {
                fingers.append((touch, point))
            } else {
                ignore(touch, for: event)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let masks else { return }
        let points = fingers.map { point($0.touch) }, starts = fingers.map(\.start)
        if state == .possible {
            // One that isn't on a handle may be held for the before view: that allows 10 points.
            let slop: Double = fingers.count == 1 && masks.outline?.handle(at: starts[0]) == nil ? 10 : 3
            guard zip(points, starts).contains(where: { hypot($0.x - $1.x, $0.y - $1.y) >= slop }) else { return }
            state = masks.press(at: starts) ? .began : .failed
        } else {
            state = .changed
        }
        if state != .failed { masks.drag(to: points) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end(.ended) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end(.cancelled) }

    /// One of two fingers is enough: what the other does after that isn't meant.
    private func end(_ end: UIGestureRecognizer.State) {
        if state == .possible { state = .failed; return }
        masks?.release()
        state = end
    }

    override func reset() {
        fingers = []
        masks = nil
    }

    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool {
        other is UIPanGestureRecognizer || other is UIPinchGestureRecognizer
    }
}

#elseif os(macOS)
import AppKit

extension MetalPreview: NSViewRepresentable {
    func makeNSView(context: Context) -> MetalPreviewView {
        MetalPreviewView(surface: surface)
    }

    func updateNSView(_ view: MetalPreviewView, context: Context) {
        view.maxZoom = maxZoom
        view.fit(margin: margin, maxZoom: maxZoom)
        view.onDetail = onDetail
        view.masks = masks
        if let pressing { view.onPressing = { pressing.wrappedValue = $0 } } else { view.onPressing = nil }
        view.slot = showsBefore ? .before : .edited
    }
}

final class MetalPreviewView: NSView, PreviewDrawing {
    let surface: PreviewSurface
    let metalLayer = CAMetalLayer()
    var viewport = Viewport()
    var maxZoom: Double = 8
    var onPressing: ((Bool) -> Void)?
    var onDetail: ((EditSession.DetailRequest?) -> Void)?
    var sentDetail: EditSession.DetailRequest?
    var slot: PreviewSurface.Slot = .edited {
        didSet { if slot != oldValue { redraw() } }
    }
    var viewSize: SIMD2<Double> { SIMD2(Double(bounds.width), Double(bounds.height)) }

    var masks: MaskTool? {
        didSet { masks?.place(viewport, in: viewSize) }
    }
    /// Has the drag, when the press was for a mask.
    private var masking: MaskTool?

    func redraw() {
        draw()
        masks?.place(viewport, in: viewSize)
    }

    private var holdTimer: Timer?
    private var holding = false
    private var lastDrag: SIMD2<Double>?

    init(surface: PreviewSurface) {
        self.surface = surface
        super.init(frame: .zero)
        // Layer-hosting: the layer is set before wantsLayer.
        layer = metalLayer
        wantsLayer = true
        metalLayer.backgroundColor = NSColor(Theme.surround).cgColor
        configureLayer()
        surface.onChange { [weak self] in
            self?.redraw()
            self?.checkDetail()
        }
    }

    required init?(coder: NSCoder) { fatalError("MetalPreviewView is created in code") }

    var screenScale: Double { Double(window?.backingScaleFactor ?? 2) }
    private var detailCheck: Task<Void, Never>?

    /// Trackpad gestures arrive as a stream of events; check once they pause.
    func checkDetailSoon() {
        detailCheck?.cancel()
        detailCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.checkDetail()
        }
    }

    /// y down, like the viewport and the iOS view.
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        if let image = imageSize { viewport.clamp(image: image, view: viewSize) }
        redraw()
        checkDetailSoon()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    func point(_ event: NSEvent) -> SIMD2<Double> {
        let p = convert(event.locationInWindow, from: nil)
        return SIMD2(Double(p.x), Double(p.y))
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + Double(event.magnification), about: point(event))
        checkDetailSoon()
    }

    override func scrollWheel(with event: NSEvent) {
        guard viewport.zoom > 1 else { return super.scrollWheel(with: event) }
        pan(by: SIMD2(Double(event.scrollingDeltaX), Double(event.scrollingDeltaY)))
        checkDetailSoon()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) { masks?.hover(at: point(event)) }
    override func mouseExited(with event: NSEvent) { masks?.hover(at: nil) }

    override func mouseDown(with event: NSEvent) {
        if let masks, masks.press(at: [point(event)]) { masking = masks; return }
        if event.clickCount == 2 {
            toggleZoom(at: point(event))
            return
        }
        lastDrag = point(event)
        // Click and hold: the before view, while held.
        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.holding = true
                self?.onPressing?(true)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let masking { masking.drag(to: [point(event)]); return }
        holdTimer?.invalidate()
        let p = point(event)
        if let last = lastDrag { pan(by: p - last) }
        lastDrag = p
    }

    override func mouseUp(with event: NSEvent) {
        if let masking { self.masking = nil; masking.release(); return }
        holdTimer?.invalidate()
        if lastDrag != nil { checkDetailSoon() }
        lastDrag = nil
        if holding {
            holding = false
            onPressing?(false)
        }
    }
}
#endif
