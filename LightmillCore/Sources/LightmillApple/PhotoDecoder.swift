#if canImport(CoreImage) && canImport(ImageIO)
import Accelerate
import CoreImage
import Foundation
import ImageIO
import LightmillCore
import LightmillRaw
import UniformTypeIdentifiers

/// A decoded photo, ready for Lightmill's pipeline: linear Rec.2020, scene-referred,
/// "camera reference" white balance (D65 renders neutral), in the file's stored
/// orientation (the Orientation module rotates it).
public struct DecodedPhoto: Sendable {
    public var image: ImageBuffer
    public var context: RenderContext
    /// Full-resolution size, before any downscale.
    public var fullSize: CGSize
    /// What decoded it (nil when it didn't come from a file, or it isn't known).
    public var decoder: Decoder?

    public enum Decoder: String, Sendable {
        case libRaw = "LibRaw"
        /// Apple's raw decoder, for raws LibRaw can't read.
        case coreImage = "Core Image"
        case imageIO = "ImageIO"
    }

    public init(image: ImageBuffer, context: RenderContext, fullSize: CGSize, decoder: Decoder? = nil) {
        self.image = image
        self.context = context
        self.fullSize = fullSize
        self.decoder = decoder
    }

    /// A proxy as the pipeline's input, in place of a decoded original.
    public init(proxy: Proxy) {
        self.init(image: proxy.image, context: proxy.renderContext,
                  fullSize: CGSize(width: proxy.metadata.fullWidth, height: proxy.metadata.fullHeight))
    }
}

