import LightmillCore
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Levelling on the photo, in two steps (as Notes places a scanned page's corners):
/// 1. Drag along the horizon, or any line that should be level or upright, to put a
///    line down. Nothing turns yet.
/// 2. Fine-tune its ends: a drag anywhere moves the nearer end by as much as the finger
///    moves (so the finger needn't cover it), with a magnifier showing the end up close.
///    Apply turns the photo by the line; ✕ clears it to draw again.
struct LevelOverlay: View {
    /// The photo's size in pixels as shown (straightened, uncropped).
    let imageSize: CGSize
    /// The photo as shown, for the magnifier (nil until it's rendered).
    var image: CGImage?
    /// Called with the line's ends as fractions of the photo.
    let commit: (CGPoint, CGPoint) -> Void

    /// The line's ends, as fractions of the photo.
    @State private var ends: [CGPoint] = []
    /// While dragging: which end moves (0 or 1), and where it was when the drag began.
    @State private var moving: Int?
    @State private var grabbedAt: CGPoint = .zero
    @State private var drawing = false

    /// Lines shorter than this (points) are taken as a slip, not a line.
    static let minLength: CGFloat = 30
    static let loupeSize: CGFloat = 116
    static let magnification: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            let frame = fit(imageSize, in: geo.size)
            let points = ends.map { CGPoint(x: frame.minX + $0.x * frame.width, y: frame.minY + $0.y * frame.height) }
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Color.black.opacity(0.25)).frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .allowsHitTesting(false)
                if points.count == 2 {
                    line(points[0], points[1])
                    ForEach(0..<2, id: \.self) { i in
                        Circle().strokeBorder(Color.white, lineWidth: 1.5)
                            .background(Circle().fill(Color.white.opacity(moving == i ? 0.25 : 0.08)))
                            .frame(width: 26, height: 26)
                            .shadow(color: .black.opacity(0.4), radius: 2)
                            .position(points[i])
                            .allowsHitTesting(false)
                    }
                    if let i = moving ?? (drawing ? 1 : nil) {
                        loupe(at: points[i], frame: frame, bounds: geo.size, line: points)
                    } else {
                        actions(points, frame: frame)
                    }
                }
                hint(points.count == 2 && moving == nil && !drawing
                     ? "Drag near an end to place it exactly" : "Drag along a line that should be level or upright")
                    .frame(width: geo.size.width)
                    .offset(y: max(frame.minY + 12, 8))
                    .opacity(moving != nil || drawing ? 0 : 1)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .local)
                    .onChanged { g in changed(g, frame: frame, points: points) }
                    .onEnded { _ in ended(frame: frame) }
            )
            .animation(.snappy(duration: 0.15), value: moving)
        }
    }

    // MARK: Gestures

    func changed(_ g: DragGesture.Value, frame: CGRect, points: [CGPoint]) {
        if moving == nil && !drawing {
            if points.count == 2 {
                // The end nearer to where the finger went down; it moves with the finger.
                let i = hypot(points[0].x - g.startLocation.x, points[0].y - g.startLocation.y)
                    <= hypot(points[1].x - g.startLocation.x, points[1].y - g.startLocation.y) ? 0 : 1
                moving = i
                grabbedAt = points[i]
            } else {
                drawing = true
                let a = fraction(clamp(g.startLocation, to: frame), in: frame)
                ends = [a, a]
            }
            haptic(.light)
        }
        if let i = moving {
            let p = clamp(CGPoint(x: grabbedAt.x + g.translation.width, y: grabbedAt.y + g.translation.height), to: frame)
            ends[i] = fraction(p, in: frame)
        } else if drawing {
            ends[1] = fraction(clamp(g.location, to: frame), in: frame)
        }
    }

    func ended(frame: CGRect) {
        if drawing {
            drawing = false
            let a = point(ends[0], in: frame), b = point(ends[1], in: frame)
            if hypot(b.x - a.x, b.y - a.y) < Self.minLength { ends = [] }
        }
        moving = nil
    }

    // MARK: Pieces

    func line(_ a: CGPoint, _ b: CGPoint) -> some View {
        ZStack {
            Path { p in p.move(to: a); p.addLine(to: b) }.stroke(Color.black.opacity(0.5), lineWidth: 3)
            Path { p in p.move(to: a); p.addLine(to: b) }.stroke(Theme.accent, lineWidth: 1.5)
        }
        .allowsHitTesting(false)
    }

    /// Apply and clear, beside the line's middle, on the side with more room.
    func actions(_ p: [CGPoint], frame: CGRect) -> some View {
        let turn = RotatePerspectiveModule.levelling(dx: Double(p[1].x - p[0].x), dy: Double(p[1].y - p[0].y))
        let mid = CGPoint(x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2)
        let len = max(hypot(p[1].x - p[0].x, p[1].y - p[0].y), 1)
        var normal = CGPoint(x: -(p[1].y - p[0].y) / len, y: (p[1].x - p[0].x) / len)
        // Towards the frame's centre, where there's room.
        if (frame.midX - mid.x) * normal.x + (frame.midY - mid.y) * normal.y < 0 { normal = CGPoint(x: -normal.x, y: -normal.y) }
        let room = frame.width > 160 && frame.height > 60 ? frame.insetBy(dx: 70, dy: 24) : frame
        let at = clamp(CGPoint(x: mid.x + normal.x * 44, y: mid.y + normal.y * 44), to: room)
        return HStack(spacing: 8) {
            Button { ends = [] } label: {
                Image(systemName: "xmark").font(.footnote.weight(.bold))
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .accessibilityLabel("Clear the line")
            Button {
                let a = ends[0], b = ends[1]
                ends = []
                haptic(.medium)
                commit(a, b)
            } label: {
                Text("Apply \(Formats.degrees(turn, digits: 1))")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 14).frame(height: 34)
                    .background(Theme.accent, in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .fixedSize()
        .position(at)
    }

    /// The photo around `p`, magnified, in a circle above it (below near the top), with
    /// the line and a cross at the end being placed.
    func loupe(at p: CGPoint, frame: CGRect, bounds: CGSize, line: [CGPoint]) -> some View {
        let size = Self.loupeSize, m = Self.magnification
        let above = p.y - size / 2 - 40 > 0
        let centre = CGPoint(x: min(max(p.x, size / 2 + 4), bounds.width - size / 2 - 4),
                             y: above ? p.y - size / 2 - 34 : p.y + size / 2 + 34)
        // Places a point of the view so that p lands on the loupe's centre.
        func local(_ q: CGPoint) -> CGPoint { CGPoint(x: size / 2 + (q.x - p.x) * m, y: size / 2 + (q.y - p.y) * m) }
        // A fixed-size black disc; the magnified photo and the marks are overlays, so their
        // size doesn't change the loupe's.
        return Color.black
            .overlay(alignment: .topLeading) {
                if let image {
                    let o = local(CGPoint(x: frame.minX, y: frame.minY))
                    Image(decorative: image, scale: 1).resizable().interpolation(.high)
                        .frame(width: frame.width * m, height: frame.height * m)
                        .offset(x: o.x, y: o.y)
                }
            }
            .overlay {
                Canvas { ctx, _ in
                    var l = Path(); l.move(to: local(line[0])); l.addLine(to: local(line[1]))
                    ctx.stroke(l, with: .color(Theme.accent), lineWidth: 1.5)
                    var cross = Path()
                    cross.move(to: CGPoint(x: size / 2 - 9, y: size / 2)); cross.addLine(to: CGPoint(x: size / 2 + 9, y: size / 2))
                    cross.move(to: CGPoint(x: size / 2, y: size / 2 - 9)); cross.addLine(to: CGPoint(x: size / 2, y: size / 2 + 9))
                    ctx.stroke(cross, with: .color(.white), lineWidth: 1)
                }
            }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
        .shadow(color: .black.opacity(0.45), radius: 6)
        .position(centre)
        .allowsHitTesting(false)
        .transition(.scale(scale: 0.6).combined(with: .opacity))
    }

    func hint(_ text: LocalizedStringResource) -> some View {
        Label(text, systemImage: "ruler")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .allowsHitTesting(false)
    }

    // MARK: Geometry

    func fraction(_ p: CGPoint, in r: CGRect) -> CGPoint {
        CGPoint(x: (p.x - r.minX) / max(r.width, 1), y: (p.y - r.minY) / max(r.height, 1))
    }

    func point(_ f: CGPoint, in r: CGRect) -> CGPoint {
        CGPoint(x: r.minX + f.x * r.width, y: r.minY + f.y * r.height)
    }

    func clamp(_ p: CGPoint, to r: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, r.minX), r.maxX), y: min(max(p.y, r.minY), r.maxY))
    }

    func fit(_ size: CGSize, in box: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return CGRect(origin: .zero, size: box) }
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    enum Haptic { case light, medium }

    func haptic(_ style: Haptic) {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: style == .medium ? .medium : .light).impactOccurred()
        #endif
    }
}
