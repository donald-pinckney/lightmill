#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import LightmillCore
import UniformTypeIdentifiers

/// Compact proxies' pictures through ImageIO: Display P3, 8 bits, as JPEG or HEIC
/// (`ProxyEncoding`). Register once at launch: `ProxyCodec.images = ImageIOProxyImages()`.
///
/// Display P3 holds everything an sRGB or iPhone (P3) photo has. Decoding goes through the
/// same ColorSync conversion as opening the original (`RawDecoder.decodeWithImageIO`).
public struct ImageIOProxyImages: ProxyImageCodec {
    /// On an iPhone HEICs and JPEGs at 512 px: JPEG at 0.95 is 60–110 KB, HEIC at
    /// 0.9 45–100 KB (a linear proxy: 450–600 KB), and an edit rendered from either is
    /// within about 1.5 levels of one rendered from a linear proxy on average, with a tilt
    /// of 0.2–0.5 levels whatever the quality (towards magenta for JPEG, green for HEIC),
    /// from their colour conversions; below anything visible. Higher settings cost size
    /// and gain little.
    public static func quality(_ encoding: ProxyEncoding) -> Double { encoding == .heic ? 0.9 : 0.95 }

    public init() {}

    public func encode(_ image: ImageBuffer, as encoding: ProxyEncoding) throws -> Data {
        let type: UTType = encoding == .heic ? .heic : .jpeg
        let cg = try PhotoWriter.cgImage(image, space: .displayP3)
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            throw RawDecoder.Failure(errorDescription: String(localized: "This device can't write \(encoding.name) proxies.", bundle: .module))
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: Self.quality(encoding)] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw RawDecoder.Failure(errorDescription: String(localized: "Couldn't write the proxy.", bundle: .module)) }
        return out as Data
    }

    public func decode(_ data: Data, as encoding: ProxyEncoding) throws -> ImageBuffer {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw RawDecoder.Failure(errorDescription: String(localized: "Damaged proxy.", bundle: .module))
        }
        if let converter = RawDecoder.LinearConverter(cg) { return try converter.decode(maxEdge: nil) }
        return try RawDecoder.drawLinear(cg)
    }
}
#endif
