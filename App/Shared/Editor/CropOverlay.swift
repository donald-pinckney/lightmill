import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Cropping on the photo: the crop's frame over the whole (uncropped) photo, the rest
/// dimmed. Drag a corner or an edge to resize, inside to move; with an aspect ratio set,
/// corners keep it. A rule-of-thirds grid shows while dragging. Changes are committed
/// when a drag ends, so the preview isn't re-rendered for every movement.
struct CropOverlay: View {
    /// The photo's size in pixels as shown (uncropped), for fitting it to the view.
    let imageSize: CGSize
    /// The crop as fractions of the photo.
    let crop: CGRect
    /// Width over height, or nil for free.
    let ratio: CGFloat?
    let commit: (CGRect) -> Void

    @State private var live: CGRect?
    @State private var grab: Grab?
    @State private var start: CGRect = .zero

    enum Grab { case move, corner(Int, Int), edgeX(Int), edgeY(Int) }

    static let minFraction: CGFloat = 0.06

    var body: some View {
        GeometryReader { geo in
            let frame = fit(imageSize, in: geo.size)
            let r = live ?? crop
            let box = CGRect(x: frame.minX + r.minX * frame.width, y: frame.minY + r.minY * frame.height,
                             width: r.width * frame.width, height: r.height * frame.height)
            ZStack(alignment: .topLeading) {
                // Dim outside the crop.
                Path { p in
                    p.addRect(frame)
                    p.addRect(box)
                }
                .fill(Color.black.opacity(grab == nil ? 0.62 : 0.45), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                // Thirds while dragging.
                if grab != nil {
                    Path { p in
                        for i in 1...2 {
                            let x = box.minX + box.width * CGFloat(i) / 3, y = box.minY + box.height * CGFloat(i) / 3
                            p.move(to: CGPoint(x: x, y: box.minY)); p.addLine(to: CGPoint(x: x, y: box.maxY))
                            p.move(to: CGPoint(x: box.minX, y: y)); p.addLine(to: CGPoint(x: box.maxX, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.55), lineWidth: 0.75)
                    .allowsHitTesting(false)
                }
                Rectangle().stroke(Color.white.opacity(0.9), lineWidth: 1)
                    .frame(width: box.width, height: box.height).offset(x: box.minX, y: box.minY)
                    .allowsHitTesting(false)
                CropCorners(box: box).allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { g in
                        if grab == nil {
                            grab = hit(g.startLocation, box: box)
                            start = r
                            #if os(iOS)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            #endif
                        }
                        guard let grab else { return }
                        let dx = g.translation.width / frame.width, dy = g.translation.height / frame.height
                        live = drag(grab, dx: dx, dy: dy, aspect: ratio.map { $0 * imageSize.height / imageSize.width })
                    }
                    .onEnded { _ in
                        if let live, live != crop { commit(live) }
                        withAnimation(.snappy(duration: 0.2)) { grab = nil }
                        live = nil
                    }
            )
        }
    }

    func fit(_ size: CGSize, in box: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: box) }
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    /// What a touch at `p` takes hold of: a corner, an edge or the whole crop (generous
    /// targets for fingers).
    func hit(_ p: CGPoint, box: CGRect) -> Grab {
        let reach: CGFloat = 34
        let nearL = abs(p.x - box.minX) < reach, nearR = abs(p.x - box.maxX) < reach
        let nearT = abs(p.y - box.minY) < reach, nearB = abs(p.y - box.maxY) < reach
        let inX = p.x > box.minX - reach && p.x < box.maxX + reach
        let inY = p.y > box.minY - reach && p.y < box.maxY + reach
        if (nearL || nearR) && (nearT || nearB) { return .corner(nearL ? 0 : 1, nearT ? 0 : 1) }
        if (nearL || nearR) && inY { return .edgeX(nearL ? 0 : 1) }
        if (nearT || nearB) && inX { return .edgeY(nearT ? 0 : 1) }
        return .move
    }

    /// The crop after a drag of (dx, dy) (fractions of the photo). `aspect` is width over
    /// height in fractions of the photo.
    func drag(_ grab: Grab, dx: CGFloat, dy: CGFloat, aspect: CGFloat?) -> CGRect {
        var x0 = start.minX, y0 = start.minY, x1 = start.maxX, y1 = start.maxY
        let m = Self.minFraction
        switch grab {
        case .move:
            let ox = min(max(dx, -x0), 1 - x1), oy = min(max(dy, -y0), 1 - y1)
            return start.offsetBy(dx: ox, dy: oy)
        case .edgeX(let side):
            if side == 0 { x0 = min(max(x0 + dx, 0), x1 - m) } else { x1 = max(min(x1 + dx, 1), x0 + m) }
            if let a = aspect {
                // Keep the ratio: grow the height about the middle.
                let h = (x1 - x0) / a, cy = (y0 + y1) / 2
                y0 = cy - h / 2; y1 = cy + h / 2
                return clampAspect(x0, y0, x1, y1, aspect: a, anchorX: side == 0 ? x1 : x0, fromLeft: side == 1)
            }
        case .edgeY(let side):
            if side == 0 { y0 = min(max(y0 + dy, 0), y1 - m) } else { y1 = max(min(y1 + dy, 1), y0 + m) }
            if let a = aspect {
                let w = (y1 - y0) * a, cx = (x0 + x1) / 2
                x0 = cx - w / 2; x1 = cx + w / 2
                return clampAspectVertical(x0, y0, x1, y1, aspect: a, anchorY: side == 0 ? y1 : y0, fromTop: side == 1)
            }
        case .corner(let sx, let sy):
            if sx == 0 { x0 = min(max(x0 + dx, 0), x1 - m) } else { x1 = max(min(x1 + dx, 1), x0 + m) }
            if sy == 0 { y0 = min(max(y0 + dy, 0), y1 - m) } else { y1 = max(min(y1 + dy, 1), y0 + m) }
            if let a = aspect {
                // Size from whichever side moved more, anchored at the opposite corner.
                var w = x1 - x0, h = y1 - y0
                if w / a > h { h = w / a } else { w = h * a }
                let ax = sx == 0 ? x1 : x0, ay = sy == 0 ? y1 : y0
                let maxW = sx == 0 ? ax : 1 - ax, maxH = sy == 0 ? ay : 1 - ay
                let k = min(1, maxW / w, maxH / h)
                w *= k; h *= k
                x0 = sx == 0 ? ax - w : ax; x1 = x0 + w
                y0 = sy == 0 ? ay - h : ay; y1 = y0 + h
            }
        }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    func clampAspect(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, aspect a: CGFloat,
                     anchorX: CGFloat, fromLeft: Bool) -> CGRect {
        var w = x1 - x0, h = y1 - y0
        let cy = (y0 + y1) / 2
        let maxH = 2 * min(cy, 1 - cy)
        if h > maxH { h = maxH; w = h * a }
        let nx0 = fromLeft ? anchorX : anchorX - w
        return CGRect(x: nx0, y: cy - h / 2, width: w, height: h)
    }

    func clampAspectVertical(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, aspect a: CGFloat,
                             anchorY: CGFloat, fromTop: Bool) -> CGRect {
        var w = x1 - x0, h = y1 - y0
        let cx = (x0 + x1) / 2
        let maxW = 2 * min(cx, 1 - cx)
        if w > maxW { w = maxW; h = w / a }
        let ny0 = fromTop ? anchorY : anchorY - h
        return CGRect(x: cx - w / 2, y: ny0, width: w, height: h)
    }
}

/// The crop frame's corner brackets.
struct CropCorners: View {
    let box: CGRect
    var body: some View {
        Path { p in
            let l: CGFloat = min(22, box.width / 3, box.height / 3)
            for (cx, cy, sx, sy) in [(box.minX, box.minY, 1.0, 1.0), (box.maxX, box.minY, -1.0, 1.0),
                                     (box.minX, box.maxY, 1.0, -1.0), (box.maxX, box.maxY, -1.0, -1.0)] {
                p.move(to: CGPoint(x: cx, y: cy + sy * l))
                p.addLine(to: CGPoint(x: cx, y: cy))
                p.addLine(to: CGPoint(x: cx + sx * l, y: cy))
            }
            // Edge midpoints.
            for (x, y, horizontal) in [(box.midX, box.minY, true), (box.midX, box.maxY, true),
                                       (box.minX, box.midY, false), (box.maxX, box.midY, false)] {
                let half = min(12, (horizontal ? box.width : box.height) / 6)
                if horizontal { p.move(to: CGPoint(x: x - half, y: y)); p.addLine(to: CGPoint(x: x + half, y: y)) }
                else { p.move(to: CGPoint(x: x, y: y - half)); p.addLine(to: CGPoint(x: x, y: y + half)) }
            }
        }
        .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        .shadow(color: .black.opacity(0.4), radius: 2)
    }
}
