import Foundation

/// What a render needs to know about the photo a proxy was made from.
public struct ProxyMetadata: Codable, Equatable, Sendable {
    /// Size of the original raw (after the raw stage, before orientation).
    public var fullWidth: Int
    public var fullHeight: Int
    public var exposureBias: Float
    /// darktable orientation bits of the original file.
    public var fileOrientation: Int32
    /// The camera's as-shot illuminant (CIE xy), if known.
    public var asShotX: Double?
    public var asShotY: Double?
    /// Whether the original is a raw (`RenderContext.sceneReferred`). Nil in proxies made
    /// before this was recorded; those are treated as raws.
    public var sceneReferred: Bool?
    /// Which decoder made the proxy (`Proxy.decoderRevision`). Nil: revision 1, from
    /// before revisions were recorded.
    public var decoderRevision: Int?
    /// `RenderContext.highlightPreservation`; nil (0) in proxies from before revision 3.
    public var highlightPreservation: Float?
    /// `RenderContext.rawLevels`; nil in proxies from before revision 3 and of non-raws.
    public var rawLevels: RawLevels?
    /// `RenderContext.noise`, measured on the decode the proxy was made from; nil in
    /// proxies from before revision 4 and of non-raws.
    public var noise: NoiseProfile?
    /// `RenderContext.camera`: the camera and lens, for lens corrections that take them
    /// from the photo. Nil in proxies from before revision 4.
    public var camera: CameraInfo?
    /// `RenderContext.isGray`. Nil in proxies from before it was recorded: `Proxy` tells a
    /// raw's from its pixels, and the others are remade.
    public var isGray: Bool?

    /// The decoder revision this proxy was made with.
    public var madeWithDecoderRevision: Int { decoderRevision ?? 1 }

    /// Whether decoding the original again would give a different proxy, so it's worth
    /// remaking.
    public var isOutdated: Bool {
        if madeWithDecoderRevision < Proxy.pixelRevision { return true }
        // Revision 9 knows JPEGs and the like with one gray channel, which only the file tells.
        if sceneReferred == false { return madeWithDecoderRevision < 9 }
        // Revision 10 changed only what Apple's decoder makes, which doesn't say the camera.
        if camera == nil { return madeWithDecoderRevision < 10 }
        // Revision 8 names the lens of raws that had none; nothing else changed.
        return madeWithDecoderRevision < 8 && camera?.lens.isEmpty == true
    }

    public init(fullWidth: Int, fullHeight: Int, exposureBias: Float = 0, fileOrientation: Int32 = 0,
                asShotIlluminant: SIMD2<Double>? = nil) {
        self.fullWidth = fullWidth
        self.fullHeight = fullHeight
        self.exposureBias = exposureBias
        self.fileOrientation = fileOrientation
        asShotX = asShotIlluminant?.x
        asShotY = asShotIlluminant?.y
    }

    /// Everything a render needs to know about the original, from its decode's context.
    public init(fullWidth: Int, fullHeight: Int, context: RenderContext) {
        self.init(fullWidth: fullWidth, fullHeight: fullHeight, exposureBias: context.exposureBias,
                  fileOrientation: context.fileOrientation, asShotIlluminant: context.asShotIlluminant)
        sceneReferred = context.sceneReferred
        decoderRevision = Proxy.decoderRevision
        highlightPreservation = context.highlightPreservation == 0 ? nil : context.highlightPreservation
        rawLevels = context.rawLevels
        noise = context.noise
        camera = context.camera
        isGray = context.isGray
    }

    public var asShotIlluminant: SIMD2<Double>? {
        guard let x = asShotX, let y = asShotY else { return nil }
        return SIMD2(x, y)
    }
}

/// A proxy: a small copy of a photo's raw-stage output (linear Rec.2020, scene-referred,
/// camera-reference white balance, stored orientation), so a device without the original
/// can cull and edit it. Edits are resolution-independent, so they carry over to the
/// original unchanged.
public struct Proxy: Equatable, Sendable {
    public var image: ImageBuffer
    public var metadata: ProxyMetadata

