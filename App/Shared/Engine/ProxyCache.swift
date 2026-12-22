import Foundation
import LightmillApple
import LightmillCore

/// Proxies on this device: the encoded `.scpx` files, by photo id. Lives in Caches, so the
/// system may clear it; everything in it can be made again (from the original) or
/// downloaded again (from Lightmill's storage).
final class ProxyCache: @unchecked Sendable {
    let folder: URL

    init() {
        folder = LocalData.proxies
    }

    func url(_ photoID: String) -> URL { folder.appendingPathComponent("\(photoID).scpx") }

    func data(_ photoID: String) -> Data? { try? Data(contentsOf: url(photoID)) }

    /// Whether this device has the photo's proxy, without reading it.
    func has(_ photoID: String) -> Bool { FileManager.default.fileExists(atPath: url(photoID).path) }

    func proxy(_ photoID: String) -> Proxy? { data(photoID).flatMap { try? ProxyCodec.decode($0) } }

    func save(_ data: Data, for photoID: String) { try? data.write(to: url(photoID), options: .atomic) }

    /// Decodes the original and makes its proxy. Slow (a raw decode): call off the main thread.
    /// Raws get linear proxies; photos developed elsewhere a JPEG or HEIC one, a tenth of
    /// the size (`ProxyEncoding`).
    static func make(fromOriginal url: URL) throws -> (proxy: Proxy, data: Data, encoding: ProxyEncoding) {
        // Decode at twice the proxy size, then area-average down: sharper than asking the
        // decoder for 512 px directly.
        let decoded = try Platform.withAccess(to: url) { try PhotoDecoding.decode($0, DecodeRequest(maxEdge: Proxy.defaultMaxEdge * 2), with: .apple) }
        let meta = ProxyMetadata(fullWidth: decoded.fullWidth, fullHeight: decoded.fullHeight,
                                 context: decoded.context)
        let proxy = Proxy(from: decoded.image, metadata: meta)
        let encoding = ProxyCodec.encoding(sceneReferred: decoded.context.sceneReferred, filename: url.lastPathComponent)
        return (proxy, try ProxyCodec.encode(proxy, as: encoding), encoding)
    }
}
