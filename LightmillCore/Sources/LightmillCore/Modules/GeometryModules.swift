import Foundation

/// Orientation: flips and 90° rotations. Binary compatible with darktable's `flip` v2.
///
/// Orientation is a set of bits: the flips are applied in input coordinates, then the
/// transpose (swap x/y). -1 means "use the orientation stored in the file".
public struct FlipModule: EditModule {
    public static let operation = "flip"
    public static let version: Int32 = 2
    public static let displayName = localized("Orientation", comment: "A module (editing tool)")

    public static let auto: Int32 = -1
    public static let flipY: Int32 = 1, flipX: Int32 = 2, swapXY: Int32 = 4

    public var orientation: Int32 = FlipModule.auto

    public init() {}
    public init(orientation: Int32) { self.orientation = orientation }

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        orientation = try r.i32()
        try r.finish()
    }

    public func darktableBlob() -> Data { var w = BlobWriter(); w.i32(orientation); return w.data }

    /// Orientation with -1 resolved against the file.
    public func effective(_ context: RenderContext) -> Int32 {
        orientation == Self.auto ? context.fileOrientation : orientation
    }

    /// Rotates 90° clockwise, following darktable's rule for combining with existing bits.
    public func rotatedClockwise(fileOrientation: Int32) -> FlipModule {
        var o = orientation == Self.auto ? fileOrientation : orientation
        o ^= (o & Self.swapXY) != 0 ? Self.flipX : Self.flipY
        o ^= Self.swapXY
        return FlipModule(orientation: o)
    }

    public func rotatedCounterClockwise(fileOrientation: Int32) -> FlipModule {
        var o = orientation == Self.auto ? fileOrientation : orientation
        o ^= (o & Self.swapXY) != 0 ? Self.flipY : Self.flipX
        o ^= Self.swapXY
        return FlipModule(orientation: o)
    }

    public func flippedHorizontally(fileOrientation: Int32) -> FlipModule {
        let o = orientation == Self.auto ? fileOrientation : orientation
        return FlipModule(orientation: o ^ ((o & Self.swapXY) != 0 ? Self.flipY : Self.flipX))
    }

    /// Where the pixels go, or nil when they stay.
    public func move(inputWidth iw: Int, inputHeight ih: Int, context: RenderContext) -> PixelMove? {
        let o = effective(context)
        guard o > 0 else { return nil }
        let swap = (o & Self.swapXY) != 0, fx = (o & Self.flipX) != 0, fy = (o & Self.flipY) != 0
        let sx = fx ? -1 : 1, sy = fy ? -1 : 1
        return PixelMove(width: swap ? ih : iw, height: swap ? iw : ih,
                         origin: (fx ? iw - 1 : 0, fy ? ih - 1 : 0),
                         right: swap ? (0, sy) : (sx, 0), down: swap ? (sx, 0) : (0, sy))
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        let o = effective(context)
        guard o > 0 else { return }
        let swap = (o & Self.swapXY) != 0, fx = (o & Self.flipX) != 0, fy = (o & Self.flipY) != 0
        let iw = image.width, ih = image.height
        let ow = swap ? ih : iw, oh = swap ? iw : ih
        var out = [Float](repeating: 0, count: ow * oh * 4)
        image.pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: oh, minChunk: 16) { rows in
                    for y in rows {
                        for x in 0..<ow {
                            // Output (x, y) → input: undo the transpose, then the flips.
                            var ix = swap ? y : x
                            var iy = swap ? x : y
                            if fx { ix = iw - 1 - ix }
                            if fy { iy = ih - 1 - iy }
                            let p = s + 4 * (iy * iw + ix), q = d + 4 * (y * ow + x)
                            q[0] = p[0]; q[1] = p[1]; q[2] = p[2]; q[3] = p[3]
                        }
                    }
                }
            }
        }
        image = ImageBuffer(width: ow, height: oh, pixels: out)
    }
}

/// Crop. Binary compatible with darktable's `crop` v3, and reads v2. Edges are fractions of the
/// module's input: `left`, `top`, and `right`/`bottom` as positions (not widths).
public struct CropModule: EditModule {
    public static let operation = "crop"
    public static let version: Int32 = 3
    public static let displayName = localized("Crop", comment: "A module (editing tool)")

    public var left: Float = 0
    public var top: Float = 0
    public var right: Float = 1
    public var bottom: Float = 1
    /// Aspect ratio as a fraction; -1/-1 means "free", 0/0 "original image".
    public var ratioNumerator: Int32 = -1
    public var ratioDenominator: Int32 = -1

    public init() {}

    public init(darktable blob: Data, version: Int32) throws {
        guard version == 2 || version == 3 else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        left = try r.f32(); top = try r.f32(); right = try r.f32(); bottom = try r.f32()
        ratioNumerator = try r.i32(); ratioDenominator = try r.i32()
        // v2 ends with an "aligned" flag (round a fixed-ratio crop to exact dimensions on
        // export). darktable now derives that from the ratio, so v3 dropped it; same crop.
        if version == 2 { _ = try r.bool() }
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.f32(left); w.f32(top); w.f32(right); w.f32(bottom); w.i32(ratioNumerator); w.i32(ratioDenominator)
        return w.data
    }

    /// The crop's pixels in an image of this size.
    func bounds(width: Int, height: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let W = Float(width), H = Float(height)
        let x0 = clamp(Int((left * W).rounded()), 0, width - 1)
        let y0 = clamp(Int((top * H).rounded()), 0, height - 1)
        let x1 = clamp(Int((right * W).rounded()), x0 + 1, width)
        let y1 = clamp(Int((bottom * H).rounded()), y0 + 1, height)
        return (x0, y0, x1, y1)
    }

    /// Which pixels are kept, or nil when they all are.
    public func move(inputWidth w: Int, inputHeight h: Int) -> PixelMove? {
        let (x0, y0, x1, y1) = bounds(width: w, height: h)
        guard x0 > 0 || y0 > 0 || x1 < w || y1 < h else { return nil }
        return PixelMove(width: x1 - x0, height: y1 - y0, origin: (x0, y0), right: (1, 0), down: (0, 1))
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        let (x0, y0, x1, y1) = bounds(width: image.width, height: image.height)
        guard x0 > 0 || y0 > 0 || x1 < image.width || y1 < image.height else { return }
        let ow = x1 - x0, oh = y1 - y0
        var out = [Float](repeating: 0, count: ow * oh * 4)
        for y in 0..<oh {
            let src = 4 * ((y0 + y) * image.width + x0)
            out.replaceSubrange((4 * y * ow)..<(4 * (y + 1) * ow), with: image.pixels[src..<(src + 4 * ow)])
        }
        image = ImageBuffer(width: ow, height: oh, pixels: out)
    }
}

public extension FlipModule {
    /// darktable orientation bits for an EXIF / TIFF orientation tag (1–8).
    static func orientation(exif: Int) -> Int32 {
        switch exif {
        case 2: return flipX                       // mirrored horizontally
        case 3: return flipX | flipY               // 180°
        case 4: return flipY                       // mirrored vertically
        case 5: return swapXY                      // transposed
        case 6: return flipY | swapXY              // needs 90° clockwise to display upright
        case 7: return flipX | flipY | swapXY      // transversed
        case 8: return flipX | swapXY              // needs 90° counter-clockwise
        default: return 0
        }
    }
}
