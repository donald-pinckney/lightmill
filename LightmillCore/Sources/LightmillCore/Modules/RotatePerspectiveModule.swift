import Foundation

/// A 3×3 projective transform of 2D points, row-major. Held as plain values, not an array:
/// an array's reference count, touched by every core for every pixel, made warping several
/// times slower.
public struct Homography: Equatable, Sendable {
    private var x, y, w: SIMD3<Double>
    public var m: [Double] { [x[0], x[1], x[2], y[0], y[1], y[2], w[0], w[1], w[2]] }

    public init(_ m: [Double]) {
        precondition(m.count == 9)
        x = SIMD3(m[0], m[1], m[2]); y = SIMD3(m[3], m[4], m[5]); w = SIMD3(m[6], m[7], m[8])
    }
    public static let identity = Homography([1, 0, 0, 0, 1, 0, 0, 0, 1])

    public static func * (a: Homography, b: Homography) -> Homography {
        var r = [Double](repeating: 0, count: 9)
        let a = a.m, b = b.m
        for i in 0..<3 { for j in 0..<3 { for k in 0..<3 { r[3 * i + j] += a[3 * i + k] * b[3 * k + j] } } }
        return Homography(r)
    }

    public func apply(_ px: Double, _ py: Double) -> (x: Double, y: Double) {
        let d = w[0] * px + w[1] * py + w[2]
        return ((x[0] * px + x[1] * py + x[2]) / d, (y[0] * px + y[1] * py + y[2]) / d)
    }

    public var inverse: Homography {
        let a = m
        let c0 = a[4] * a[8] - a[5] * a[7], c1 = a[5] * a[6] - a[3] * a[8], c2 = a[3] * a[7] - a[4] * a[6]
        let det = a[0] * c0 + a[1] * c1 + a[2] * c2
        let inv = [c0, a[2] * a[7] - a[1] * a[8], a[1] * a[5] - a[2] * a[4],
                   c1, a[0] * a[8] - a[2] * a[6], a[2] * a[3] - a[0] * a[5],
                   c2, a[1] * a[6] - a[0] * a[7], a[0] * a[4] - a[1] * a[3]]
        return Homography(inv.map { $0 / det })
    }

    static func translation(_ x: Double, _ y: Double) -> Homography { Homography([1, 0, x, 0, 1, y, 0, 0, 1]) }
}

/// A module that moves pixels: each output pixel comes from somewhere in its input.
/// Rendering a region maps the region back through it to find the source pixels needed.
public protocol WarpModule: EditModule {
    /// The output size for an input of this size.
    func outputSize(inputWidth: Int, inputHeight: Int) -> (width: Int, height: Int)
    /// Output pixel (index coordinates: pixel centres at whole numbers) → input pixel.
    func inputPoint(x: Double, y: Double, inputWidth: Int, inputHeight: Int) -> (x: Double, y: Double)
}

/// A warp in a chain, as the region renderer keeps it: the module, with whatever it
/// looked up (a lens profile), so a change in either is a different layout.
public enum AnyWarp: Hashable, Sendable {
    case rotatePerspective(RotatePerspectiveModule)
    case lens(LensModule, LensCorrection)

    public func outputSize(inputWidth w: Int, inputHeight h: Int) -> (width: Int, height: Int) {
        switch self {
        case .rotatePerspective(let m): m.outputSize(inputWidth: w, inputHeight: h)
        case .lens(let m, _): m.outputSize(inputWidth: w, inputHeight: h)
        }
    }

    /// Output sample → input sample (each channel's point mapped; gains multiply).
    public func map(inputWidth w: Int, inputHeight h: Int) -> @Sendable (WarpSample) -> WarpSample {
        switch self {
        case .rotatePerspective(let m):
            let H = m.outputToInput(inputWidth: w, inputHeight: h)
            return { s in
                let g = H.apply(s.green.x, s.green.y)
                if s.red.x == s.green.x && s.red.y == s.green.y && s.blue.x == s.green.x && s.blue.y == s.green.y {
                    return WarpSample(red: g, green: g, blue: g, gain: s.gain)
                }
                return WarpSample(red: H.apply(s.red.x, s.red.y), green: g, blue: H.apply(s.blue.x, s.blue.y), gain: s.gain)
            }
        case .lens(let m, let c):
            return m.warp(inputWidth: w, inputHeight: h, correction: c) ?? { $0 }
        }
    }
}

