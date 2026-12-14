import Foundation

/// Local contrast: brings out detail and texture without halos around strong edges.
/// Binary compatible with darktable's `bilat` v3 (its "local contrast" module).
///
/// A local Laplacian filter (Paris, Hasinoff & Kautz 2011), computed the fast way (Aubry,
/// Paris, Hasinoff, Kautz & Durand 2014), on lightness (CIE L*, from the pixel's
/// luminance):
///
/// 1. For a set of reference lightnesses g, the image is remapped so differences from g
///    smaller than about `sigma` are amplified by 1 + `detailGain` × detail, and larger
///    ones (edges) pass unchanged; that's what keeps halos away.
/// 2. Each output pyramid coefficient comes from the Laplacian pyramid of the remapping
///    whose g is closest to the input's local lightness there (interpolated between the
///    two nearest), and the coarsest level is the input's own.
/// 3. The new lightness scales the pixel's RGB (hue and saturation kept).
///
/// The pyramid's coarsest level is a fixed fraction of the photo's long edge, so a proxy
/// and the full photo get the same look (the full photo just has finer levels too).
///
/// Only darktable's default mode (local Laplacian) is rendered; its highlights, shadows
/// and midtone range at their defaults (all 213 of the user's local contrast edits but
/// one), and the detail amount at any setting.
public struct LocalContrastModule: EditModule {
    public static let operation = "bilat"
    public static let version: Int32 = 3
    public static let displayName = localized("Local Contrast", comment: "A module (editing tool)")

    /// 0 bilateral grid, 1 local Laplacian (darktable's default).
    public var mode: Int32 = 1
    /// Highlights (local Laplacian mode); darktable stores it in `sigma_r`.
    public var highlights: Float = 0.5
    /// Shadows (local Laplacian mode); darktable stores it in `sigma_s`.
    public var shadows: Float = 0.5
    /// Extra local contrast: 0.25 shows as 125% in darktable.
    public var detail: Float = 0.25
    /// Midtone range.
    public var midtoneRange: Float = 0.5