    public static let defaultMaxEdge = 512
    public static let kind = "proxy512"

    /// Bumped whenever decoding changes what a photo looks like, so proxies made by an
    /// older decoder are remade from the original (on a device that has it) and synced
    /// in place of the old ones.
    /// - 1: before 2026-11-25.
    /// - 2: 2026-11-25. Raws: white is the sensor's saturation level from the file
    ///   (Canon R50: 0.2–0.5 EV brighter), never the photo's brightest value. JPEG and
    ///   HEIC: ImageIO instead of Core Image (no warm cast, exact colour).
    /// - 3: 2026-11-26. Raws: blown highlights rebuilt (`HighlightReconstruction`), not
    ///   clipped; the camera's highlight preservation and raw levels recorded.
    /// - 4: 2026-11-27. Raws: the noise measured on the decode (`ProxyMetadata.noise`), so
    ///   Denoise previews as it exports; the camera and lens (`ProxyMetadata.camera`).
    /// - 5: 2026-11-30. Raws: raw levels count green twice, as the sensor does, so
    ///   automatic exposure matches darktable's (it was 0.13–0.15 EV brighter).
    /// - 6: 2026-12-22. Raws: the exposure compensation read by LibRaw's shim, not ImageIO,
    ///   which read every +2/3 EV as +1/2 (#73).
    /// - 7: 2026-12-22. Raws: noise below black kept, not cut to 0, which tinted noisy
    ///   shadows purple (#3). Monochrome raws decoded by LibRaw, not Apple's decoder (#18).
    /// - 8: 2026-12-22. Raws whose lens had no name get one (#74). Only proxies without a
    ///   lens are remade (`ProxyMetadata.isOutdated`).
    /// - 9: 2026-12-23. JPEG, HEIC, PNG and TIFF: whether the file has one gray channel
    ///   (#149). Raws' proxies aren't remade.
    /// - 10: 2026-12-23. Raws developed by Apple's decoder: As Shot is the light the camera
    ///   recorded, tint included, and D65 is neutral, which was a little green (#104). Their
    ///   shadows aren't cut any more (#172). Only their proxies are remade.
    public static let decoderRevision = 10
    /// The last revision that changed every photo's pixels: proxies from before it are all
    /// remade.
    static let pixelRevision = 7
    public static let fileName = "proxy512.scpx"
    /// The format of a proxy with linear pixels (`ProxyInfo.format`).
    public static let format = "scpx1"

    /// The format recorded for a proxy stored with `encoding`.
    public static func format(for encoding: ProxyEncoding) -> String {
        encoding == .linear ? format : "scpx2-\(encoding.name)"
    }

    public init(image: ImageBuffer, metadata: ProxyMetadata) {
        self.image = image
        self.metadata = metadata
    }

    /// Makes a proxy from a decoded photo (any size), averaging down to at most `maxEdge`.
    public init(from image: ImageBuffer, metadata: ProxyMetadata, maxEdge: Int = Proxy.defaultMaxEdge) {
        self.image = image.resampled(maxEdge: maxEdge)
        self.metadata = metadata
    }

    /// The render context for editing from this proxy.
    public var renderContext: RenderContext {
        RenderContext(scale: Float(image.width) / Float(max(metadata.fullWidth, 1)), exposureBias: metadata.exposureBias,
                      fileOrientation: metadata.fileOrientation, asShotIlluminant: metadata.asShotIlluminant)
            .with {
                $0.sceneReferred = metadata.sceneReferred ?? true
                $0.highlightPreservation = metadata.highlightPreservation ?? 0
                $0.rawLevels = metadata.rawLevels
                $0.noise = metadata.noise
                $0.camera = metadata.camera
                $0.isGray = metadata.isGray ?? ($0.sceneReferred && image.hasEqualChannels)
            }
    }
}

// MARK: - The .scpx format