/// Warps that follow one another (Lens Correction, then Rotate & Perspective), run as one:
/// each output pixel is traced back through all of them and the photo sampled once, so
/// the result is as sharp as one resampling allows, and a region render (which traces the
/// same way) matches it.
public struct WarpChain: EditModule {
    /// Stored in edits and sidecars, so it doesn't change (StoredNamesTests). Not a
    /// darktable operation, and deliberately not branded.
    public static let operation = "warps"
    public static let version: Int32 = 1
    public static let displayName = localized("Geometry", comment: "A module (editing tool)")

    public struct Part: Hashable, Sendable {
        public var warp: AnyWarp
        public var instance: ModuleInstanceID
    }
    public var parts: [Part] = []

    public init() {}
    public init(darktable blob: Data, version: Int32) throws {
        throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
    }
    /// Not darktable's (there's no such module); the parts' settings, and the lens profile
    /// each lens part found, so anything that compares blobs sees every change.
    public func darktableBlob() -> Data {
        var d = Data()
        for p in parts {
            switch p.warp {
            case .rotatePerspective(let m): d.append(m.darktableBlob())
            case .lens(let m, let c):
                d.append(m.darktableBlob())
                d.append(Data(String(describing: [c.distortion ?? [], c.tca?.red ?? [], c.tca?.blue ?? [], c.vignetting ?? [],
                                                  [c.calibrationCrop, c.cameraCrop, c.aspectRatio, c.centerX, c.centerY]]).utf8))
            }
        }
        return d
    }

    /// The warp a step does, if it's a warp that does something here.
    static func warp(_ step: PipelineStep) -> AnyWarp? {
        guard step.opacity == nil else { return nil }
        if let m = step.module as? RotatePerspectiveModule, !m.isIdentity { return .rotatePerspective(m) }
        if let m = step.module as? LensModule, let c = m.correction(), m.does != (false, false, false) { return .lens(m, c) }
        return nil
    }

    /// Steps with each run of two or more warps replaced by one chain.
    static func merged(_ steps: [PipelineStep]) -> [PipelineStep] {
        var out: [PipelineStep] = []
        var run: [(PipelineStep, AnyWarp)] = []
        func flush() {
            if run.count > 1 {
                var chain = WarpChain()
                chain.parts = run.map { Part(warp: $0.1, instance: $0.0.instance) }
                out.append(PipelineStep(instance: run[0].0.instance, module: chain, opacity: nil))
            } else {
                out += run.map(\.0)
            }
            run = []
        }
        for step in steps {
            if let w = warp(step) { run.append((step, w)) } else { flush(); out.append(step) }
        }
        flush()
        return out
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        image = image.warped(Self.pixelWarp(parts, inputWidth: image.width, inputHeight: image.height))
    }

    static func pixelWarp(_ parts: [Part], inputWidth: Int, inputHeight: Int) -> PixelWarp {
        var steps: [RegionRender.WarpStep] = []
        var w = inputWidth, h = inputHeight
        for p in parts {
            steps.append(RegionRender.WarpStep(warp: p.warp, inputWidth: w, inputHeight: h, instance: p.instance))
            (w, h) = p.warp.outputSize(inputWidth: w, inputHeight: h)
        }
        return PixelWarp(width: w, height: h, sample: RegionRender.chain(steps))
    }
}

/// Straightening and perspective: rotation, keystone (vertical and horizontal
/// perspective) and shear, then a crop to the part of the result that's all photo.
/// Binary compatible with darktable's `ashift` v5 ("rotate and perspective").
///
/// The geometry is Lightmill's own, measured against darktable 5.6's "generic" lens model
/// (renders of a dot grid): in pixel coordinates centred on the photo,
/// rotate by `rotation` degrees (positive turns the photo counter-clockwise), then the
/// keystone `p → c·p / (1 + v·y/H + h·x/W)` with `c = (1 − (v·Ĥ/H)²)(1 − (h·Ŵ/W)²)` (Ĥ, Ŵ
/// half the photo's height and width), then shear `(x + s·y, y + s·x)`. That matches
/// darktable's renders to a pixel for the settings people use (|v|, |h| ≲ 0.2); beyond, its
/// own (unpublished) model departs and Lightmill's is approximate. The result's canvas is the
/// transformed photo's bounding box, and `cropLeft…cropBottom` (fractions of the canvas, as
/// darktable stores them) choose what's kept.
public struct RotatePerspectiveModule: WarpModule, Hashable {
    public static let operation = "ashift"
    public static let version: Int32 = 5
    public static let displayName = localized("Rotate & Perspective", comment: "A module (editing tool)")

