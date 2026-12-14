import Foundation

/// What a module needs to know about the image and the render, beyond its own settings.
public struct RenderContext: Sendable {
    /// Rendered pixels per full-resolution pixel. Spatial modules scale their radii by it,
    /// so a preview looks like the export.
    public var scale: Float
    /// Exposure compensation the camera recorded, in EV.
    public var exposureBias: Float
    /// How far the camera underexposed to protect highlights, in EV, for its own
    /// processing to brighten back (Canon's Auto Lighting Optimizer, Fujifilm's DR200 and
    /// DR400). Exposure adds it back when "compensate highlight preservation" is on.
    public var highlightPreservation: Float = 0
    /// The raw's histogram, for exposure's automatic (deflicker) mode. Nil for photos
    /// developed elsewhere and proxies from before decoder revision 3.
    public var rawLevels: RawLevels?
    /// The orientation stored in the file, as darktable orientation bits.
    public var fileOrientation: Int32
    /// The scene illuminant the camera recorded, if known.
    public var asShotIlluminant: SIMD2<Double>?
    /// The whole photo's long edge in this buffer's pixels, when the buffer is only part
    /// of it (a zoomed-in region). Spatial modules size their filters from it, so a region
    /// looks exactly like the same part of a whole render. Nil: the buffer is the whole photo.
    public var wholeImageLongEdge: Float?
    /// The same after Crop, for spatial modules that run after it (local contrast): in a
    /// region render Crop is off, so they can't tell from the buffer. Nil: the buffer is
    /// what they'd see in a whole render.
    public var wholeCroppedLongEdge: Float?
    /// The brightest value the display can show, relative to SDR white (1). Above 1 on an
    /// HDR (EDR) screen: tone mapping then lets highlights go up to it, while mid-grey stays
    /// where it is. Exports use 1.
    public var displayPeak: Float = 1
    /// The input is scene-referred: a raw, light as the sensor recorded it, which needs
    /// tone mapping to be seen. False for photos developed elsewhere (JPEG, HEIC, PNG,
    /// TIFF), which are display-referred already: an edit without tone mapping leaves them
    /// as they are, as darktable does, rather than tone-mapping them a second time.
    public var sceneReferred = true
    /// The camera and lens, from the file's metadata, for choosing a lens profile.
    public var camera: CameraInfo?
    /// The photo's noise, measured from the pipeline's input (`DenoiseModule.estimate`).
    /// The renderers fill it in when the edit denoises, so a denoise that runs after
    /// other modules still sees the decoded photo's noise, and the GPU needn't measure.
    public var noise: NoiseProfile?

    public init(scale: Float = 1, exposureBias: Float = 0, fileOrientation: Int32 = 0,
                asShotIlluminant: SIMD2<Double>? = nil) {
        self.scale = scale
        self.exposureBias = exposureBias
        self.fileOrientation = fileOrientation
        self.asShotIlluminant = asShotIlluminant
    }

    /// A copy with `change` applied.
    public func with(_ change: (inout RenderContext) -> Void) -> RenderContext {
        var copy = self
        change(&copy)
        return copy
    }
}

/// A processing module Lightmill implements, with a parameter struct that's binary
/// compatible with darktable's module of the same name.
///
/// Implementations aim to match darktable's intent, not its output bit for bit.
/// What a photo's metadata says about how it was taken.
public struct CameraInfo: Sendable, Hashable, Codable {
    public var make: String
    public var model: String
    public var lens: String
    /// Millimetres and f-number; 0 when unknown.
    public var focalLength: Float
    public var aperture: Float

    public init(make: String, model: String, lens: String, focalLength: Float, aperture: Float) {
        self.make = make; self.model = model; self.lens = lens; self.focalLength = focalLength; self.aperture = aperture
    }
}

public protocol EditModule: Sendable, Equatable {
    /// darktable's operation name, e.g. "exposure".
    static var operation: String { get }
    /// The darktable params version this struct matches.
    static var version: Int32 { get }
    /// Name shown in Lightmill.
    static var displayName: String { get }