/// How a proxy's pixels are stored.
public enum ProxyEncoding: UInt8, Sendable, CaseIterable {
    /// Linear Rec.2020, 12-bit log-like (version 1). Raws: their highlights and the range
    /// an edit can pull back need it.
    case linear = 0
    /// A Display P3 JPEG or HEIC (version 2), for photos developed elsewhere (JPEG, HEIC,
    /// TIFF). They're display-referred 8-bit already, so this loses nothing an edit could
    /// use, at a tenth of the size.
    case jpeg = 1, heic = 2

    public var name: String {
        switch self {
        case .linear: "linear"
        case .jpeg: "jpeg"
        case .heic: "heic"
        }
    }
}

/// Encodes and decodes the JPEG and HEIC inside compact proxies. The platform provides it
/// (ImageIO on Apple's: `ImageIOProxyImages` in LightmillApple), registered with
/// `ProxyCodec.images`.
public protocol ProxyImageCodec: Sendable {
    /// `image` is linear Rec.2020 with values in 0…1 (display-referred).
    func encode(_ image: ImageBuffer, as encoding: ProxyEncoding) throws -> Data
    /// Back to linear Rec.2020.
    func decode(_ data: Data, as encoding: ProxyEncoding) throws -> ImageBuffer
}

/// Lightmill proxy file, version 1 (linear pixels):
///
///     "SCPX" | u8 version = 1 | u32 width | u32 height | u32 metadata length | metadata (JSON)
///     | zlib( per row: u8 filter, then width × 3 big-endian u16 samples, filtered )
///
/// Version 2 (photos developed elsewhere): the same header, then the image as a file:
///
///     "SCPX" | u8 version = 2 | u32 width | u32 height | u32 metadata length | metadata (JSON)
///     | u8 encoding (`ProxyEncoding`: 1 JPEG, 2 HEIC) | the JPEG or HEIC file
///
///
/// Each linear value v is stored as q = round((asinh(v / s) − lo) / (hi − lo) · 65535), with
/// s = 2⁻¹⁴ and lo = −16, hi = 16, rounded to a multiple of 16 (see `step`). That is log-like
/// away from zero (steps of about 0.8 % of the value) and linear around it, and symmetric, so out-of-gamut negatives (which scale
/// with brightness) survive as well as highlights up to about 2¹⁰ = 1000× middle grey.
/// Rows are filtered like PNG (Paeth), then deflated.
public enum ProxyCodec {
    public struct Failure: Error, Equatable, CustomStringConvertible {
        public let description: String
    }

    static let magic: [UInt8] = Array("SCPX".utf8)
    static let version: UInt8 = 1
    static let compactVersion: UInt8 = 2

    private static let imagesLock = NSLock()
    nonisolated(unsafe) private static var registeredImages: (any ProxyImageCodec)?

    /// The codec for JPEG and HEIC proxies on this platform. Without one, those proxies
    /// can't be made or opened here (linear ones always can).
    public static var images: (any ProxyImageCodec)? {
        get { imagesLock.withLock { registeredImages } }
        set { imagesLock.withLock { registeredImages = newValue } }
    }
    static let s: Float = 1.0 / 16384
    static let lo: Float = -16, hi: Float = 16

    /// Codes are written in steps of 16 (12 significant bits). On real raws that halves
    /// a proxy (700 → 370 KB at 512 px) with no measurable change to an edit rendered from
    /// it: noise, not precision, decides how well the full 16 bits compress, and 0.4% steps
    /// are well below what culling or a global edit can show. Decoders are unchanged.
    static let step: Float = 16

    @inline(__always) static func quantize(_ v: Float) -> UInt16 {
        let t = (asinhf(v / s) - lo) / (hi - lo)
        return UInt16(max(0, min(65535 - 15, (t * 65535 / step).rounded() * step)))
    }

    @inline(__always) static func dequantize(_ q: UInt16) -> Float {
        sinhf(Float(q) / 65535 * (hi - lo) + lo) * s
    }