    /// Degrees; positive turns the photo counter-clockwise.
    public var rotation: Float = 0
    /// Keystone: positive widens the top relative to the bottom (fixes verticals that lean in).
    public var lensShiftV: Float = 0
    /// Keystone: positive widens the left relative to the right.
    public var lensShiftH: Float = 0
    public var shear: Float = 0
    /// darktable's "specific" lens model settings, kept for round trips.
    public var focalLength: Float = 28
    public var cropFactor: Float = 1
    public var orthoCorrection: Float = 100
    public var aspect: Float = 1
    /// 0 generic, 1 specific (darktable's lens model).
    public var mode: Int32 = 0
    /// How the crop was chosen: 0 off, 1 largest area, 2 original format.
    public var cropMode: Int32 = 2
    public var cropLeft: Float = 0
    public var cropRight: Float = 1
    public var cropTop: Float = 0
    public var cropBottom: Float = 1
    /// darktable's saved guide lines and quad, kept as they are.
    public var guides = Data(count: Self.guideBytes)

    static let guideBytes = 200 * 4 + 4 + 8 * 4

    public init() {}

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        rotation = try r.f32(); lensShiftV = try r.f32(); lensShiftH = try r.f32(); shear = try r.f32()
        focalLength = try r.f32(); cropFactor = try r.f32(); orthoCorrection = try r.f32(); aspect = try r.f32()
        mode = try r.i32(); cropMode = try r.i32()
        cropLeft = try r.f32(); cropRight = try r.f32(); cropTop = try r.f32(); cropBottom = try r.f32()
        guides = try r.bytes(Self.guideBytes)
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.f32(rotation); w.f32(lensShiftV); w.f32(lensShiftH); w.f32(shear)
        w.f32(focalLength); w.f32(cropFactor); w.f32(orthoCorrection); w.f32(aspect)
        w.i32(mode); w.i32(cropMode)
        w.f32(cropLeft); w.f32(cropRight); w.f32(cropTop); w.f32(cropBottom)
        w.append(guides)
        return w.data
    }

    public var unsupportedFeatures: [String] {
        var notes: [String] = []
        if mode == 1 { notes.append(localized("the specific lens model (rendered with the generic one)", comment: "Part of a note about a darktable edit")) }
        if abs(lensShiftV) > 0.25 || abs(lensShiftH) > 0.25 { notes.append(localized("strong perspective (approximate)", comment: "Part of a note about a darktable edit")) }
        if shear != 0 && (lensShiftV != 0 || lensShiftH != 0) { notes.append(localized("shear with perspective (approximate)", comment: "Part of a note about a darktable edit")) }
        if aspect != 1 { notes.append(localized("aspect adjust", comment: "Part of a note about a darktable edit")) }
        return notes
    }

    public var isIdentity: Bool {
        rotation == 0 && lensShiftV == 0 && lensShiftH == 0 && shear == 0
            && cropLeft == 0 && cropTop == 0 && cropRight == 1 && cropBottom == 1
    }

    // MARK: Geometry

    /// Centred input → centred transformed point (before the canvas's offset).
    func transform(width W: Int, height H: Int) -> Homography {
        let a = Double(rotation) * .pi / 180, c = cos(a), s = sin(a)
        let R = Homography([c, s, 0, -s, c, 0, 0, 0, 1])
        let v = Double(lensShiftV), h = Double(lensShiftH), w = Double(W), hh = Double(H)
        let halfW = (w - 1) / 2, halfH = (hh - 1) / 2
        let scale = (1 - pow(v * halfH / hh, 2)) * (1 - pow(h * halfW / w, 2))
        let P = Homography([scale, 0, 0, 0, scale, 0, h / w, v / hh, 1])
        let k = Double(shear)
        let S = Homography([1, k, 0, k, 1, 0, 0, 0, 1])
        return S * P * R
    }

    /// The transformed photo's bounding box: its top-left in centred coordinates, and its
    /// size in pixels.
    func canvas(width W: Int, height H: Int) -> (x: Double, y: Double, width: Int, height: Int) {
        let t = transform(width: W, height: H)
        let hx = Double(W - 1) / 2, hy = Double(H - 1) / 2
        let corners = [(-hx, -hy), (hx, -hy), (-hx, hy), (hx, hy)].map { t.apply($0.0, $0.1) }
        let x0 = corners.map(\.x).min()!, x1 = corners.map(\.x).max()!
        let y0 = corners.map(\.y).min()!, y1 = corners.map(\.y).max()!
        return (x0, y0, Int((x1 - x0).rounded(.down)) + 1, Int((y1 - y0).rounded(.down)) + 1)
    }

    /// The crop's pixel bounds on the canvas.
    func cropBounds(canvasWidth cw: Int, canvasHeight ch: Int) -> (x0: Int, y0: Int, x1: Int, y1: Int) {
        let x0 = clamp(Int((Double(cropLeft) * Double(cw)).rounded()), 0, cw - 1)
        let y0 = clamp(Int((Double(cropTop) * Double(ch)).rounded()), 0, ch - 1)
        let x1 = clamp(Int((Double(cropRight) * Double(cw)).rounded()), x0 + 1, cw)
        let y1 = clamp(Int((Double(cropBottom) * Double(ch)).rounded()), y0 + 1, ch)
        return (x0, y0, x1, y1)
    }

    public func outputSize(inputWidth: Int, inputHeight: Int) -> (width: Int, height: Int) {
        guard !isIdentity else { return (inputWidth, inputHeight) }
        let cv = canvas(width: inputWidth, height: inputHeight)
        let b = cropBounds(canvasWidth: cv.width, canvasHeight: cv.height)
        return (b.x1 - b.x0, b.y1 - b.y0)
    }

    /// Output pixel → input pixel, as one projective map (index coordinates both sides).
    public func outputToInput(inputWidth W: Int, inputHeight H: Int) -> Homography {
        let cv = canvas(width: W, height: H)
        let b = cropBounds(canvasWidth: cv.width, canvasHeight: cv.height)
        let toCentredOut = Homography.translation(Double(b.x0) + cv.x, Double(b.y0) + cv.y)
        let fromCentredIn = Homography.translation(Double(W - 1) / 2, Double(H - 1) / 2)
        return fromCentredIn * transform(width: W, height: H).inverse * toCentredOut
    }

    public func inputPoint(x: Double, y: Double, inputWidth: Int, inputHeight: Int) -> (x: Double, y: Double) {
        guard !isIdentity else { return (x, y) }
        return outputToInput(inputWidth: inputWidth, inputHeight: inputHeight).apply(x, y)
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        guard !isIdentity else { return }
        let size = outputSize(inputWidth: image.width, inputHeight: image.height)
        let map = outputToInput(inputWidth: image.width, inputHeight: image.height)
        image = image.warped(width: size.width, height: size.height) { x, y in map.apply(x, y) }
    }

    // MARK: As seen on screen

    /// Angle and keystone as seen after Orientation (`FlipModule` bits, resolved), which
    /// runs after this module: a mirror turns the rotation the other way, a quarter turn
    /// swaps vertical and horizontal. `vertical` positive widens the top of what's on
    /// screen, `horizontal` positive the left.
    public func displayed(orientation o: Int32) -> (rotation: Float, vertical: Float, horizontal: Float) {
        let (swap, sx, sy, hand) = Self.axes(o)
        return (rotation * hand, swap ? lensShiftH * sx : lensShiftV * sy, swap ? lensShiftV * sy : lensShiftH * sx)
    }

    /// The change of displayed rotation, in degrees, that makes a line drawn on the
    /// photo as shown, from one point to another `dx`, `dy` pixels away (y down), level,
    /// or upright when it's nearer vertical than horizontal. Positive displayed rotation
    /// turns the photo counter-clockwise, which lowers a line's on-screen angle.
    public static func levelling(dx: Double, dy: Double) -> Float {
        guard dx != 0 || dy != 0 else { return 0 }
        let angle = atan2(dy, dx) * 180 / .pi
        return Float(angle - (angle / 90).rounded() * 90)
    }

    /// Sets angle and keystone as seen on screen (see `displayed`).
    public mutating func setDisplayed(rotation r: Float, vertical v: Float, horizontal h: Float, orientation o: Int32) {
        let (swap, sx, sy, hand) = Self.axes(o)
        rotation = r * hand
        if swap { lensShiftH = v * sx; lensShiftV = h * sy } else { lensShiftV = v * sy; lensShiftH = h * sx }
    }

    /// For orientation bits: whether x and y swap, the x and y flips' signs, and +1 or −1
    /// for whether the orientation mirrors (an odd number of reflections).
    static func axes(_ o: Int32) -> (swap: Bool, sx: Float, sy: Float, hand: Float) {
        let o = max(o, 0)
        let swap = o & FlipModule.swapXY != 0, fx = o & FlipModule.flipX != 0, fy = o & FlipModule.flipY != 0
        let reflections = (swap ? 1 : 0) + (fx ? 1 : 0) + (fy ? 1 : 0)
        return (swap, fx ? -1 : 1, fy ? -1 : 1, reflections % 2 == 0 ? 1 : -1)
    }

    // MARK: Choosing the crop

    /// The largest rectangle of the photo's own proportions, centred, that holds only
    /// photo (no empty corners), as crop fractions of the canvas. What Lightmill stores when
    /// the angle or perspective changes (`cropMode` 2, "original format").
    public func autoCropped(width W: Int, height H: Int) -> RotatePerspectiveModule {
        var m = self
        m.cropMode = 2
        m.cropLeft = 0; m.cropTop = 0; m.cropRight = 1; m.cropBottom = 1
        guard rotation != 0 || lensShiftV != 0 || lensShiftH != 0 || shear != 0 else { return m }
        let t = transform(width: W, height: H)
        let hx = Double(W - 1) / 2, hy = Double(H - 1) / 2
        // The photo's outline after the transform, clockwise.
        let quad = [(-hx, -hy), (hx, -hy), (hx, hy), (-hx, hy)].map { t.apply($0.0, $0.1) }
        let cv = canvas(width: W, height: H)
        // Centre the rectangle where the photo's centre went.
        let centre = t.apply(0, 0)
        func inside(_ px: Double, _ py: Double) -> Bool {
            var sign = 0.0
            for i in 0..<4 {
                let a = quad[i], b = quad[(i + 1) % 4]
                let cross = (b.x - a.x) * (py - a.y) - (b.y - a.y) * (px - a.x)
                if cross == 0 { continue }
                if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
            }
            return true
        }
        func fits(_ k: Double) -> Bool {
            let w = hx * k, h = hy * k
            return [(-w, -h), (w, -h), (w, h), (-w, h)].allSatisfy { inside(centre.x + $0.0, centre.y + $0.1) }
        }
        var lo = 0.0, hi = 2.0
        for _ in 0..<50 { let mid = (lo + hi) / 2; if fits(mid) { lo = mid } else { hi = mid } }
        // A pixel in from the edge, so no output pixel samples past the photo.
        let w = max(hx * lo - 1, 1), h = max(hy * lo - 1, 1)
        m.cropLeft = Float((centre.x - w - cv.x) / Double(cv.width))
        m.cropRight = Float((centre.x + w - cv.x + 1) / Double(cv.width))
        m.cropTop = Float((centre.y - h - cv.y) / Double(cv.height))
        m.cropBottom = Float((centre.y + h - cv.y + 1) / Double(cv.height))
        return m
    }
}

