import Foundation

/// Which decoder read a photo.
public enum DecoderKind: String, Sendable, Codable, CaseIterable {
    case libRaw = "LibRaw"
    /// Apple's raw decoder, the fallback for raws LibRaw can't read.
    case coreImage = "Core Image"
    /// Apple's image decoder, for photos that aren't raws (JPEG, HEIC, PNG, TIFF).
    case imageIO = "ImageIO"
}

/// A decoded photo, ready for Lightmill's pipeline: linear Rec.2020, "camera reference"
/// white balance for raws (D65 renders neutral), in the file's stored orientation (the
/// Orientation module rotates it).
public struct DecodedPhoto: Sendable {
    public var image: ImageBuffer
    public var context: RenderContext
    /// Size of a full-resolution decode, before any downscale.
    public var fullWidth: Int
    public var fullHeight: Int
    /// What decoded it (nil when it didn't come from a file).
    public var decoder: DecoderKind?

    public init(image: ImageBuffer, context: RenderContext, fullWidth: Int, fullHeight: Int, decoder: DecoderKind? = nil) {
        self.image = image
        self.context = context
        self.fullWidth = fullWidth
        self.fullHeight = fullHeight
        self.decoder = decoder
    }

    /// A proxy as the pipeline's input, in place of a decoded original.
    public init(proxy: Proxy) {
        self.init(image: proxy.image, context: proxy.renderContext,
                  fullWidth: proxy.metadata.fullWidth, fullHeight: proxy.metadata.fullHeight)
    }
}

/// What every decoder is asked for. Settings only one decoder has (LibRaw's highlight
/// reconstruction) belong to that decoder, not here.
public struct DecodeRequest: Sendable, Equatable {
    /// Downscale so the long edge is at most this; nil for full size.
    public var maxEdge: Int?

    public init(maxEdge: Int? = nil) { self.maxEdge = maxEdge }
}

/// What a decoder makes of a file from its headers, without decoding it: what routing
/// needs, and what the library stores about the photo (`PhotoInfo`). It comes from the
/// decoder that develops the photo, so the two always agree.
public struct PhotoIdentity: Sendable, Equatable {
    /// Size of a full decode.
    public var fullWidth: Int
    public var fullHeight: Int
    /// What LibRaw makes of a raw (camera, decoder, layout), for the camera table; nil for
    /// photos that aren't raws and for raws LibRaw can't open.
    public var raw: RawIdentity?
    /// Which decoder read it (set by `PhotoDecoding.identify`).
    public var decoder: DecoderKind?
    /// When the photo was taken: the camera's wall-clock time, stored as if it were UTC
    /// (as darktable stores it). See `captureTime(exif:)`.
    public var captureTime: Date?
    /// The camera's make and model as the file spells them, and the lens.
    public var maker: String?
    public var model: String?
    public var lens: String?
    /// The camera's exposure compensation in EV; nil when the file records none.
    public var exposureBias: Double?
    /// Darktable orientation bits of the file.
    public var orientation: Int32

    public init(fullWidth: Int, fullHeight: Int, raw: RawIdentity? = nil, captureTime: Date? = nil,
                maker: String? = nil, model: String? = nil, lens: String? = nil, exposureBias: Double? = nil,
                orientation: Int32 = 0) {
        self.fullWidth = fullWidth
        self.fullHeight = fullHeight
        self.raw = raw
        self.captureTime = captureTime
        self.maker = maker
        self.model = model
        self.lens = lens
        self.exposureBias = exposureBias
        self.orientation = orientation
    }

    /// A capture time as EXIF writes it, "2025:01:12 15:04:05" (or ISO 8601's
    /// "2025-01-12T15:04:05", as Hasselblad's files have it), as wall-clock time in UTC.
    public static func captureTime(exif: String) -> Date? {
        let text = exif.trimmingCharacters(in: .whitespaces)
        for format in ["yyyy:MM:dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = format
            if let date = f.date(from: String(text.prefix(19))) { return date }
        }
        return nil
    }
}

/// Reads one kind of photo file into Lightmill's raw-stage output.
///
/// A decoder's output is complete in itself: everything in its `DecodedPhoto`, metadata
/// included, comes from that decoder. `PhotoDecoding` picks one decoder per file and never
/// fills in one decoder's results from another's.
public protocol PhotoDecoder: Sendable {
    var kind: DecoderKind { get }
    /// What the file is, from its headers alone (fast: no pixels). Throws when this decoder
    /// can't read the file.
    func identify(_ url: URL) throws -> PhotoIdentity
    func decode(_ url: URL, _ request: DecodeRequest) throws -> DecodedPhoto
}