    /// The largest relative error the encoding introduces for |v| well above s.
    public static let relativePrecision: Float = (hi - lo) / 65535 * step / 2
    /// The largest absolute error near zero, where the encoding is linear (~17 stops
    /// below middle grey: far below anything visible).
    public static let absolutePrecision: Float = s * relativePrecision

    /// The encoding a proxy of this photo gets: linear for raws; JPEG for photos developed
    /// elsewhere (JPEG, HEIC, TIFF) when this platform can encode it. JPEG even for HEICs:
    /// every platform decodes it, and on an iPhone HEICs it's only about 20% bigger
    /// than a HEIC proxy (60–110 KB against 45–100) at the same fidelity. Version 2 can
    /// hold HEIC too, if that changes.
    public static func encoding(sceneReferred: Bool, filename: String) -> ProxyEncoding {
        guard !sceneReferred, images != nil else { return .linear }
        return .jpeg
    }

    public static func encode(_ proxy: Proxy, as encoding: ProxyEncoding = .linear) throws -> Data {
        guard encoding != .linear else { return try encodeLinear(proxy) }
        guard proxy.metadata.sceneReferred == false else {
            throw Failure(description: "a raw's proxy needs linear pixels")
        }
        guard let images else { throw Failure(description: "this device can't encode \(encoding.name) proxies") }
        var out = try header(proxy, version: compactVersion)
        out.append(encoding.rawValue)
        out.append(try images.encode(proxy.image, as: encoding))
        return out
    }

    static func header(_ proxy: Proxy, version: UInt8) throws -> Data {
        let meta = try JSONEncoder().encode(proxy.metadata)
        var out = Data(magic)
        out.append(version)
        out.appendBE(UInt32(proxy.image.width)); out.appendBE(UInt32(proxy.image.height)); out.appendBE(UInt32(meta.count))
        out.append(meta)
        return out
    }

