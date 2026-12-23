#if canImport(CoreImage) && canImport(ImageIO)
import Accelerate
import CoreImage
import Foundation
import ImageIO
import LightmillCore
import LightmillRaw
import UniformTypeIdentifiers

/// Apple's decoders, behind `PhotoDecoder`, and the set Apple platforms decode with.
///
/// - Raws go through LibRaw (LightmillRaw), so every device and OS version decodes a file
///   identically. Core Image's `CIRAWFilter` is the fallback for the few raws LibRaw can't
///   read (e.g. lossy or JPEG XL DNGs). Its output, metadata included, is its own: nothing
///   from ImageIO or Core Image fills in LibRaw's.
/// - Everything else (JPEG, HEIC, PNG, TIFF) goes through ImageIO and ColorSync: the same
///   decoder and colour conversion as Photos and Preview, so an untouched photo looks
///   exactly as it does there. Core Image's decoder reconstructs JPEG and HEIC chroma
///   differently (up to ~30 levels at colour edges in real photos, with a slight cast).
extension PhotoDecoders {
    public static let apple = PhotoDecoders(raw: [LibRawPhotoDecoder(), CoreImageRawDecoder()], image: [ImageIODecoder()])
}

/// Apple's image decoder, for photos that aren't raws.
public struct ImageIODecoder: PhotoDecoder {
    public var kind: DecoderKind { .imageIO }
    public init() {}

    public func identify(_ url: URL) throws -> PhotoIdentity {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetType(source) != nil,
              CGImageSourceGetCount(source) > 0
        else { throw PhotoFileError(errorDescription: String(localized: "This file isn't a photo Lightmill can open.", bundle: .module)) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return AppleDecoding.identity(props, fullWidth: (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                                      fullHeight: (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
    }

    public func decode(_ url: URL, _ request: DecodeRequest) throws -> DecodedPhoto {
        try AppleDecoding.decodeWithImageIO(url, maxEdge: request.maxEdge)
    }
}

/// Apple's raw decoder, the fallback for raws LibRaw can't read.
public struct CoreImageRawDecoder: PhotoDecoder {
    public var kind: DecoderKind { .coreImage }
    /// Apple's lens correction and noise reduction (on in the apps; off for tests that
    /// compare pixels).
    public var lensCorrection: Bool
    public var noiseReduction: Bool

    public init(lensCorrection: Bool = true, noiseReduction: Bool = true) {
        self.lensCorrection = lensCorrection
        self.noiseReduction = noiseReduction
    }

    public func identify(_ url: URL) throws -> PhotoIdentity {
        guard let raw = CIRAWFilter(imageURL: url), raw.nativeSize.width >= 1, raw.nativeSize.height >= 1
        else { throw PhotoFileError(errorDescription: String(localized: "Couldn't decode this raw file.", bundle: .module)) }
        // Apple's raw decoder reads its metadata through ImageIO: it's this decoder's own.
        let props = CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        return AppleDecoding.identity(props, fullWidth: Int(raw.nativeSize.width), fullHeight: Int(raw.nativeSize.height))
    }

    public func decode(_ url: URL, _ request: DecodeRequest) throws -> DecodedPhoto {
        try AppleDecoding.decodeWithCoreImage(url, maxEdge: request.maxEdge, lensCorrection: lensCorrection,
                                              noiseReduction: noiseReduction)
    }
}

/// A photo file couldn't be read or written (by Apple's frameworks), said in words people
/// can read.
public struct PhotoFileError: Error, LocalizedError {
    public let errorDescription: String?
    public init(errorDescription: String?) { self.errorDescription = errorDescription }
}

/// What Apple's decoders share.
enum AppleDecoding {
    typealias Failure = PhotoFileError

    /// What ImageIO's properties say about a photo, for the decoders that read through it.
    static func identity(_ props: [CFString: Any], fullWidth: Int, fullHeight: Int) -> PhotoIdentity {
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let exifAux = props[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        func text(_ value: Any?) -> String? {
            (value as? String)?.trimmingCharacters(in: .whitespaces).nilIfEmpty
        }
        return PhotoIdentity(
            fullWidth: fullWidth, fullHeight: fullHeight,
            captureTime: (exif[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap(PhotoIdentity.captureTime(exif:)),
            maker: text(tiff[kCGImagePropertyTIFFMake]), model: text(tiff[kCGImagePropertyTIFFModel]),
            lens: text(exif[kCGImagePropertyExifLensModel]) ?? text(exifAux[kCGImagePropertyExifAuxLensModel]),
            exposureBias: (exif[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.doubleValue,
            orientation: FlipModule.orientation(exif: (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1))
    }

    static let context = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!,
        .workingFormat: CIFormat.RGBAf,
        .cacheIntermediates: false,
    ])

    /// Source rows converted to float at a time when downscaling, so a 48 MP photo never
    /// exists in float all at once (it would be 768 MB).
    static let bandRows = 256

    /// A non-raw photo through ImageIO, colour-managed by ColorSync into linear Rec.2020
    /// floats, in its stored orientation. With `maxEdge`, area-averaged in linear light
    /// (as raws are), a band of rows at a time.
    static func decodeWithImageIO(_ url: URL, maxEdge: Int? = nil) throws -> DecodedPhoto {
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
        context.isGray = cgImage.colorSpace?.model == .monochrome
        return DecodedPhoto(image: image, context: context, fullWidth: w, fullHeight: h, decoder: .imageIO)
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
                  let converter = try? vImageConverter.make(sourceFormat: format, destinationFormat: AppleDecoding.linearFormat),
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
            let outRowsPerBand = max(1, resampler.height * AppleDecoding.bandRows / max(height, 1))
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
    /// Only raws go through `CIRAWFilter` (`PhotoDecoders.apple` lists it among the raw
    /// decoders). It opens JPEG and HEIC as well, and then its white balance applies to
    /// them too: neutralising to D65 below would warm an already-developed photo as if it
    /// were sensor data (the warm HEIC exports).
    static func decodeWithCoreImage(_ url: URL, maxEdge: Int?, lensCorrection: Bool, noiseReduction: Bool) throws -> DecodedPhoto {
        let props = CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let exifOrientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        var renderContext = RenderContext(
            exposureBias: (exif[kCGImagePropertyExifExposureBiasValue] as? NSNumber)?.floatValue ?? 0,
            fileOrientation: FlipModule.orientation(exif: exifOrientation))

        let image: CIImage
        let fullSize: CGSize
        if let raw = CIRAWFilter(imageURL: url) {
            // The light the camera recorded, read before we set our own. Not from Apple's
            // temperature and tint: their tint is measured from the black body curve, so 0
            // isn't D65, or any daylight.
            let asShot = raw.neutralChromaticity
            renderContext.asShotIlluminant = SIMD2(Double(asShot.x), Double(asShot.y))
            raw.neutralChromaticity = CGPoint(x: RGBSpace.d65.x, y: RGBSpace.d65.y)   // camera reference: D65 is neutral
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
            raw.detailAmount = 0            // more sharpening: some cameras' default is 0.5
            raw.shadowBias = 0              // black is 0: the default takes 0.003 to 0.005 off everything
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
        return DecodedPhoto(image: ImageBuffer(width: width, height: height, pixels: pixels), context: renderContext,
                            fullWidth: Int(fullSize.width), fullHeight: Int(fullSize.height), decoder: .coreImage)
    }
}
private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
