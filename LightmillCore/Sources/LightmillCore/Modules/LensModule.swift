import Foundation

/// Lens correction: distortion, lateral chromatic aberration and vignetting, from the
/// lens's lensfun profile. Like darktable's, the settings name the camera and lens
/// (lensfun's names) and the focal length, aperture and focus distance, and the profile is
/// looked up when rendering (`LensProfiles`).
public struct LensModule: WarpModule, Tool, Hashable {
    public static let displayName = localized("Lens Correction", comment: "A module (editing tool)")

    /// 0 embedded metadata, 1 lensfun, 2 only manual vignette.
    public var method: Int32 = 1
    /// Bits: 1 TCA, 2 vignetting, 4 distortion.
    public var corrections: Int32 = 7
    /// 0 correct, 1 distort (apply the lens's distortion instead).
    public var inverse: Int32 = 0
    public var scale: Float = 1
    /// The camera's crop factor.
    public var cropFactor: Float = 1
    public var focalLength: Float = 0
    public var aperture: Float = 0
    /// Focus distance, metres (1000 for "far").
    public var distance: Float = 1000
    /// 1 rectilinear; other lens geometries aren't converted.
    public var targetGeometry: Int32 = 1
    public var camera = ""
    public var lens = ""
    public var tcaOverride = false
    public var tcaRed: Float = 1
    public var tcaBlue: Float = 1
    /// The rest (embedded-metadata fine tuning, the manual vignette), kept as they are.
    public var tail = LensModule.defaultTail
    /// Zoom just enough to fill the frame, worked out when rendering, instead of `scale`:
    /// for settings taken from the photo (`forPhoto`), whose stored scale was for another
    /// lens. Not stored.
    public var fitsFrame = false

    public init() {}

    public static let tool = ToolID.lensCorrection
    /// Not stored: darktable's other methods (the file's own metadata, a manual vignette)
    /// and its distort mode, which are written as no corrections, as that's what Lightmill
    /// does for them; and the lens geometry it can convert to.
    public static let format: [ToolSetting<Self>] = [
        .flag("distortion", \.[corrects: 4]),
        .flag("vignetting", \.[corrects: 2]),
        .flag("chromatic_aberration", \.[corrects: 1]),
        .number("zoom", \.scale),
        .flag("lens_from_photo", \.usesPhotosLens),
        .text("camera", \.camera),
        .text("lens", \.lens),
        .number("crop_factor", \.cropFactor),
        .number("focal_length", \.focalLength),
        .number("aperture", \.aperture),
        .number("focus_distance", \.distance),
        .flag("manual_chromatic_aberration.enabled", \.tcaOverride),
        .number("manual_chromatic_aberration.red", \.tcaRed),
        .number("manual_chromatic_aberration.blue", \.tcaBlue),
    ]

    /// Whether it does one of the `corrections`.
    private subscript(corrects bit: Int32) -> Bool {
        get { method == 1 && inverse == 0 && corrections & bit != 0 }
        set { corrections = newValue ? corrections | bit : corrections & ~bit }
    }

    /// The camera, lens, focal length and aperture are the photo's own, not the ones here.
    private var usesPhotosLens: Bool {
        get { !hasBeenSet }
        set { hasBeenSet = !newValue }
    }

    /// Settings for a photo of this size: its camera and lens found in the database, all
    /// corrections on, zoomed just enough to fill the frame. The zoom is stored, as
    /// darktable stores its automatic scale, so the edit's sidecar renders the same there.
    public init?(camera info: CameraInfo, width: Int, height: Int, database db: LensDatabase) {
        let cam = db.camera(maker: info.make, model: info.model)
        guard let lens = db.lens(named: info.lens, camera: cam, focal: Double(info.focalLength)) else { return nil }
        camera = cam?.model ?? info.model
        self.lens = lens.model
        // A camera the database doesn't know: most likely the size its lens was measured on.
        cropFactor = Float(cam?.cropFactor ?? lens.cropFactor)
        focalLength = info.focalLength
        aperture = info.aperture
        scale = fillingScale(width: width, height: height, database: db) ?? 1
    }

    /// The same for a decoded photo; nil too when it doesn't say what took it.
    public init?(photo: DecodedPhoto, database db: LensDatabase) {
        guard let camera = photo.context.camera else { return nil }
        self.init(camera: camera, width: photo.fullWidth, height: photo.fullHeight, database: db)
    }

    /// The least `scale` at which these corrections fill a photo of this size, at least 1;
    /// nil without a profile.
    func fillingScale(width: Int, height: Int, database db: LensDatabase?) -> Float? {
        guard let need = correction(in: db)?.autoScale(width: width, height: height, distortion: does.distortion, tca: does.tca)
        else { return nil }
        let scale = Float(need)
        return Double(scale) < need ? scale.nextUp : scale
    }

    /// These settings with other corrections on (`corrections`), for a photo of this size,
    /// still filling the frame: each correction needs its own zoom. A zoom that was chosen
    /// (more than was needed, or less than 1, in darktable) is kept, or raised if it no
    /// longer fills the frame.
    public func correcting(_ corrections: Int32, width: Int, height: Int,
                           database db: LensDatabase? = LensProfiles.shared.database) -> LensModule {
        var m = self
        m.corrections = corrections
        guard scale >= 1, let before = fillingScale(width: width, height: height, database: db),
              let now = m.fillingScale(width: width, height: height, database: db) else { return m }
        // darktable's automatic scale is a little more than needed.
        m.scale = scale <= before * 1.005 ? now : max(scale, now)
        return m
    }

