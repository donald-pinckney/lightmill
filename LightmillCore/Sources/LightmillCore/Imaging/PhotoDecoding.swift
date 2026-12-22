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

/// What a decoder makes of a file from its headers, without decoding it.
public struct PhotoIdentity: Sendable, Equatable {
    /// Size of a full decode.
    public var fullWidth: Int
    public var fullHeight: Int
    /// What LibRaw makes of a raw (camera, decoder, layout), for the camera table; nil for
    /// photos that aren't raws and for raws LibRaw can't open.
    public var raw: RawIdentity?

    public init(fullWidth: Int, fullHeight: Int, raw: RawIdentity? = nil) {
        self.fullWidth = fullWidth
        self.fullHeight = fullHeight
        self.raw = raw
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
/// wins, and its output is returned as it is: a later decoder is only asked when the earlier
/// ones couldn't read the file.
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
    public static func candidates(for url: URL, in decoders: PhotoDecoders) -> [any PhotoDecoder] {
        PhotoInfo.isRaw(filename: url.lastPathComponent) ? decoders.raw : decoders.image
    }

    public static func decode(_ url: URL, _ request: DecodeRequest = DecodeRequest(),
                              with decoders: PhotoDecoders) throws -> DecodedPhoto {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Missing(filename: url.lastPathComponent) }
        var failures: [(decoder: DecoderKind, error: any Error)] = []
        for decoder in candidates(for: url, in: decoders) {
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
