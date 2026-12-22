import Foundation
import LightmillCore

/// LibRaw as a `PhotoDecoder`: the raw decoder on every platform.
public struct LibRawPhotoDecoder: PhotoDecoder {
    public var kind: DecoderKind { .libRaw }
    /// Rebuild blown highlights (`HighlightReconstruction`), as the apps always do. Off
    /// clips them instead, at the first channel to saturate: only for comparisons
    /// (`lightmill-cli develop --clip-highlights`). Only this decoder has the step, so it's
    /// a setting of the decoder rather than of the request.
    public var reconstructHighlights: Bool

    public init(reconstructHighlights: Bool = true) {
        self.reconstructHighlights = reconstructHighlights
    }

    public func identify(_ url: URL) throws -> PhotoIdentity {
        let headers = try LibRawDecoder.headers(file: url)
        // Make and model as the file spells them (what darktable and ImageIO show),
        // not LibRaw's normalized names; LibRaw's are in `raw`, for the camera table.
        return PhotoIdentity(fullWidth: headers.fullWidth, fullHeight: headers.fullHeight, raw: headers.identity,
                             captureTime: headers.dateTimeOriginal.flatMap(PhotoIdentity.captureTime(exif:)),
                             maker: headers.exifMake ?? headers.identity.make, model: headers.exifModel ?? headers.identity.model,
                             lens: headers.lens, exposureBias: headers.hasExposureBias ? Double(headers.exposureBias) : nil,
                             orientation: headers.orientation)
    }

    /// Whether a raw of this size is decoded at half size for `maxEdge`: when that's still
    /// at least as big as asked for. Half-size decoding is several times faster.
    public static func decodesAtHalfSize(fullWidth: Int, fullHeight: Int, maxEdge: Int?) -> Bool {
        guard let maxEdge, maxEdge > 0 else { return false }
        return max(fullWidth, fullHeight) / 2 >= maxEdge
    }

    public func decode(_ url: URL, _ request: DecodeRequest) throws -> DecodedPhoto {
        var half = false
        if let maxEdge = request.maxEdge {
            let headers = try LibRawDecoder.headers(file: url)
            half = Self.decodesAtHalfSize(fullWidth: headers.fullWidth, fullHeight: headers.fullHeight, maxEdge: maxEdge)
        }
        let raw = try LibRawDecoder.decode(file: url, halfSize: half, reconstructHighlights: reconstructHighlights)
        var image = raw.image
        if let maxEdge = request.maxEdge { image = image.resampled(maxEdge: maxEdge) }
        var context = raw.context
        context.scale = Float(image.width) / Float(max(raw.fullWidth, 1))
        return DecodedPhoto(image: image, context: context, fullWidth: raw.fullWidth, fullHeight: raw.fullHeight,
                            decoder: .libRaw)
    }
}

extension PhotoDecoders {
    /// LibRaw alone: platforms without Apple's decoders (Linux). Photos that aren't raws
    /// can't be decoded there.
    public static let libRawOnly = PhotoDecoders(raw: [LibRawPhotoDecoder()], image: [])
}