    /// Default settings.
    init()
    /// Decodes a darktable params blob.
    init(darktable blob: Data, version: Int32) throws
    /// Encodes as a darktable params blob at `Self.version`.
    func darktableBlob() -> Data
    /// The version written into XMP sidecars: the newest that darktable's latest
    /// release reads. darktable upgrades older versions but can't read newer ones, so
    /// when Lightmill follows darktable's development branch, sidecars stay a version behind.
    static var sidecarVersion: Int32 { get }
    /// Encodes as a darktable params blob at `version`, or nil if Lightmill can't write it.
    func darktableBlob(version: Int32) -> Data?
    /// Applies the module to `image` in place. Geometric modules may change its size.
    func process(_ image: inout ImageBuffer, context: RenderContext)
    /// Settings in use that Lightmill doesn't render yet. Shown to the user so they know the
    /// result differs from darktable.
    var unsupportedFeatures: [String] { get }
    /// Pixels the module looks around each pixel (see the default below).
    func reach(longEdge: Float) -> Int
}

public extension EditModule {
    var unsupportedFeatures: [String] { [] }

    static var sidecarVersion: Int32 { version }

    func darktableBlob(version: Int32) -> Data? { version == Self.version ? darktableBlob() : nil }

    /// How far, in pixels of a buffer whose whole-photo long edge is `longEdge`, the
    /// module looks around each pixel. 0 for per-pixel modules. Rendering a region adds
    /// this much margin, so filters see the same neighbours they would in a whole render.
    func reach(longEdge: Float) -> Int { 0 }

    /// A history item for these settings.
    func historyItem(enabled: Bool = true, multiPriority: Int32 = 0, carryingOver previous: HistoryItem? = nil) -> HistoryItem {
        HistoryItem(operation: Self.operation, moduleVersion: Self.version, enabled: enabled, params: darktableBlob(),
                    blendVersion: previous?.blendVersion ?? BlendSettings.currentVersion,
                    blendParams: previous?.blendParams ?? Data(),
                    multiPriority: multiPriority, multiName: previous?.multiName ?? "",
                    multiNameHandEdited: previous?.multiNameHandEdited ?? false)
    }
}

public enum ModuleDecodeError: Error, Equatable, CustomStringConvertible {
    case unsupportedVersion(operation: String, found: Int32, supported: Int32)
    case malformed(operation: String, detail: String)

    public var description: String {
        switch self {
        case let .unsupportedVersion(op, found, supported):
            return found > supported
                ? localized("\(op) v\(found) is from a newer darktable than Lightmill knows (it reads up to v\(supported))")
                : localized("\(op) v\(found) is older than Lightmill reads (v\(supported)); open the image in darktable once to upgrade it")
        case let .malformed(op, detail):
            return localized("\(op) settings are damaged: \(detail)")
        }
    }
}

/// The modules Lightmill implements.
public enum ModuleRegistry {
    public static let all: [any EditModule.Type] = [
        DenoiseModule.self,
        LensModule.self,
        RotatePerspectiveModule.self,
        FlipModule.self,
        ExposureModule.self,
        ToneEqualizerModule.self,
        CropModule.self,
        ColorCalibrationModule.self,
        ColorBalanceRGBModule.self,
        ColorEqualizerModule.self,
        SigmoidModule.self,
        LocalContrastModule.self,
        SharpenModule.self,
    ]

