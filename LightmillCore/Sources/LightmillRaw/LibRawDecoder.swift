import CLibRaw
import Foundation
import LightmillCore

/// A decoded raw: Lightmill's raw-stage output plus what the file says about the shot.
public struct RawImage: Sendable {
    /// Linear Rec.2020, camera-reference white balance (D65 renders neutral), 1.0 = the
    /// sensor's white level, stored orientation.
    public var image: ImageBuffer
    /// Orientation, as-shot illuminant, exposure compensation and highlight preservation
    /// filled in, all from the file as LibRaw (and the shim) read it.
    public var context: RenderContext
    /// Size of a full (not half-size) decode.
    public var fullWidth: Int
    public var fullHeight: Int
    public var make: String
    public var model: String
    public var lens: String
    public var iso: Float
    public var exposureTime: Float
    public var aperture: Float
    public var focalLength: Float
    public var captureTime: Date?
    /// What highlight reconstruction found (nil for sensors decoded without it).
    public var highlights: HighlightReconstruction.Result?
}

/// Raw decoding with LibRaw, the same on every platform and OS version.
public enum LibRawDecoder {
    public struct Failure: Error, CustomStringConvertible {
        public let description: String
    }

    public static var version: String { String(cString: lightmill_libraw_version()) }

    /// Decodes a raw file. `halfSize` decodes at half resolution, several times faster:
    /// right for previews and proxies.
    /// `reconstructHighlights: false` clips them instead, at the first channel to
    /// saturate (for comparisons).
    public static func decode(file: URL, halfSize: Bool = false, reconstructHighlights: Bool = true) throws -> RawImage {
        var out = lightmill_raw_image()
        let rc = file.withUnsafeFileSystemRepresentation { path in
            lightmill_libraw_decode_file(path, halfSize ? 1 : 0, &out)
        }
        return try finish(&out, rc, reconstructHighlights: reconstructHighlights)
    }

    public static func decode(data: Data, halfSize: Bool = false, reconstructHighlights: Bool = true) throws -> RawImage {
        var out = lightmill_raw_image()
        let rc = data.withUnsafeBytes { lightmill_libraw_decode_buffer($0.baseAddress, data.count, halfSize ? 1 : 0, &out) }
        return try finish(&out, rc, reconstructHighlights: reconstructHighlights)
    }

    static func string<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    static func finish(_ out: inout lightmill_raw_image, _ rc: Int32, reconstructHighlights: Bool) throws -> RawImage {
        defer { lightmill_libraw_free(&out) }
        guard rc == 0, let px = out.pixels else {
            let why = string(out.error)
            throw Failure(description: why.isEmpty ? "LibRaw couldn't decode this file (\(rc))" : why)
        }
        let count = Int(out.width) * Int(out.height) * 4
        var image = ImageBuffer(width: Int(out.width), height: Int(out.height),
                                pixels: Array(UnsafeBufferPointer(start: px, count: count)))
        var highlights: HighlightReconstruction.Result?
        var rawLevels: RawLevels?
        if out.camera_space != 0 {
            let clip = SIMD3(out.clip.0, out.clip.1, out.clip.2)
            rawLevels = RawLevels.measure(image.pixels, clip: clip)
            if reconstructHighlights {
                highlights = HighlightReconstruction.reconstruct(&image, clip: clip)
            } else {
                // What LibRaw's own clipping does: every channel at the first one's level.
                let white = SIMD3<Float>(repeating: clip.min())
                image.mapRGB { $0.replacing(with: white, where: $0 .> white) }
            }
            let m = out.camera_to_rec2020
            let toRec2020 = Mat3(SIMD3(m.0.0, m.0.1, m.0.2), SIMD3(m.1.0, m.1.1, m.1.2), SIMD3(m.2.0, m.2.1, m.2.2))
            let exposure = out.exposure
            image.mapRGB { toRec2020 * $0 * exposure }
        } else if out.exposure != 1 {
            // A DNG's baseline exposure, on LibRaw's own Rec.2020.
            let exposure = out.exposure
            image.mapRGB { $0 * exposure }
        }
        var context = RenderContext(scale: 1, fileOrientation: orientation(libRawFlip: Int(out.flip)))
        if out.has_as_shot != 0 {
            let srgb = SIMD3<Float>(out.as_shot_srgb.0, out.as_shot_srgb.1, out.as_shot_srgb.2)
            let xyz = RGBSpace.sRGB.toXYZ * srgb
            let sum = Double(xyz.sum())
            if sum > 0 { context.asShotIlluminant = SIMD2(Double(xyz.x) / sum, Double(xyz.y) / sum) }
        }
        context.scale = Float(out.width) / Float(max(out.full_width, 1))
        context.highlightPreservation = out.highlight_preservation
        context.exposureBias = out.exposure_bias
        context.rawLevels = rawLevels
        context.isGray = out.monochrome != 0
        if out.camera_space != 0 {
            // Measured here, on the decode at its own size, and carried with the photo
            // (proxies included), so every render of it denoises alike.
            context.noise = DenoiseModule.estimate(image, scale: context.scale)
        }
        context.camera = CameraInfo(make: string(out.make), model: string(out.model), lens: string(out.lens),
                                    focalLength: out.focal_length, aperture: out.aperture)
        return RawImage(image: image, context: context, fullWidth: Int(out.full_width), fullHeight: Int(out.full_height),
                        make: string(out.make), model: string(out.model), lens: string(out.lens),
                        iso: out.iso, exposureTime: out.shutter, aperture: out.aperture, focalLength: out.focal_length,
                        captureTime: out.timestamp > 0 ? Date(timeIntervalSince1970: TimeInterval(out.timestamp)) : nil,
                        highlights: highlights)
    }

