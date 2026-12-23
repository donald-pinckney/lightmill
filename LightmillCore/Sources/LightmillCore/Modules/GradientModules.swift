import Foundation

/// A mask that's a gradient drawn on the photo as decoded: before lens correction,
/// straightening, orientation and crop, so that all of those leave it on the same part of the
/// scene. It takes nothing from the photo but its size.
///
/// Points are fractions of the photo's width and height, from its top left corner. They can be
/// outside of it.
public protocol GradientMask: Tool {
    /// The gradient in a buffer of this size, which holds this part of the photo.
    func gradient(width: Int, height: Int, part: NormalizedRect) -> Gradient
}

public extension GradientMask {
    func process(_ image: inout ImageBuffer, context: RenderContext) {
        image = DrawnMask(gradient: gradient(width: image.width, height: image.height, part: context.photoPart), width: image.width, height: image.height).image()
    }
}

/// A gradient worked out for one buffer. A pixel's place in it is `origin + x · right + y · down`,
/// and how far out it is, the first of the two (linear) or their distance from 0 (radial). The
/// mask is 0 from 1 on, and rises to 1 over `softness` before that.
public struct Gradient: Sendable {
    package var origin = SIMD2<Float>(1, 0), right = SIMD2<Float>(), down = SIMD2<Float>()
    package var softness: Float = 1
    package var isRadial = false
    /// 0 becomes 1, and the reverse.
    package var isInverted = false
    /// How much of the mask there is.
    package var opacity: Float = 1

    /// - Parameter place: a pixel's place, by its indices.
    fileprivate init(isRadial: Bool, isInverted: Bool = false, softness: Double, place: (Double, Double) -> (Double, Double)) {
        /// Numbers so large that they're all as far out, squared too.
        func float(_ v: (Double, Double)) -> SIMD2<Float> { SIMD2(Float(clamp(v.0, -1e12, 1e12)), Float(clamp(v.1, -1e12, 1e12))) }
        let o = place(0, 0), r = place(1, 0), d = place(0, 1)
        (origin, right, down) = (float(o), float((r.0 - o.0, r.1 - o.1)), float((d.0 - o.0, d.1 - o.1)))
        // At least what a Float can tell apart from 0 when it's taken off 1.
        self.softness = Float(clamp(softness, 1e-6, 1))
        (self.isRadial, self.isInverted) = (isRadial, isInverted)
    }

    /// Nothing is in it.
    fileprivate init(isInverted: Bool = false) { self.isInverted = isInverted }

    @inline(__always) package func value(_ x: Float, _ y: Float) -> Float {
        let place = origin + right * x + down * y
        let distance = isRadial ? (place.x * place.x + place.y * place.y).squareRoot() : place.x
        // In this order, 0 for what isn't a number: a warp may send a pixel anywhere.
        let t = min(1, max(0, (1 - distance) / softness)), value = t * t * (3 - 2 * t)
        return (isInverted ? 1 - value : value) * opacity
    }

    /// The same gradient for a buffer that's turned, flipped or cropped from this one: `input` says
    /// where a pixel comes from.
    func moved(_ input: (Double, Double) -> (x: Double, y: Double)) -> Gradient {
        func place(_ dx: Double, _ dy: Double) -> SIMD2<Float> { right * Float(dx) + down * Float(dy) }
        let o = input(0, 0), r = input(1, 0), d = input(0, 1)
        var moved = self
        (moved.origin, moved.right, moved.down) = (origin + place(o.x, o.y), place(r.x - o.x, r.y - o.y), place(d.x - o.x, d.y - o.y))
        return moved
    }
}

/// A gradient mask for one picture. It's worked out for each of the picture's pixels, from where on
/// the photo that comes from, and not made on the photo and then moved: that would take twice as
/// long, and be less exact. It goes on outside of the photo.
package struct DrawnMask: Sendable {
    /// On the picture itself; on the photo if there's a warp.
    package var gradient: Gradient
    package var width, height: Int
    /// From the picture to the photo, if that's more than a crop or a turn.
    package var warp: PixelWarp?

    /// The first of each pixel's four numbers is the mask.
    package func image() -> ImageBuffer {
        var image = ImageBuffer(width: width, height: height)
        image.pixels.withUnsafeMutableBufferPointer { px in
            let px = px.baseAddress!
            Parallel.forChunks(count: height, minChunk: 8) { rows in
                for y in rows {
                    for x in 0..<width {
                        let p = warp?.sample(Double(x), Double(y)).green ?? (x: Double(x), y: Double(y))
                        px[4 * (y * width + x)] = gradient.value(Float(p.x), Float(p.y))
                    }
                }
            }
        }
        return image
    }
}