    static func encodeLinear(_ proxy: Proxy) throws -> Data {
        let w = proxy.image.width, h = proxy.image.height
        let rowBytes = w * 6
        var raw = [UInt8](repeating: 0, count: h * (rowBytes + 1))
        var prev = [UInt8](repeating: 0, count: rowBytes)
        var cur = [UInt8](repeating: 0, count: rowBytes)
        let px = proxy.image.pixels
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    let q = quantize(px[4 * (y * w + x) + c])
                    cur[6 * x + 2 * c] = UInt8(q >> 8)
                    cur[6 * x + 2 * c + 1] = UInt8(q & 0xFF)
                }
            }
            // Paeth filter, with the left neighbour one pixel (6 bytes) back.
            let o = y * (rowBytes + 1)
            raw[o] = 4
            for i in 0..<rowBytes {
                let a = i >= 6 ? Int(cur[i - 6]) : 0, b = Int(prev[i]), c = i >= 6 ? Int(prev[i - 6]) : 0
                raw[o + 1 + i] = cur[i] &- UInt8(paeth(a, b, c))
            }
            swap(&prev, &cur)
        }
        var out = try header(proxy, version: version)
        // Level 3: on real photos 14–30× faster than 9 (≈50 ms against 0.7–1.5 s at 512 px)
        // for proxies ~10% larger; noise, not effort, limits how well they compress.
        out.append(Zlib.compress(Data(raw), level: 3))
        return out
    }

    /// Only the metadata, without decoding the pixels: cheap enough to check every proxy
    /// on a device.
    public static func metadata(_ data: Data) throws -> ProxyMetadata {
        let bytes = [UInt8](data.prefix(1 << 16))
        guard bytes.count > 17, Array(bytes[0..<4]) == magic else { throw Failure(description: "not a Lightmill proxy") }
        guard bytes[4] == version || bytes[4] == compactVersion else { throw Failure(description: "proxy version \(bytes[4]) isn't supported") }
        let length = Int(bytes[13]) << 24 | Int(bytes[14]) << 16 | Int(bytes[15]) << 8 | Int(bytes[16])
        guard 17 + length <= bytes.count else { throw Failure(description: "damaged proxy header") }
        return try JSONDecoder().decode(ProxyMetadata.self, from: Data(bytes[17..<(17 + length)]))
    }

    public static func decode(_ data: Data) throws -> Proxy {
        let bytes = [UInt8](data)
        guard bytes.count > 17, Array(bytes[0..<4]) == magic else { throw Failure(description: "not a Lightmill proxy") }
        guard bytes[4] == version || bytes[4] == compactVersion else { throw Failure(description: "proxy version \(bytes[4]) isn't supported") }
        func u32(_ at: Int) -> Int { Int(bytes[at]) << 24 | Int(bytes[at + 1]) << 16 | Int(bytes[at + 2]) << 8 | Int(bytes[at + 3]) }
        let w = u32(5), h = u32(9), metaLength = u32(13)
        guard w > 0, h > 0, w <= 16384, h <= 16384, 17 + metaLength <= bytes.count else {
            throw Failure(description: "damaged proxy header")
        }
        let metadata = try JSONDecoder().decode(ProxyMetadata.self, from: Data(bytes[17..<(17 + metaLength)]))
        if bytes[4] == compactVersion {
            let at = 17 + metaLength
            guard at < bytes.count, let encoding = ProxyEncoding(rawValue: bytes[at]), encoding != .linear else {
                throw Failure(description: "damaged proxy header")
            }
            guard let images else { throw Failure(description: "this device can't open \(encoding.name) proxies") }
            var image = try images.decode(Data(bytes[(at + 1)...]), as: encoding)
            guard image.width == w, image.height == h else { throw Failure(description: "damaged proxy data") }
            // Rounded to 8 bits, a gray's three channels can be a level apart.
            if metadata.isGray == true { image.mapRGB { SIMD3(repeating: $0.y) } }
            return Proxy(image: image, metadata: metadata)
        }
        let rowBytes = w * 6
        guard let raw = Zlib.decompress(Data(bytes[(17 + metaLength)...]), sizeHint: h * (rowBytes + 1)).map({ [UInt8]($0) }),
              raw.count == h * (rowBytes + 1) else {
            throw Failure(description: "damaged proxy data")
        }
        var px = [Float](repeating: 1, count: w * h * 4)
        var prev = [UInt8](repeating: 0, count: rowBytes)
        var cur = [UInt8](repeating: 0, count: rowBytes)
        for y in 0..<h {
            let o = y * (rowBytes + 1)
            guard raw[o] == 4 else { throw Failure(description: "unknown row filter \(raw[o])") }
            for i in 0..<rowBytes {
                let a = i >= 6 ? Int(cur[i - 6]) : 0, b = Int(prev[i]), c = i >= 6 ? Int(prev[i - 6]) : 0
                cur[i] = raw[o + 1 + i] &+ UInt8(paeth(a, b, c))
            }
            for x in 0..<w {
                for c in 0..<3 {
                    px[4 * (y * w + x) + c] = dequantize(UInt16(cur[6 * x + 2 * c]) << 8 | UInt16(cur[6 * x + 2 * c + 1]))
                }
            }
            swap(&prev, &cur)
        }
        return Proxy(image: ImageBuffer(width: w, height: h, pixels: px), metadata: metadata)
    }

    @inline(__always) static func paeth(_ a: Int, _ b: Int, _ c: Int) -> Int {
        let p = a + b - c
        let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
        return pa <= pb && pa <= pc ? a : (pb <= pc ? b : c)
    }
}

extension ImageBuffer {
    /// Area-average resample so the long edge is at most `maxEdge` (exact target size, not
    /// just integer factors). Averaging linear light is what a smaller sensor would record.
    public func resampled(maxEdge: Int) -> ImageBuffer {
        guard let resampler = AreaResampler(sourceWidth: width, sourceHeight: height, maxEdge: maxEdge) else { return self }
        var out = [Float](repeating: 0, count: resampler.width * resampler.height * 4)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                resampler.resample(rows: 0..<resampler.height, band: src.baseAddress!, bandStart: 0, into: dst.baseAddress!)
            }
        }
        return ImageBuffer(width: resampler.width, height: resampler.height, pixels: out)
    }
}