/// Decodes photos into Lightmill's raw-stage output.
///
/// - Raws go through LibRaw (LightmillRaw), so every device and OS version decodes a file
///   identically. Core Image's `CIRAWFilter` is the fallback for the few
///   raws LibRaw can't read (e.g. lossy or JPEG XL DNGs).
/// - Everything else (JPEG, HEIC, PNG, TIFF) goes through ImageIO and ColorSync: the same
///   decoder and colour conversion as Photos and Preview, so an untouched photo looks
///   exactly as it does there. Core Image's decoder reconstructs JPEG and HEIC chroma
///   differently (up to ~30 levels at colour edges in real photos, with a slight cast).
public enum RawDecoder {
    public struct Failure: Error, LocalizedError {
        public let errorDescription: String?
        public init(errorDescription: String?) { self.errorDescription = errorDescription }
    }

    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        .workingFormat: CIFormat.RGBAf,
        .cacheIntermediates: false,
    ])

    /// Decodes `url`, downscaled so the long edge is at most `maxEdge` (nil for full size).
    /// `reconstructHighlights: false` clips a raw's blown highlights instead of rebuilding
    /// them (for comparisons).
    public static func decode(_ url: URL, maxEdge: Int? = nil, reconstructHighlights: Bool = true) throws -> DecodedPhoto {
        // Say so plainly when the file isn't there (moved, renamed, a disconnected drive),
        // rather than that it couldn't be decoded.
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw Failure(errorDescription: String(localized: "\(url.lastPathComponent) isn't where Lightmill last saw it.", bundle: .module))
        }
        let props = CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let isRaw = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .rawImage) ?? false
            || PhotoInfo.isRaw(filename: url.lastPathComponent)
        if isRaw {
            // Half-size decoding is several times faster; use it when the result is still
            // at least as big as asked for.
            let longEdge = max((props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                               (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
            let half = maxEdge.map { longEdge > 0 && longEdge / 2 >= $0 } ?? false
            if let raw = try? LibRawDecoder.decode(file: url, halfSize: half, reconstructHighlights: reconstructHighlights) {
                var image = raw.image
                if let maxEdge { image = image.resampled(maxEdge: maxEdge) }
                var context = raw.context
                // LibRaw doesn't read the exposure compensation; the EXIF has it.
                let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
                context.exposureBias = (exif[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.floatValue ?? 0
                context.scale = Float(image.width) / Float(max(raw.fullWidth, 1))
                return DecodedPhoto(image: image, context: context,
                                    fullSize: CGSize(width: raw.fullWidth, height: raw.fullHeight), decoder: .libRaw)
            }
        }
        if isRaw { return try decodeWithCoreImage(url, maxEdge: maxEdge, isRaw: true) }
        return try decodeWithImageIO(url, maxEdge: maxEdge)
    }

    /// Source rows converted to float at a time when downscaling, so a 48 MP photo never
    /// exists in float all at once (it would be 768 MB).
    static let bandRows = 256

    /// A non-raw photo through ImageIO, colour-managed by ColorSync into linear Rec.2020
    /// floats, in its stored orientation. With `maxEdge`, area-averaged in linear light
    /// (as raws are), a band of rows at a time.
    public static func decodeWithImageIO(_ url: URL, maxEdge: Int? = nil) throws -> DecodedPhoto {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              // Not "cache immediately": that funnels every decode through one ImageIO queue,
              // where HEIC decodes deadlocked with each other. Pixels decode on this
              // thread when vImage reads them.
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure(errorDescription: String(localized: "This file isn't a photo Lightmill can open.", bundle: .module)) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let exifOrientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        var context = RenderContext(
            exposureBias: (exif[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.floatValue ?? 0,
            fileOrientation: FlipModule.orientation(exif: exifOrientation))

        let w = cgImage.width, h = cgImage.height
        let image: ImageBuffer
        if let converter = LinearConverter(cgImage) {
            image = try converter.decode(maxEdge: maxEdge)
        } else {
            // Formats vImage can't convert from (rare: indexed colour, unusual layouts):
            // let Core Graphics draw it, then downscale.
            let full = try drawLinear(cgImage)
            image = maxEdge.map { full.resampled(maxEdge: $0) } ?? full
        }
        context.scale = Float(image.width) / Float(max(w, 1))
        context.sceneReferred = false   // developed already (by the camera or an app)
        return DecodedPhoto(image: image, context: context, fullSize: CGSize(width: w, height: h), decoder: .imageIO)
    }

    /// Lightmill's working format: linear Rec.2020, RGBA float, extended range.
    static let linearFormat = vImage_CGImageFormat(
        bitsPerComponent: 32, bitsPerPixel: 128,
        colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))!

    /// Converts a decoded image's pixels into the working format with vImage (ColorSync
    /// underneath, the same conversion as drawing it), all at once or a band at a time.
    final class LinearConverter {
        let source: vImage_Buffer
        let converter: vImageConverter
        let width: Int
        let height: Int

        init?(_ image: CGImage) {
            guard let format = vImage_CGImageFormat(cgImage: image),
                  let converter = try? vImageConverter.make(sourceFormat: format, destinationFormat: RawDecoder.linearFormat),
                  let buffer = try? vImage_Buffer(cgImage: image, format: format) else { return nil }
            source = buffer
            self.converter = converter
            width = image.width
            height = image.height
        }

        deinit { source.free() }

        func decode(maxEdge: Int?) throws -> ImageBuffer {
            guard let maxEdge, let resampler = AreaResampler(sourceWidth: width, sourceHeight: height, maxEdge: maxEdge) else {
                var pixels = [Float](repeating: 0, count: width * height * 4)
                try pixels.withUnsafeMutableBytes { try convert(rows: 0..<height, into: $0.baseAddress!) }
                return ImageBuffer(width: width, height: height, pixels: pixels)
            }
            var out = [Float](repeating: 0, count: resampler.width * resampler.height * 4)
            let outRowsPerBand = max(1, resampler.height * RawDecoder.bandRows / max(height, 1))
            var band = [Float](repeating: 0, count: 0)
            var oy = 0
            while oy < resampler.height {
                let rows = oy..<min(resampler.height, oy + outRowsPerBand)
                let sourceRows = resampler.sourceRows(for: rows)
                let needed = sourceRows.count * width * 4
                if band.count < needed { band = [Float](repeating: 0, count: needed) }
                try band.withUnsafeMutableBytes { try convert(rows: sourceRows, into: $0.baseAddress!) }
                band.withUnsafeBufferPointer { b in
                    out.withUnsafeMutableBufferPointer { o in
                        resampler.resample(rows: rows, band: b.baseAddress!, bandStart: sourceRows.lowerBound, into: o.baseAddress!)
                    }
                }
                oy = rows.upperBound
            }
            return ImageBuffer(width: resampler.width, height: resampler.height, pixels: out)
        }

        /// Converts source `rows` into `destination` (tightly packed RGBA floats).
        func convert(rows: Range<Int>, into destination: UnsafeMutableRawPointer) throws {
            guard !rows.isEmpty else { return }
            let src = vImage_Buffer(data: source.data.advanced(by: rows.lowerBound * source.rowBytes),
                                    height: vImagePixelCount(rows.count), width: source.width, rowBytes: source.rowBytes)
            var dst = vImage_Buffer(data: destination, height: vImagePixelCount(rows.count),
                                    width: vImagePixelCount(width), rowBytes: width * 16)
            try converter.convert(source: src, destination: &dst)
        }
    }

    /// Core Graphics draws `image` into the working format (ColorSync converts).
    static func drawLinear(_ image: CGImage) throws -> ImageBuffer {
        let w = image.width, h = image.height
        var pixels = [Float](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 32, bytesPerRow: w * 16,
                                      space: linearFormat.colorSpace.takeUnretainedValue(),
                                      bitmapInfo: linearFormat.bitmapInfo.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { throw Failure(errorDescription: String(localized: "This file isn't a photo Lightmill can open.", bundle: .module)) }
        return ImageBuffer(width: w, height: h, pixels: pixels)
    }

    /// Core Image's raw decoder, for raws LibRaw can't read, configured to hand over linear
    /// data and leave all creative decisions (exposure, tone, colour) to Lightmill's modules.
    ///
    /// Only raws go through `CIRAWFilter`. It opens JPEG and HEIC as well, and then its
    /// white balance applies to them too: neutralising to D65 below would warm an
    /// already-developed photo as if it were sensor data (the warm HEIC exports). Non-raws
    /// given here go through ImageIO instead (`decodeWithImageIO`).
    public static func decodeWithCoreImage(_ url: URL, maxEdge: Int? = nil, isRaw: Bool, lensCorrection: Bool = true,
                                    noiseReduction: Bool = true) throws -> DecodedPhoto {
        let props = CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let exifOrientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        var renderContext = RenderContext(
            exposureBias: (exif[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.floatValue ?? 0,
            fileOrientation: FlipModule.orientation(exif: exifOrientation))

        let image: CIImage
        let fullSize: CGSize
        if isRaw, let raw = CIRAWFilter(imageURL: url) {
            // The camera's as-shot white balance, read before we neutralise it.
            let asShotKelvin = Double(raw.neutralTemperature)
            renderContext.asShotIlluminant = asShotKelvin < 4000
                ? Chromaticity.planckian(kelvin: asShotKelvin) : Chromaticity.daylight(kelvin: asShotKelvin)

            raw.neutralTemperature = 6504   // camera reference: D65 is neutral
            raw.neutralTint = 0
            raw.exposure = 0
            // A DNG's BaselineExposure, as the LibRaw path applies it (Samsung's Galaxy
            // Ultra DNGs are stored 3 EV dark; #16). Other raws' are Apple's own per-camera
            // adjustments, which LibRaw doesn't make.
            let dng = props[kCGImagePropertyDNGDictionary] as? [CFString: Any]
            raw.baselineExposure = (dng?[kCGImagePropertyDNGBaselineExposure] as? NSNumber)?.floatValue ?? 0
            raw.boostAmount = 0             // no tone curve: linear output
            raw.boostShadowAmount = 0
            raw.localToneMapAmount = 0
            raw.contrastAmount = 0
            raw.sharpnessAmount = 0
            raw.isGamutMappingEnabled = false
            raw.extendedDynamicRangeAmount = 1 // keep highlights above 1.0
            raw.orientation = .up           // stored orientation; Lightmill rotates
            raw.isLensCorrectionEnabled = lensCorrection && raw.isLensCorrectionSupported
            if !noiseReduction {
                raw.luminanceNoiseReductionAmount = 0
                raw.colorNoiseReductionAmount = 0
            }
            fullSize = raw.nativeSize
            if let maxEdge {
                raw.scaleFactor = Float(min(1, CGFloat(maxEdge) / max(fullSize.width, fullSize.height)))
            }
            guard let out = raw.outputImage else { throw Failure(errorDescription: String(localized: "Couldn't decode this raw file.", bundle: .module)) }
            image = out
        } else if !isRaw {
            return try decodeWithImageIO(url, maxEdge: maxEdge)
        } else {
            throw Failure(errorDescription: String(localized: "Couldn't decode this raw file.", bundle: .module))
        }

        // Apple's decoder "reads" some raws it can't (Sigma's X3F, some PowerShots) as an
        // image with no pixels (#19).
        guard RawSupport.hasPixels(image) else { throw Failure(errorDescription: "This file isn't a photo Lightmill can open.") }
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buf in
            context.render(image, toBitmap: buf.baseAddress!, rowBytes: width * 16, bounds: extent,
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!)
        }
        renderContext.scale = Float(CGFloat(width) / max(fullSize.width, 1))
        return DecodedPhoto(image: ImageBuffer(width: width, height: height, pixels: pixels),
                            context: renderContext, fullSize: fullSize, decoder: isRaw ? .coreImage : .imageIO)
    }
}
#endif
