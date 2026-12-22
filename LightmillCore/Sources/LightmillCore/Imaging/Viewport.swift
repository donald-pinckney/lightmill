import Foundation

/// Where the editor's photo sits on screen: fitted to the view, then zoomed and panned.
/// The Metal preview on iPhone, iPad and Mac draws with it.
///
/// Units are the view's (points), with y down. `pan` is how far the photo's centre is from
/// the view's centre.
///
/// `margin` is space kept around the fitted photo. It belongs to the fit, not to the view:
/// zooming in grows the photo from there over the margin, and once it's bigger than the
/// view it fills all of it.
public struct Viewport: Equatable, Sendable {
    /// 1 shows the whole photo, fitted.
    public var zoom: Double = 1
    public var pan: SIMD2<Double> = .zero
    /// Space on every side of the photo at zoom 1.
    public var margin: Double = 0

    public init(zoom: Double = 1, pan: SIMD2<Double> = .zero, margin: Double = 0) {
        self.zoom = zoom
        self.pan = pan
        self.margin = margin
    }

    /// Back to the whole photo, fitted.
    public mutating func fit() {
        zoom = 1
        pan = .zero
    }

    /// The photo's size on screen at zoom 1.
    public static func fitted(_ image: SIMD2<Double>, in view: SIMD2<Double>, margin: Double = 0) -> SIMD2<Double> {
        guard image.x > 0, image.y > 0 else { return .zero }
        let room = simd_max_zero(view - 2 * margin)
        return image * min(room.x / image.x, room.y / image.y)
    }

    public func displayedSize(_ image: SIMD2<Double>, in view: SIMD2<Double>) -> SIMD2<Double> {
        Self.fitted(image, in: view, margin: margin) * zoom
    }

    /// Zooms by `factor` (within 1…`maxZoom`), keeping the point under `anchor` where it is.
    /// `anchor` is measured from the view's centre.
    public mutating func zoom(by factor: Double, about anchor: SIMD2<Double>, image: SIMD2<Double>,
                              view: SIMD2<Double>, maxZoom: Double) {
        let next = min(max(zoom * factor, 1), maxZoom)
        guard next != zoom, zoom > 0 else { return }
        // The photo point under the anchor is (anchor − pan) / zoom in zoom-1 units; keep
        // it under the anchor at the new zoom.
        pan = anchor - (anchor - pan) * (next / zoom)
        zoom = next
        clamp(image: image, view: view)
    }

    public mutating func pan(by delta: SIMD2<Double>, image: SIMD2<Double>, view: SIMD2<Double>) {
        pan += delta
        clamp(image: image, view: view)
    }

    /// Keeps the photo covering the view where it's bigger than the view, and centred
    /// where it's smaller.
    public mutating func clamp(image: SIMD2<Double>, view: SIMD2<Double>) {
        let limit = simd_max_zero((displayedSize(image, in: view) - view) / 2)
        pan = SIMD2(min(max(pan.x, -limit.x), limit.x), min(max(pan.y, -limit.y), limit.y))
    }

    /// The quad to draw, in normalised device coordinates (y up): the scale of a −1…1
    /// square, then its offset.
    public func quad(image: SIMD2<Double>, view: SIMD2<Double>) -> SIMD4<Float> {
        quad(image: image, view: view, region: .full)
    }

    /// The quad for part of the photo (`region`, as fractions of it, y down): where a
    /// zoomed-in detail render is drawn over the preview.
    public func quad(image: SIMD2<Double>, view: SIMD2<Double>, region: NormalizedRect) -> SIMD4<Float> {
        guard view.x > 0, view.y > 0 else { return .zero }
        let size = displayedSize(image, in: view)
        // The region's centre, relative to the view's centre.
        let centre = pan + (SIMD2(region.x + region.width / 2, region.y + region.height / 2) - 0.5) * size
        return SIMD4(Float(region.width * size.x / view.x), Float(region.height * size.y / view.y),
                     Float(2 * centre.x / view.x), Float(-2 * centre.y / view.y))
    }

    /// The part of the photo inside the view, as fractions of it (y down).
    public func visibleRegion(image: SIMD2<Double>, view: SIMD2<Double>) -> NormalizedRect {
        let size = displayedSize(image, in: view)
        guard size.x > 0, size.y > 0 else { return NormalizedRect(x: 0, y: 0, width: 0, height: 0) }
        // The view's corners, in photo fractions.
        let topLeft = (-view / 2 - pan) / size + 0.5
        let bottomRight = (view / 2 - pan) / size + 0.5
        return NormalizedRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x,
                              height: bottomRight.y - topLeft.y).clamped
    }
}

private func simd_max_zero(_ v: SIMD2<Double>) -> SIMD2<Double> { SIMD2(max(v.x, 0), max(v.y, 0)) }
