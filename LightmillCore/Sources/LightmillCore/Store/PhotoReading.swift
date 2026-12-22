import Foundation

extension PhotoInfo {
    /// A file that isn't a photo (a sidecar, a document).
    public struct NotAPhoto: LocalizedError {
        public let filename: String
        public var errorDescription: String? { localized("\(filename) isn't a photo.") }
    }

    /// The identity and metadata import records for a photo file, without decoding the
    /// image, from the decoder that would develop it (`PhotoDecoding.identify`): LibRaw
    /// for a raw it can open, whatever the platform.
    ///
    /// A raw is known by its extension, so one no decoder can read still comes back (with
    /// only its filename and identity), and import decides what to do with it (it refuses
    /// raws it can't develop). Anything else must be readable by an image decoder, or it
    /// throws `NotAPhoto`.
    public static func read(_ url: URL, with decoders: PhotoDecoders) throws -> (info: PhotoInfo, identity: PhotoIdentity?) {
        let filename = url.lastPathComponent
        let identity: PhotoIdentity?
        do {
            identity = try PhotoDecoding.identify(url, with: decoders)
        } catch let missing as PhotoDecoding.Missing {
            throw missing
        } catch {
            guard isRaw(filename: filename) else { throw NotAPhoto(filename: filename) }
            identity = nil
        }
        let key = try PhotoKey.forFile(at: url)
        guard let identity else { return (PhotoInfo(key: key, filename: filename), nil) }
        let info = PhotoInfo(key: key, filename: filename, captureTime: identity.captureTime,
                             maker: identity.maker, model: identity.model, lens: identity.lens,
                             width: identity.fullWidth, height: identity.fullHeight,
                             exposureBias: identity.exposureBias, orientation: identity.orientation)
        return (info, identity)
    }
}