/// A buffer that holds a part of a photo: its scale in pixels, and where in it a point of the
/// photo is.
private struct Placement {
    /// The whole photo's size in the buffer's pixels.
    let width, height: Double
    private let part: NormalizedRect

    init(width: Int, height: Int, part: NormalizedRect) {
        (self.width, self.height, self.part) = (Double(width) / part.width, Double(height) / part.height, part)
    }

    /// By indices, which are whole at the pixels' centers.
    func pixel(_ point: SIMD2<Float>) -> (x: Double, y: Double) {
        ((Double(point.x) - part.x) * width - 0.5, (Double(point.y) - part.y) * height - 0.5)
    }
}

/// A mask that fades along a line, such as from the sky down: 1 at `start` and beyond it, 0 at
/// `end` and beyond it. With both in one place it's 0 everywhere.
public struct LinearGradientModule: Tool, GradientMask {
    public static let displayName = localized("Linear Gradient", comment: "A module (editing tool)")

    public var start = SIMD2<Float>(0.5, 0)
    public var end = SIMD2<Float>(0.5, 0.5)

    public init() {}

    public static let tool = ToolID.linearGradient
    public static let format: [ToolSetting<Self>] = [
        .number("start.x", \.start.x),
        .number("start.y", \.start.y),
        .number("end.x", \.end.x),
        .number("end.y", \.end.y),
    ]

    public func gradient(width: Int, height: Int, part: NormalizedRect) -> Gradient {
        let photo = Placement(width: width, height: height, part: part), start = photo.pixel(start), end = photo.pixel(end)
        let dx = end.x - start.x, dy = end.y - start.y, distance = hypot(dx, dy)
        guard distance > 0, distance.isFinite else { return Gradient() }
        // Never steeper than a pixel, so that it isn't jagged.
        let length = max(distance, 1), ux = dx / distance / length, uy = dy / distance / length
        return Gradient(isRadial: false, softness: 1) { x, y in ((x - start.x) * ux + (y - start.y) * uy, 0) }
    }
}

/// A mask that's an ellipse: 1 inside, 0 outside, and soft at its edge.
public struct RadialGradientModule: Tool, GradientMask {
    public static let displayName = localized("Radial Gradient", comment: "A module (editing tool)")

    public var center = SIMD2<Float>(0.5, 0.5)
    /// Along the ellipse's own two axes, in fractions of the photo's long edge, so that two equal
    /// ones make a circle on any photo. With one of them 0 there's no inside.
    public var radius = SIMD2<Float>(0.25, 0.25)
    /// Degrees that the ellipse is turned; positive is counter-clockwise, as in Rotate &
    /// Perspective.
    public var rotation: Float = 0
    /// How much of the radius is the soft edge, 0…1. It ends at the radius.
    public var feather: Float = 0.5
    /// 1 outside and 0 inside.
    public var isInverted = false

    public init() {}

    public static let tool = ToolID.radialGradient
    public static let format: [ToolSetting<Self>] = [
        .number("center.x", \.center.x),
        .number("center.y", \.center.y),
        .number("radius.x", \.radius.x),
        .number("radius.y", \.radius.y),
        .number("rotation", \.rotation),
        .number("feather", \.feather),
        .flag("inverted", \.isInverted),
    ]

    public func gradient(width: Int, height: Int, part: NormalizedRect) -> Gradient {
        let photo = Placement(width: width, height: height, part: part), center = photo.pixel(center), long = max(photo.width, photo.height)
        let a = Double(radius.x) * long, b = Double(radius.y) * long, angle = Double(rotation) * .pi / 180
        guard a > 0, b > 0, [a, b, center.x, center.y, angle].allSatisfy(\.isFinite) else { return Gradient(isInverted: isInverted) }
        // Far under a pixel, all sizes are the same.
        let rx = max(a, 1e-3), ry = max(b, 1e-3), c = cos(angle), s = sin(angle)
        // The edge is never steeper than a pixel, so that it isn't jagged.
        return Gradient(isRadial: true, isInverted: isInverted, softness: max(Double(feather.isFinite ? feather : 0), 1 / min(rx, ry))) { x, y in
            let dx = x - center.x, dy = y - center.y
            return ((dx * c - dy * s) / rx, (dx * s + dy * c) / ry)
        }
    }
}
