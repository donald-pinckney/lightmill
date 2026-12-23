import Foundation

/// What a module needs to know about the image and the render, beyond its own settings.
public struct RenderContext: Hashable, Sendable {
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
    /// The part of the photo as decoded that the render starts from, for masks drawn on it: less
    /// than all of it for a zoomed-in region.
    public var photoPart = NormalizedRect.full
    /// Set for a small copy of the photo made of single pixels (`SmallCopy`): the scale they were
    /// taken at. They have as much noise as at that scale, while an ordinary picture as small as
    /// the copy would have less.
    package var pixelScale: Float?
    /// The input is scene-referred: a raw, light as the sensor recorded it, which needs
    /// tone mapping to be seen. False for photos developed elsewhere (JPEG, HEIC, PNG,
    /// TIFF), which are display-referred already: an edit without tone mapping leaves them
    /// as they are, as darktable does, rather than tone-mapping them a second time.
    public var sceneReferred = true
    /// The photo is gray, because its file has only one channel: a raw from a sensor without
    /// color filters, or a grayscale JPEG or TIFF. That channel is all three of the buffer's.
    /// A black-and-white photo saved in color is a color photo.
    public var isGray = false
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

/// Something that changes the picture: a tool's settings and what they do, or a step the
/// pipeline makes itself (`WarpChain`).
///
/// Implementations aim to match darktable's intent, not its output bit for bit.
public protocol EditModule: Sendable, Hashable {
    /// Name shown in Lightmill.
    static var displayName: String { get }

    /// Default settings.
    init()
    /// Applies the module to `image` in place. Geometric modules may change its size.
    func process(_ image: inout ImageBuffer, context: RenderContext)
    /// Settings in use that Lightmill doesn't render yet. Shown to the user so they know the
    /// result differs from darktable.
    var unsupportedFeatures: [String] { get }
    /// Pixels the module looks around each pixel (see the default below).
    func reach(longEdge: Float) -> Int
    /// What it is on a gray picture: without what only changes color, and nil if that's all
    /// it does. The same as on any other, unless the module says so.
    func onGray() -> Self?
}

public extension EditModule {
    var unsupportedFeatures: [String] { [] }

    /// How far, in pixels of a buffer whose whole-photo long edge is `longEdge`, the
    /// module looks around each pixel. 0 for per-pixel modules. Rendering a region adds
    /// this much margin, so filters see the same neighbours they would in a whole render.
    func reach(longEdge: Float) -> Int { 0 }

    func onGray() -> Self? { self }
}