public extension ImageBuffer {
    func warped(_ warp: PixelWarp) -> ImageBuffer { warped(width: warp.width, height: warp.height, sample: warp.sample) }

    /// A new image of `width`×`height` whose pixel (x, y) takes each channel from where
    /// `sample(x, y)` says (index coordinates), times its gain, with Catmull–Rom bicubic
    /// interpolation. Points outside the image are transparent black.
    func warped(width ow: Int, height oh: Int, sample: @Sendable (Double, Double) -> WarpSample) -> ImageBuffer {
        var out = [Float](repeating: 0, count: ow * oh * 4)
        let iw = width, ih = height
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: oh, minChunk: 8) { rows in
                    var tmp = (Float(0), Float(0), Float(0), Float(0))
                    for y in rows {
                        for x in 0..<ow {
                            let p = sample(Double(x), Double(y))
                            let q = d + 4 * (y * ow + x)
                            Self.sampleBicubic(s, iw, ih, p.green.x, p.green.y, into: q)
                            if p.red.x != p.green.x || p.red.y != p.green.y {
                                withUnsafeMutablePointer(to: &tmp) { t in
                                    t.withMemoryRebound(to: Float.self, capacity: 4) { Self.sampleBicubic(s, iw, ih, p.red.x, p.red.y, into: $0) }
                                }
                                q[0] = tmp.0
                            }
                            if p.blue.x != p.green.x || p.blue.y != p.green.y {
                                withUnsafeMutablePointer(to: &tmp) { t in
                                    t.withMemoryRebound(to: Float.self, capacity: 4) { Self.sampleBicubic(s, iw, ih, p.blue.x, p.blue.y, into: $0) }
                                }
                                q[2] = tmp.2
                            }
                            if p.gain != 1 { q[0] *= p.gain; q[1] *= p.gain; q[2] *= p.gain }
                        }
                    }
                }
            }
        }
        return ImageBuffer(width: ow, height: oh, pixels: out)
    }

    /// A new image of `width`×`height` whose pixel (x, y) is this image sampled at
    /// `source(x, y)` (index coordinates), with Catmull–Rom bicubic interpolation.
    /// Points outside the image are transparent black.
    func warped(width ow: Int, height oh: Int, source: @Sendable (Double, Double) -> (x: Double, y: Double)) -> ImageBuffer {
        var out = [Float](repeating: 0, count: ow * oh * 4)
        let iw = width, ih = height
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                Parallel.forChunks(count: oh, minChunk: 8) { rows in
                    for y in rows {
                        for x in 0..<ow {
                            let p = source(Double(x), Double(y))
                            let q = d + 4 * (y * ow + x)
                            Self.sampleBicubic(s, iw, ih, p.x, p.y, into: q)
                        }
                    }
                }
            }
        }
        return ImageBuffer(width: ow, height: oh, pixels: out)
    }

    /// Catmull–Rom weights for a fractional offset.
    @inline(__always)
    static func cubicWeights(_ t: Double) -> (Double, Double, Double, Double) {
        let t2 = t * t, t3 = t2 * t
        return (-0.5 * t3 + t2 - 0.5 * t, 1.5 * t3 - 2.5 * t2 + 1, -1.5 * t3 + 2 * t2 + 0.5 * t, 0.5 * t3 - 0.5 * t2)
    }

    /// How far past the photo's edge pixels still count as inside: half a pixel, and a
    /// little more, so a warp made to end exactly on the edge (a crop, Lens Correction's
    /// zoom) doesn't leave black pixels there by a rounding error, on the CPU or the GPU.
    static var warpEdge: Double { 0.51 }

    /// Samples at (x, y); outside the image (by more than `warpEdge`) gives 0. Edge
    /// pixels repeat for the filter's outer taps, and the result is kept within its four
    /// nearest neighbours' range so bicubic overshoot can't make new extremes.
    @inline(__always)
    static func sampleBicubic(_ s: UnsafePointer<Float>, _ w: Int, _ h: Int, _ x: Double, _ y: Double,
                              into q: UnsafeMutablePointer<Float>) {
        guard x > -warpEdge, y > -warpEdge, x < Double(w - 1) + warpEdge, y < Double(h - 1) + warpEdge else {
            q[0] = 0; q[1] = 0; q[2] = 0; q[3] = 0; return
        }
        let fx = x.rounded(.down), fy = y.rounded(.down)
        let ix = Int(fx), iy = Int(fy)
        let wx = cubicWeights(x - fx), wy = cubicWeights(y - fy)
        let wxs = SIMD4(wx.0, wx.1, wx.2, wx.3), wys = SIMD4(wy.0, wy.1, wy.2, wy.3)
        var acc = SIMD4<Double>(repeating: 0)
        var lo = SIMD4<Float>(repeating: .infinity), hi = SIMD4<Float>(repeating: -.infinity)
        for j in 0..<4 {
            let yy = min(max(iy - 1 + j, 0), h - 1)
            for i in 0..<4 {
                let xx = min(max(ix - 1 + i, 0), w - 1)
                let p = s + 4 * (yy * w + xx)
                let v = SIMD4<Float>(p[0], p[1], p[2], p[3])
                acc += wxs[i] * wys[j] * SIMD4<Double>(v)
                if (i == 1 || i == 2) && (j == 1 || j == 2) {
                    lo = pointwiseMin(lo, v); hi = pointwiseMax(hi, v)
                }
            }
        }
        let r = pointwiseMin(pointwiseMax(SIMD4<Float>(acc), lo), hi)
        q[0] = r[0]; q[1] = r[1]; q[2] = r[2]; q[3] = r[3]
    }
}