/// The decoders a platform has, in order of preference: one list for raws, one for other
/// photos. Each platform builds its set in one place (`PhotoDecoders.apple` in
/// LightmillApple, `PhotoDecoders.libRawOnly` in LightmillRaw).
public struct PhotoDecoders: Sendable {
    public var raw: [any PhotoDecoder]
    public var image: [any PhotoDecoder]

    public init(raw: [any PhotoDecoder], image: [any PhotoDecoder]) {
        self.raw = raw
        self.image = image
    }
}

/// The one route every photo is decoded by, the same on every platform.
///
/// A raw (by its extension, as `PhotoInfo.isRaw` decides its develop) goes to the raw
/// decoders, anything else to the image decoders. The first decoder that reads the file
/// wins, and its output is returned as it is. A later decoder is only asked when the earlier
/// ones couldn't read the file, or when the camera table says the first raw decoder
/// (LibRaw) decodes this camera's raws wrong and a later one develops them
/// (`CameraSupport.Verdict.worksWithFallback`).
public enum PhotoDecoding {
    /// No decoder could read the file. Shown to people as the last decoder's error (the
    /// most general one, Apple's on a Mac); described with every decoder's, for tools.
    public struct Failure: LocalizedError, CustomStringConvertible {
        public let failures: [(decoder: DecoderKind, error: any Error)]
        public let filename: String

        public var errorDescription: String? {
            guard let last = failures.last?.error else {
                return localized("Lightmill can't open this kind of file here.")
            }
            return Self.text(last)
        }

        static func text(_ error: any Error) -> String {
            (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }

        public var description: String {
            guard !failures.isEmpty else { return "\(filename): no decoder for this kind of file on this platform" }
            return failures.map { "\($0.decoder.rawValue): \(Self.text($0.error))" }.joined(separator: "; ")
        }
    }

    /// The file isn't there (moved, renamed, a disconnected drive). Said plainly, rather
    /// than that it couldn't be decoded.
    public struct Missing: LocalizedError {
        public let filename: String
        public var errorDescription: String? { localized("\(filename) isn't where Lightmill last saw it.") }
    }

    /// The decoders that may read `url`, in order.
    public static func candidates(for url: URL, in decoders: PhotoDecoders,
                                  table: [CameraSupport.Entry] = CameraSupport.table) -> [any PhotoDecoder] {
        guard PhotoInfo.isRaw(filename: url.lastPathComponent) else { return decoders.image }
        // A camera the first decoder gets wrong goes to the fallback, when there is one.
        if decoders.raw.count > 1, let raw = try? decoders.raw[0].identify(url).raw,
           CameraSupport.verdict(for: raw, in: table) == .worksWithFallback {
            return Array(decoders.raw.dropFirst())
        }
        return decoders.raw
    }

    /// What `url` is, from the decoder `decode` would use (the first that can read it), so
    /// a photo's stored metadata and its render come from the same decoder.
    public static func identify(_ url: URL, with decoders: PhotoDecoders,
                                table: [CameraSupport.Entry] = CameraSupport.table) throws -> PhotoIdentity {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Missing(filename: url.lastPathComponent) }
        var failures: [(decoder: DecoderKind, error: any Error)] = []
        for decoder in candidates(for: url, in: decoders, table: table) {
            do {
                var identity = try decoder.identify(url)
                identity.decoder = decoder.kind
                return identity
            } catch {
                failures.append((decoder.kind, error))
            }
        }
        throw Failure(failures: failures, filename: url.lastPathComponent)
    }

    public static func decode(_ url: URL, _ request: DecodeRequest = DecodeRequest(),
                              with decoders: PhotoDecoders,
                              table: [CameraSupport.Entry] = CameraSupport.table) throws -> DecodedPhoto {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Missing(filename: url.lastPathComponent) }
        var failures: [(decoder: DecoderKind, error: any Error)] = []
        for decoder in candidates(for: url, in: decoders, table: table) {
            do {
                var photo = try decoder.decode(url, request)
                photo.decoder = decoder.kind
                return photo
            } catch {
                failures.append((decoder.kind, error))
            }
        }
        throw Failure(failures: failures, filename: url.lastPathComponent)
    }
}
