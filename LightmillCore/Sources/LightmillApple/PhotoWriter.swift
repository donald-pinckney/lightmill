#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import LightmillCore
import UniformTypeIdentifiers

/// Writes finished renders: the last step of an export, after the pipeline.
public enum PhotoWriter {
    public enum Format: String, CaseIterable, Identifiable, Sendable {
        case jpeg = "JPEG", heic = "HEIC", png16 = "PNG (16-bit)"
        public var id: String { rawValue }
        public var type: UTType { switch self { case .jpeg: .jpeg; case .heic: .heic; case .png16: .png } }
    }

    /// Writes `image` (display-referred working space, as the pipeline leaves it) to `url`
    /// in `format`, encoded for and tagged with `space`.
    public static func write(_ image: ImageBuffer, format: Format, space: OutputEncoder.Space, to url: URL,
                             quality: Double = 0.92) throws {
        if format == .png16 {
            try PNGWriter.encode(image, space: space, sixteenBit: true).write(to: url)
            return
        }
        let cg = try cgImage(image, space: space)
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil) else {
            throw RawDecoder.Failure(errorDescription: String(localized: "Couldn't create the export file.", bundle: .module))
        }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw RawDecoder.Failure(errorDescription: String(localized: "Couldn't write the export.", bundle: .module)) }
    }

    /// An 8-bit image of a render, encoded for and tagged with `space`.
    public static func cgImage(_ image: ImageBuffer, space: OutputEncoder.Space) throws -> CGImage {
        try cgImage(rgba: OutputEncoder.rgba8(image, space: space), width: image.width, height: image.height, space: space)
    }

    /// An image of bytes already encoded for `space` (R, G, B, unused).
    public static func cgImage(rgba bytes: [UInt8], width: Int, height: Int, space: OutputEncoder.Space) throws -> CGImage {
        let colorSpace = CGColorSpace(name: space == .displayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                               bytesPerRow: width * 4, space: colorSpace,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw RawDecoder.Failure(errorDescription: String(localized: "Couldn't create the image.", bundle: .module)) }
        return cg
    }
}
#endif