    public init() {}

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        mode = try r.i32(); highlights = try r.f32(); shadows = try r.f32(); detail = try r.f32(); midtoneRange = try r.f32()
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.i32(mode); w.f32(highlights); w.f32(shadows); w.f32(detail); w.f32(midtoneRange)
        return w.data
    }

    public var unsupportedFeatures: [String] {
        var out: [String] = []
        if mode != 1 { out.append(localized("bilateral grid mode (rendered as local Laplacian)", comment: "Part of a note about a darktable edit")) }
        if abs(highlights - 0.5) > 0.005 || abs(shadows - 0.5) > 0.005 { out.append(localized("highlights and shadows other than 50%", comment: "Part of a note about a darktable edit")) }
        if abs(midtoneRange - 0.5) > 0.005 { out.append(localized("midtone range other than 0.5", comment: "Part of a note about a darktable edit")) }
        return out
    }

    // MARK: - Filter constants

    /// How much detail is multiplied by: 1 + detailGain × detail for small differences.
    /// Measured against darktable 5.6 on nine of the user's local contrast edits: the
    /// spread of L* in two detail bands (about 2–6 and 6–24 px at 1200 px) matches
    /// darktable's at 1.63 and 1.73.
    public static let detailGain: Float = 1.7
    /// Differences in L* (0…1) below about this are detail; above it, edges.
    public static let sigma: Float = 0.12
    /// Reference lightnesses sampled (the fast filter's K).
    public static let samples = 10
    /// The coarsest pyramid level's pixel spacing, as a fraction of the long edge.
    static let coarsest: Float = 1.0 / 24

    /// Pyramid levels for a buffer whose whole photo has long edge `longEdge` pixels.
    public static func levels(longEdge: Float) -> Int {
        max(2, Int((log2f(max(longEdge, 2) * coarsest)).rounded(.up)) + 1)
    }

    public func reach(longEdge: Float) -> Int {
        guard detail != 0 else { return 0 }
        // Each level doubles the spacing; the 5-tap filters reach two samples per level.
        return 4 << (Self.levels(longEdge: longEdge) - 1)
    }

    // MARK: - Processing

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        guard detail != 0, image.width > 1, image.height > 1 else { return }
        let w = image.width, h = image.height, n = w * h
        let space = RGBSpace.rec2020
        let lum = space.luminance

        // Lightness, 0…1.
        var lightness = [Float](repeating: 0, count: n)
        image.pixels.withUnsafeBufferPointer { px in
            lightness.withUnsafeMutableBufferPointer { out in
                Parallel.forChunks(count: n) { range in
                    for i in range {
                        let y = max(px[4 * i] * lum.x + px[4 * i + 1] * lum.y + px[4 * i + 2] * lum.z, 0)
                        out[i] = Self.lightness(y)
                    }
                }
            }
        }

        let longEdge = context.wholeCroppedLongEdge ?? context.wholeImageLongEdge ?? Float(max(w, h))
        let filtered = Self.localLaplacian(lightness, width: w, height: h, levels: Self.levels(longEdge: longEdge),
                                           gain: 1 + Self.detailGain * detail)

        // Scale RGB by the change in luminance.
        image.pixels.withUnsafeMutableBufferPointer { px in
            filtered.withUnsafeBufferPointer { l in
                lightness.withUnsafeBufferPointer { l0 in
                    Parallel.forChunks(count: n) { range in
                        for i in range {
                            let before = Self.luminance(l0[i]), after = Self.luminance(max(l[i], 0))
                            guard before > 1e-6 else { continue }
                            let k = after / before
                            px[4 * i] *= k; px[4 * i + 1] *= k; px[4 * i + 2] *= k
                        }
                    }
                }
            }
        }
    }

    /// CIE L* / 100 from luminance (1 = white), and back.
    static func lightness(_ y: Float) -> Float {
        y > 216.0 / 24389 ? 1.16 * cbrtf(y) - 0.16 : y * (24389.0 / 27) / 100
    }

    static func luminance(_ l: Float) -> Float {
        l > 0.08 ? powf((l + 0.16) / 1.16, 3) : l * 100 * 27 / 24389
    }

    /// The remapping for reference lightness `g`: differences up to about sigma
    /// multiplied by `gain`, fading to unchanged for edges.
    @inline(__always) static func remap(_ i: Float, _ g: Float, gain: Float) -> Float {
        let d = i - g
        return g + d * (1 + (gain - 1) * expf(-d * d / (2 * sigma * sigma)))
    }

    /// The fast local Laplacian filter (Aubry et al. 2014) of a single channel.
    static func localLaplacian(_ input: [Float], width: Int, height: Int, levels: Int, gain: Float) -> [Float] {
        let gaussian = Pyramid.gaussian(Plane(width: width, height: height, data: input), levels: levels)
        var output = gaussian.map { Plane(width: $0.width, height: $0.height, data: [Float](repeating: 0, count: $0.data.count)) }
        let k = samples
        for s in 0..<k {
            let g = Float(s) / Float(k - 1)
            var remapped = Plane(width: width, height: height, data: input)
            remapped.data.withUnsafeMutableBufferPointer { buf in
                Parallel.forChunks(count: buf.count) { range in
                    for i in range { buf[i] = remap(buf[i], g, gain: gain) }
                }
            }
            let laplacian = Pyramid.laplacian(Pyramid.gaussian(remapped, levels: levels))
            for l in 0..<(levels - 1) {
                let guide = gaussian[l].data
                let coefficients = laplacian[l].data
                output[l].data.withUnsafeMutableBufferPointer { out in
                    Parallel.forChunks(count: out.count) { range in
                        for i in range {
                            // Weight of this sample: linear interpolation in g.
                            let t = min(max(guide[i], 0), 1) * Float(k - 1)
                            let w = max(0, 1 - abs(t - Float(s)))
                            if w > 0 { out[i] += w * coefficients[i] }
                        }
                    }
                }
            }
        }
        output[levels - 1] = gaussian[levels - 1]
        return Pyramid.collapse(output).data
    }
}