    /// These settings for `info`'s photo when they weren't set for it: its own camera,
    /// lens, focal length and aperture, the rest (which corrections, scale, mode) as they
    /// are. A lens the database doesn't know gets no correction, as in darktable.
    public func forPhoto(_ info: CameraInfo, database db: LensDatabase) -> LensModule {
        var m = self
        let cam = db.camera(maker: info.make, model: info.model)
        let lens = db.lens(named: info.lens, camera: cam, focal: Double(info.focalLength))
        m.camera = cam?.model ?? info.model
        m.cropFactor = Float(cam?.cropFactor ?? lens?.cropFactor ?? 1)
        m.focalLength = info.focalLength
        m.aperture = info.aperture
        m.lens = lens?.model ?? ""
        // darktable fits the zoom to this lens too (measured: its renders fill the frame
        // where the stored scale would leave edges empty).
        m.fitsFrame = true
        return m
    }

    /// These settings, or what they are for the photo if they leave the lens to it.
    func forPhoto(_ camera: CameraInfo?) -> LensModule {
        guard !hasBeenSet, let camera, let db = LensProfiles.shared.database else { return self }
        return forPhoto(camera, database: db)
    }

    /// Without chromatic aberration's correction: it moves red and blue against green, which
    /// would put colored edges into a gray picture.
    public func onGray() -> Self? {
        var m = self
        m.corrections &= ~1
        return m.corrections == 0 ? nil : m
    }

    // MARK: Profile

    /// The profile at this photo's settings, from the database in use; nil if there's no
    /// database yet or it has no profile for the lens.
    public func correction(in db: LensDatabase? = LensProfiles.shared.database) -> LensCorrection? {
        guard method == 1, let db else { return nil }
        let cam = db.camera(maker: "", model: camera)
        guard let profile = db.lens(named: lens, camera: cam) else { return nil }
        let crop = cropFactor > 0 ? Double(cropFactor) : (cam?.cropFactor ?? profile.cropFactor)
        var c = LensCorrection(profile: profile, cameraCrop: crop, focal: Double(focalLength),
                               aperture: Double(aperture), distance: Double(distance))
        if tcaOverride { c = c.overridingTCA(red: Double(tcaRed), blue: Double(tcaBlue)) }
        return c
    }

    public var unsupportedFeatures: [String] {
        var notes: [String] = []
        switch method {
        case 0: notes.append(localized("lens correction from the file's own metadata isn't read yet", comment: "Part of a note about a darktable edit"))
        case 2: notes.append(localized("the manual vignette", comment: "Part of a note about a darktable edit"))
        default:
            if LensProfiles.shared.database == nil {
                notes.append(localized("lens profiles haven't been downloaded yet", comment: "Part of a note about a darktable edit"))
            } else if correction() == nil {
                notes.append(localized("no lens profile for \(lens.isEmpty ? "this lens" : lens)", comment: "Part of a note about a darktable edit"))
            }
        }
        if inverse == 1 { notes.append(localized("distort mode", comment: "Part of a note about a darktable edit")) }
        if targetGeometry != 1 { notes.append(localized("conversion to another lens geometry", comment: "Part of a note about a darktable edit")) }
        return notes
    }

    var does: (distortion: Bool, tca: Bool, vignetting: Bool) {
        (corrections & 4 != 0, corrections & 1 != 0, corrections & 2 != 0)
    }

    // MARK: Pixels

    public func outputSize(inputWidth: Int, inputHeight: Int) -> (width: Int, height: Int) { (inputWidth, inputHeight) }

    public func inputPoint(x: Double, y: Double, inputWidth: Int, inputHeight: Int) -> (x: Double, y: Double) {
        warp(inputWidth: inputWidth, inputHeight: inputHeight)?(WarpSample((x, y))).green ?? (x, y)
    }

    /// Output sample → where it comes from, or nil when nothing changes.
    func warp(inputWidth w: Int, inputHeight h: Int, correction: LensCorrection? = nil) -> (@Sendable (WarpSample) -> WarpSample)? {
        guard inverse == 0, let c = correction ?? self.correction() else { return nil }
        let (d, t, v) = does
        guard d || (t && c.tca != nil) || (v && c.vignetting != nil) else { return nil }
        let f = c.frame(width: w, height: h, scale: fitsFrame ? c.autoScale(width: w, height: h, distortion: d, tca: t) : Double(scale))
        return { s in
            let same = s.red == s.green && s.blue == s.green
            let g = c.sample(x: s.green.x, y: s.green.y, frame: f, distortion: d, tca: t, vignetting: v)
            if same { return WarpSample(red: g.red, green: g.green, blue: g.blue, gain: s.gain * g.gain) }
            let r = c.sample(x: s.red.x, y: s.red.y, frame: f, distortion: d, tca: t, vignetting: false).red
            let b = c.sample(x: s.blue.x, y: s.blue.y, frame: f, distortion: d, tca: t, vignetting: false).blue
            return WarpSample(red: r, green: g.green, blue: b, gain: s.gain * g.gain)
        }
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        guard let map = warp(inputWidth: image.width, inputHeight: image.height) else { return }
        image = image.warped(width: image.width, height: image.height) { x, y in map(WarpSample((x, y))) }
    }
}

private func == (a: (x: Double, y: Double), b: (x: Double, y: Double)) -> Bool { a.x == b.x && a.y == b.y }