    /// LibRaw's own development of a raw (camera white balance, LibRaw's colour matrix,
    /// sRGB, upright), for checking a camera. Lightmill never shows it: comparing it with
    /// Lightmill's render tells whether a problem is LibRaw's or Lightmill's.
    public struct Reference: Sendable {
        public var width: Int, height: Int
        /// 8-bit sRGB, 3 bytes a pixel, top row first.
        public var rgb: [UInt8]
        /// LibRaw has no colour matrix for the camera, so its colours are wrong.
        public var noColourMatrix: Bool
        public var isDNG: Bool
        public var make: String, model: String
    }

    public static func developReference(file: URL, halfSize: Bool = false) throws -> Reference {
        var out = lightmill_libraw_reference()
        let rc = file.withUnsafeFileSystemRepresentation { lightmill_libraw_develop_reference($0, halfSize ? 1 : 0, &out) }
        defer { lightmill_libraw_reference_free(&out) }
        guard rc == 0, let rgb = out.rgb else { throw Failure(description: string(out.error)) }
        let n = Int(out.width) * Int(out.height) * 3
        return Reference(width: Int(out.width), height: Int(out.height),
                         rgb: Array(UnsafeBufferPointer(start: rgb, count: n)),
                         noColourMatrix: out.no_colour_matrix != 0, isDNG: out.dng_version != 0,
                         make: string(out.make), model: string(out.model))
    }

    /// What LibRaw makes of a raw from its headers, without decoding it (fast: no pixels
    /// are read). Throws when LibRaw can't open the file.
    public static func identify(file: URL) throws -> RawIdentity {
        try headers(file: file).identity
    }

    /// What LibRaw reads from a raw's headers, without decoding it.
    public struct Headers: Sendable, Equatable {
        public var identity: RawIdentity
        /// Size of a full (not half-size) decode.
        public var fullWidth: Int
        public var fullHeight: Int
        /// Darktable orientation bits, as `RenderContext.fileOrientation`.
        public var orientation: Int32
        /// The camera's exposure compensation, in EV (0 when the file has none).
        public var exposureBias: Float
        /// Whether the file records one (0 EV included).
        public var hasExposureBias: Bool
        /// The EXIF's own Make and Model, as the file spells them; nil when absent.
        /// (`identity` has LibRaw's normalized names.)
        public var exifMake: String?
        public var exifModel: String?
        /// EXIF DateTimeOriginal as written ("2025:01:12 15:04:05"): wall-clock time.
        public var dateTimeOriginal: String?
        /// The lens, from the EXIF or maker notes; nil when unknown.
        public var lens: String?
    }

    /// The same as `identify`, with the rest of what the headers say. Throws when LibRaw
    /// can't open the file.
    public static func headers(file: URL) throws -> Headers {
        var out = lightmill_libraw_identity()
        let rc = file.withUnsafeFileSystemRepresentation { lightmill_libraw_identify($0, &out) }
        guard rc == 0 else { throw Failure(description: string(out.error)) }
        let identity = RawIdentity(make: string(out.make), model: string(out.model), decoder: string(out.decoder),
                                   filters: out.filters, colors: Int(out.colors))
        func text<T>(_ tuple: T) -> String? { let s = string(tuple); return s.isEmpty ? nil : s }
        return Headers(identity: identity, fullWidth: Int(out.full_width), fullHeight: Int(out.full_height),
                       orientation: orientation(libRawFlip: Int(out.flip)), exposureBias: out.exposure_bias,
                       hasExposureBias: out.has_exposure_bias != 0,
                       exifMake: text(out.exif_make), exifModel: text(out.exif_model),
                       dateTimeOriginal: text(out.date_time_original), lens: text(out.lens))
    }

    /// The cameras LibRaw lists as supported, as it names them ("Canon EOS R5").
    public static var cameraList: [String] {
        var count: Int32 = 0
        guard let list = lightmill_libraw_camera_list(&count) else { return [] }
        return (0..<Int(count)).compactMap { list[$0].map { String(cString: $0) } }
    }

    /// darktable orientation bits for LibRaw's `flip`. LibRaw (from dcraw) maps the TIFF
    /// orientation tag to flip with "50132467"[tag & 7]; this undoes that and reuses the
    /// EXIF mapping.
    public static func orientation(libRawFlip flip: Int) -> Int32 {
        let tiff: [Int: Int] = [0: 1, 1: 2, 3: 3, 2: 4, 4: 5, 6: 6, 7: 7, 5: 8]
        return FlipModule.orientation(exif: tiff[flip] ?? 1)
    }
}