    static let byOperation: [String: any EditModule.Type] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.operation, $0) })

    public static func type(for operation: String) -> (any EditModule.Type)? { byOperation[operation] }

    public static func decode(_ item: HistoryItem) throws -> (any EditModule)? {
        guard let type = byOperation[item.operation] else { return nil }
        return try type.init(darktable: item.params, version: item.moduleVersion)
    }

    /// Operations Lightmill's raw decoder takes care of (or that only matter to darktable's
    /// own display). They're kept in the history but not reported as missing.
    ///
    /// Only what Lightmill's decoder really does, or what doesn't affect Lightmill's output:
    /// lens correction, denoising, hot pixels and chromatic aberration aren't done, so
    /// they're reported as missing like any other module. `temperature` and `highlights`
    /// are checked (`decoderNote`): Lightmill matches them only in some settings.
    public static let handledByDecoder: Set<String> = [
        "rawprepare", "demosaic", "colorin", "colorout", "gamma", "temperature", "highlights",
        "dither", "finalscale", "mask_manager", "overexposed", "rawoverexposed",
    ]

    /// Where a module the decoder stands in for is set differently from what the decoder
    /// does, what the user should know.
    static func decoderNote(_ item: HistoryItem) -> RenderNote? {
        var r = BlobReader(item.params, op: item.operation)
        switch item.operation {
        case "temperature":
            // v4 ends with how the white balance was chosen; 3 and 4 are "camera
            // reference" (D65 neutral), which is what Lightmill's decoder delivers, leaving
            // white balance to color calibration. Anything else balances here.
            let preset = item.moduleVersion >= 4 && item.params.count >= 20
                ? Int32(littleEndian: item.params.subdata(in: 16..<20).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
                : -1
            guard preset != 3 && preset != 4 else { return nil }
            return RenderNote(instance: item.instance, kind: .partial,
                              detail: localized("white balance in the legacy white balance module isn't applied; Lightmill starts from camera reference"))
        case "highlights":
            // Lightmill's decoder rebuilds clipped channels the way darktable's default,
            // "inpaint opposed" (mode 5), is described (`HighlightReconstruction`), at
            // its default clipping threshold. v2 and later have the threshold at byte 16.
            let mode = (try? r.i32()) ?? -1
            var threshold: Float = 1
            if item.moduleVersion >= 2, item.params.count >= 20 {
                threshold = Float(bitPattern: UInt32(littleEndian: item.params.subdata(in: 16..<20).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
            }
            switch mode {
            case 5 where abs(threshold - 1) < 0.01: return nil
            case 5: return RenderNote(instance: item.instance, kind: .partial,
                                      detail: localized("highlight reconstruction uses the default clipping threshold, not \(String(format: "%.2f", threshold))"))
            case 0: return RenderNote(instance: item.instance, kind: .partial,
                                      detail: localized("highlights were clipped in darktable; Lightmill rebuilds them"))
            default: return RenderNote(instance: item.instance, kind: .substituted,
                                       detail: localized("highlights are rebuilt Lightmill's way (like darktable's inpaint opposed), not with this method"))
            }
        default:
            return nil
        }
    }

    /// Display transforms: if an edit has none Lightmill can render, it adds a default one so
    /// the image doesn't come out as raw scene light.
    public static let displayTransforms: Set<String> = ["sigmoid", "filmicrgb", "filmic", "agx", "basecurve"]
}

/// The part of darktable's blend params Lightmill understands (the first five fields of
/// `dt_develop_blend_params_t`).
public struct BlendSettings: Equatable, Sendable {
    public static let currentVersion: Int32 = 15

    public struct MaskMode: OptionSet, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let enabled = MaskMode(rawValue: 1)
        public static let drawn = MaskMode(rawValue: 1 << 1)
        public static let parametric = MaskMode(rawValue: 1 << 2)
        public static let raster = MaskMode(rawValue: 1 << 3)
    }

    public var maskMode: MaskMode
    public var blendMode: UInt32
    public var opacity: Float

    public init?(darktable blob: Data) {
        guard blob.count >= 20 else { return nil }
        var r = BlobReader(blob, op: "blend")
        guard let mode = try? r.u32(), (try? r.i32()) != nil, let blend = try? r.u32(),
              (try? r.f32()) != nil, let opacity = try? r.f32() else { return nil }
        maskMode = MaskMode(rawValue: mode)
        blendMode = blend
        self.opacity = opacity
    }

    static let normalModes: Set<UInt32> = [0x18, 0x19] // normal, normal bounded

    /// The uniform opacity Lightmill can apply, or nil if the module renders at full strength.
    /// `unsupported` describes blending it can't do yet.
    public func uniformOpacity() -> (opacity: Float?, unsupported: String?) {
        guard maskMode.contains(.enabled) else { return (nil, nil) }
        var problems: [String] = []
        if !maskMode.intersection([.drawn, .parametric, .raster]).isEmpty { problems.append("masks") }
        if !Self.normalModes.contains(blendMode & 0xFF) { problems.append("blend mode") }
        let factor = clamp(opacity / 100, 0, 1)
        return (factor < 1 ? factor : nil, problems.isEmpty ? nil : problems.joined(separator: " and "))
    }
}