/// Area-average resampling of RGBA float pixels to an exact size, usable a band of rows
/// at a time: a decoder can convert a few hundred source rows to float, average them into
/// the output, and move on, so a large photo never has to exist in float all at once.
public struct AreaResampler: Sendable {
    public let sourceWidth: Int
    public let sourceHeight: Int
    /// The output size.
    public let width: Int
    public let height: Int
    let sx: Double
    let sy: Double

    /// Nil when the source already fits within `maxEdge` (nothing to do).
    public init?(sourceWidth: Int, sourceHeight: Int, maxEdge: Int) {
        let long = max(sourceWidth, sourceHeight)
        guard long > maxEdge, maxEdge > 0 else { return nil }
        let scale = Double(maxEdge) / Double(long)
        self.sourceWidth = sourceWidth
        self.sourceHeight = sourceHeight
        width = max(1, Int((Double(sourceWidth) * scale).rounded()))
        height = max(1, Int((Double(sourceHeight) * scale).rounded()))
        sx = Double(sourceWidth) / Double(width)
        sy = Double(sourceHeight) / Double(height)
    }

    /// The source rows that output rows `rows` average over.
    public func sourceRows(for rows: Range<Int>) -> Range<Int> {
        guard !rows.isEmpty else { return 0..<0 }
        // The same expressions `resample` uses for a row's span (y0 = oy·sy, y1 = y0 + sy),
        // so rounding can never make it reach a row outside the band.
        let lo = Int(Double(rows.lowerBound) * sy)
        let hi = min(sourceHeight, Int((Double(rows.upperBound - 1) * sy + sy).rounded(.up)))
        return lo..<max(lo, hi)
    }

    /// Fills output rows `rows` of `out` (`width` × `height` RGBA floats). `band` holds the
    /// source rows starting at row `bandStart`, full source width; it must cover
    /// `sourceRows(for: rows)`.
    public func resample(rows: Range<Int>, band: UnsafePointer<Float>, bandStart: Int,
                         into out: UnsafeMutablePointer<Float>) {
        let needed = sourceRows(for: rows)
        precondition(needed.isEmpty || needed.lowerBound >= bandStart, "band starts after the rows it must cover")
        let sw = sourceWidth, sh = sourceHeight, ow = width, sx = sx, sy = sy
        Parallel.forChunks(count: rows.count, minChunk: 4) { chunk in
            for i in chunk {
                let oy = rows.lowerBound + i
                let y0 = Double(oy) * sy, y1 = y0 + sy
                for ox in 0..<ow {
                    let x0 = Double(ox) * sx, x1 = x0 + sx
                    var acc = SIMD4<Double>(repeating: 0), wsum = 0.0
                    for y in Int(y0)..<min(sh, Int(y1.rounded(.up))) {
                        let wy = min(Double(y + 1), y1) - max(Double(y), y0)
                        guard wy > 0 else { continue }
                        for x in Int(x0)..<min(sw, Int(x1.rounded(.up))) {
                            let wx = min(Double(x + 1), x1) - max(Double(x), x0)
                            guard wx > 0 else { continue }
                            let p = band + 4 * ((y - bandStart) * sw + x), wgt = wx * wy
                            acc += SIMD4(Double(p[0]), Double(p[1]), Double(p[2]), Double(p[3])) * wgt
                            wsum += wgt
                        }
                    }
                    let v = acc / max(wsum, 1e-12)
                    let q = out + 4 * (oy * ow + ox)
                    q[0] = Float(v.x); q[1] = Float(v.y); q[2] = Float(v.z); q[3] = Float(v.w)
                }
            }
        }
    }
}