/// A single-channel image.
struct Plane {
    var width: Int
    var height: Int
    var data: [Float]

    @inline(__always) func at(_ x: Int, _ y: Int) -> Float {
        data[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)]
    }
}

/// Gaussian and Laplacian pyramids with the 5-tap binomial filter (1 4 6 4 1)/16.
enum Pyramid {
    static let taps: [Float] = [1, 4, 6, 4, 1].map { $0 / 16 }

    /// Blurs then halves (rounding up).
    static func down(_ p: Plane) -> Plane {
        let w = (p.width + 1) / 2, h = (p.height + 1) / 2
        // Horizontal blur at the kept columns, then vertical at the kept rows.
        var tmp = [Float](repeating: 0, count: w * p.height)
        tmp.withUnsafeMutableBufferPointer { out in
            Parallel.forChunks(count: p.height, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<w {
                        var v: Float = 0
                        for t in -2...2 { v += taps[t + 2] * p.at(2 * x + t, y) }
                        out[y * w + x] = v
                    }
                }
            }
        }
        let mid = Plane(width: w, height: p.height, data: tmp)
        var out = [Float](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { o in
            Parallel.forChunks(count: h, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<w {
                        var v: Float = 0
                        for t in -2...2 { v += taps[t + 2] * mid.at(x, 2 * y + t) }
                        o[y * w + x] = v
                    }
                }
            }
        }
        return Plane(width: w, height: h, data: out)
    }

    /// Doubles to `width`×`height`: each output pixel interpolates the coarse samples
    /// with the same filter (the standard expand, weights renormalised by parity).
    static func up(_ p: Plane, width: Int, height: Int) -> Plane {
        var tmp = [Float](repeating: 0, count: width * p.height)
        tmp.withUnsafeMutableBufferPointer { out in
            Parallel.forChunks(count: p.height, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<width {
                        // Coarse samples at fine positions 2j: taps where x - 2j is in -2…2.
                        var v: Float = 0
                        var j = (x - 2 + 1) >> 1
                        while 2 * j <= x + 2 {
                            if 2 * j >= x - 2 { v += 2 * taps[2 * j - x + 2] * p.at(j, y) }
                            j += 1
                        }
                        out[y * width + x] = v
                    }
                }
            }
        }
        let mid = Plane(width: width, height: p.height, data: tmp)
        var out = [Float](repeating: 0, count: width * height)
        out.withUnsafeMutableBufferPointer { o in
            Parallel.forChunks(count: height, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<width {
                        var v: Float = 0
                        var j = (y - 2 + 1) >> 1
                        while 2 * j <= y + 2 {
                            if 2 * j >= y - 2 { v += 2 * taps[2 * j - y + 2] * mid.at(x, j) }
                            j += 1
                        }
                        o[y * width + x] = v
                    }
                }
            }
        }
        return Plane(width: width, height: height, data: out)
    }

    static func gaussian(_ base: Plane, levels: Int) -> [Plane] {
        var out = [base]
        while out.count < levels { out.append(down(out[out.count - 1])) }
        return out
    }

    /// Laplacian levels (each Gaussian level minus the next one expanded), plus the
    /// coarsest Gaussian level as the residual.
    static func laplacian(_ g: [Plane]) -> [Plane] {
        var out: [Plane] = []
        for l in 0..<(g.count - 1) {
            let expanded = up(g[l + 1], width: g[l].width, height: g[l].height)
            var d = g[l]
            for i in d.data.indices { d.data[i] -= expanded.data[i] }
            out.append(d)
        }
        out.append(g[g.count - 1])
        return out
    }

    static func collapse(_ l: [Plane]) -> Plane {
        var image = l[l.count - 1]
        for level in stride(from: l.count - 2, through: 0, by: -1) {
            var expanded = up(image, width: l[level].width, height: l[level].height)
            for i in expanded.data.indices { expanded.data[i] += l[level].data[i] }
            image = expanded
        }
        return image
    }
}
