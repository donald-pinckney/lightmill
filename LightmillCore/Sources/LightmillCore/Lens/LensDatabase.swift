import Foundation

/// A lens's measured corrections, as lensfun's database describes them (its XML format,
/// versions 1 and 2): distortion, lateral chromatic aberration (TCA) and vignetting, each
/// calibrated at some focal lengths (and, for vignetting, apertures and distances).
///
/// Lightmill doesn't ship lensfun's data: it's downloaded from lensfun's own site when a
/// photo needs it (see `LensProfileUpdater`).
public struct LensProfile: Sendable, Hashable {
    public var maker: String
    public var model: String
    public var mounts: [String]
    /// The crop factor of the camera the calibration was made with.
    public var cropFactor: Double
    /// That camera's aspect ratio (long side over short).
    public var aspectRatio: Double
    /// "rectilinear", "fisheye", …
    public var type: String
    /// The optical centre's offset, in units where the shorter side is 2.
    public var centerX: Double, centerY: Double
    public var distortion: [Distortion]
    public var tca: [TCA]
    public var vignetting: [Vignetting]

    /// The distortion at one focal length, as a polynomial `r_d / r_u = Σ cᵢ rᵢ` (i = 0…4)
    /// in the undistorted radius: ptlens `(1−a−b−c, c, b, a, 0)`, poly3 `(1−k₁, 0, k₁, 0,
    /// 0)`, poly5 `(1, 0, k₁, 0, k₂)`. Being linear in its coefficients, mixed models
    /// interpolate directly.
    public struct Distortion: Sendable, Hashable {
        public var focal: Double
        public var factor: [Double]
    }

    /// Lateral chromatic aberration at one focal length: red's and blue's radius scale
    /// relative to green, `v + c·r + b·r²` (linear: `k`).
    public struct TCA: Sendable, Hashable {
        public var focal: Double
        public var red: [Double]
        public var blue: [Double]
    }

    /// Vignetting (the "pa" model): brightness falls as `1 + k₁r² + k₂r⁴ + k₃r⁶`.
    public struct Vignetting: Sendable, Hashable {
        public var focal, aperture, distance: Double
        public var k: [Double]
    }

    /// The focal range written in the model name ("18-45mm" → 18…45), if any.
    var namedFocalRange: ClosedRange<Double>? {
        let s = model.lowercased()
        guard let r = s.range(of: #"(\d+(\.\d+)?)(-(\d+(\.\d+)?))?\s*mm"#, options: .regularExpression) else { return nil }
        let nums = s[r].split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard let lo = nums.first else { return nil }
        return lo...max(lo, nums.count > 1 ? nums[1] : lo)
    }

    /// The focal lengths the calibrations cover, if any.
    var calibratedFocalRange: ClosedRange<Double>? {
        let focals = distortion.map(\.focal) + tca.map(\.focal) + vignetting.map(\.focal)
        guard let lo = focals.min(), let hi = focals.max() else { return nil }
        return lo...hi
    }
}

/// A camera body: what lensfun needs from it is its mount and crop factor.
public struct CameraProfile: Sendable, Hashable {
    public var maker: String
    public var model: String
    public var mount: String
    public var cropFactor: Double

    /// A camera with a fixed lens: lensfun gives each such lens a mount of its own, named
    /// from a small letter ("sonyRX100VI").
    var hasFixedLens: Bool { mount.first?.isLowercase ?? false }
}

/// lensfun's database, parsed.
public struct LensDatabase: Sendable {
    public var lenses: [LensProfile]
    public var cameras: [CameraProfile]
    /// Mount → the mounts its lenses also fit (lensfun's `<compat>`).
    public var compatible: [String: [String]]

    public init(lenses: [LensProfile] = [], cameras: [CameraProfile] = [], compatible: [String: [String]] = [:]) {
        self.lenses = lenses; self.cameras = cameras; self.compatible = compatible
    }

    /// Parses lensfun XML files (any number; mounts, cameras and lenses are gathered from
    /// all of them). Entries Lightmill can't use (the "acm" models) are left out.
    public init(xml files: [Data]) throws {
        self.init()
        for data in files {
            let root = try XMLTree.parse(data)
            guard root.name == "lensdatabase" else { continue }
            for e in root.elements {
                switch e.name {
                case "mount":
                    let name = e.first("name")?.text ?? ""
                    compatible[name, default: []] += e.elements.filter { $0.name == "compat" }.map(\.text)
                case "camera":
                    guard let model = Self.plain(e, "model"), let mount = e.first("mount")?.text else { continue }
                    cameras.append(CameraProfile(maker: Self.plain(e, "maker") ?? "", model: model, mount: mount,
                                                 cropFactor: Double(e.first("cropfactor")?.text ?? "") ?? 1))
                case "lens":
                    if let lens = Self.lens(e) { lenses.append(lens) }
                default: break
                }
            }
        }
    }

    /// An element's text without a `lang` attribute (lensfun's identifying name).
    static func plain(_ e: XElement, _ name: String) -> String? {
        let all = e.elements.filter { $0.name == name }
        return (all.first { $0[attribute: "lang"] == nil } ?? all.first)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func lens(_ e: XElement) -> LensProfile? {
        guard let model = plain(e, "model") else { return nil }
        var lens = LensProfile(maker: plain(e, "maker") ?? "", model: model,
                               mounts: e.elements.filter { $0.name == "mount" }.map(\.text),
                               cropFactor: Double(e.first("cropfactor")?.text ?? "") ?? 1,
                               aspectRatio: aspect(e.first("aspect-ratio")?.text) ?? 1.5,
                               type: e.first("type")?.text ?? "rectilinear",
                               centerX: Double(e.first("center")?[attribute: "x"] ?? "") ?? 0,
                               centerY: Double(e.first("center")?[attribute: "y"] ?? "") ?? 0,
                               distortion: [], tca: [], vignetting: [])
        guard let cal = e.first("calibration") else { return lens }
        func n(_ el: XElement, _ key: String, _ fallback: Double = 0) -> Double { Double(el[attribute: key] ?? "") ?? fallback }
        for c in cal.elements {
            let focal = n(c, "focal")
            switch (c.name, c[attribute: "model"]) {
            case ("distortion", "ptlens"?):
                let a = n(c, "a"), b = n(c, "b"), cc = n(c, "c")
                lens.distortion.append(.init(focal: focal, factor: [1 - a - b - cc, cc, b, a, 0]))
            case ("distortion", "poly3"?):
                let k1 = n(c, "k1")
                lens.distortion.append(.init(focal: focal, factor: [1 - k1, 0, k1, 0, 0]))
            case ("distortion", "poly5"?):
                lens.distortion.append(.init(focal: focal, factor: [1, 0, n(c, "k1"), 0, n(c, "k2")]))
            case ("tca", "linear"?):
                lens.tca.append(.init(focal: focal, red: [n(c, "kr", 1), 0, 0], blue: [n(c, "kb", 1), 0, 0]))
            case ("tca", "poly3"?):
                lens.tca.append(.init(focal: focal, red: [n(c, "vr", 1), n(c, "cr"), n(c, "br")],
                                      blue: [n(c, "vb", 1), n(c, "cb"), n(c, "bb")]))
            case ("vignetting", "pa"?):
                lens.vignetting.append(.init(focal: focal, aperture: n(c, "aperture"), distance: n(c, "distance", 1000),
                                             k: [n(c, "k1"), n(c, "k2"), n(c, "k3")]))
            default: break
            }
        }
        return lens
    }

    /// "1.5" or "3:2".
    static func aspect(_ s: String?) -> Double? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let parts = s.split(separator: ":").compactMap { Double($0) }
        if parts.count == 2, parts[1] != 0 { return parts[0] / parts[1] }
        return Double(s)
    }

    // MARK: Finding

    /// A camera by its EXIF make and model (case-insensitive).
    public func camera(maker: String, model: String) -> CameraProfile? {
        let m = model.lowercased(), mk = maker.lowercased()
        // lensfun mostly names cameras with the maker in front ("Canon EOS R50"), as
        // EXIF does; LibRaw drops it ("EOS R50"). Either finds the camera.
        let withMaker = mk.isEmpty || m.hasPrefix(mk + " ") ? m : mk + " " + m
        return cameras.first { $0.model.lowercased() == m && (mk.isEmpty || $0.maker.lowercased() == mk) }
            ?? cameras.first { $0.model.lowercased() == withMaker && (mk.isEmpty || $0.maker.lowercased() == mk) }
            ?? cameras.first { $0.model.lowercased() == m }
            // A maker named otherwise in the database ("Nikon Corporation"), with the short
            // name in the model ("Nikon D5300").
            ?? cameras.first { $0.model.lowercased() == withMaker }
    }

    /// The mounts a camera's lenses can have: its own and those it's compatible with. Not
    /// what those are compatible with in turn: nearly every mount takes "Generic" lenses,
    /// and that is listed as taking every mount's.
    func mounts(for camera: CameraProfile) -> Set<String> {
        Set([camera.mount] + (compatible[camera.mount] ?? []))
    }

    /// A lens by name: lensfun's own model name exactly (what darktable stores), or the
    /// name a camera writes in EXIF, matched by its words and numbers ("RF-S18-45mm
    /// F4.5-6.3 IS STM" finds "Canon RF-S 18-45mm F4.5-6.3 IS STM"). With a camera, only
    /// lenses that fit it are considered; with a focal length, only lenses that reach it.
    ///
    /// A camera with a fixed lens finds that lens whatever the name says. A name that
    /// doesn't have all of the database's words is matched by its focal lengths and
    /// apertures (`lens(described:)`). Nil when it could be more than one lens, or when the
    /// database only has another version of it ("FE 70-200mm F2.8 GM OSS II").
    public func lens(named name: String, camera: CameraProfile? = nil, focal: Double? = nil) -> LensProfile? {
        let mounts = camera.map(self.mounts(for:))
        let fits: (LensProfile) -> Bool = { lens in
            guard let mounts else { return true }
            return lens.mounts.isEmpty || lens.mounts.contains(where: mounts.contains)
        }
        let description = LensDescription(name)
        let lower = name.lowercased()
        // A photo's "35mm f/2" isn't the one lens the database happens to call just that;
        // a stored name (looked up without a focal length) is.
        let isName = focal == nil || !(description?.isBare ?? false)
        if isName, let exact = lenses.first(where: { $0.model.lowercased() == lower && fits($0) })
            ?? lenses.first(where: { $0.model.lowercased() == lower }) {
            return exact
        }
        if let camera, camera.hasFixedLens { return fixedLens(of: camera, focal: focal) }
        // Only focal lengths and apertures: any word match would be with a lens that
        // happens to have a bare name too.
        if let description, description.isBare { return lens(described: description, camera: camera, focal: focal, fits: fits) }
        let want = Self.tokens(name), version = Self.version(name)
        guard !want.isEmpty else { return nil }
        var best: (score: Double, lens: LensProfile)?
        for lens in lenses where fits(lens) {
            if let focal, focal > 0, let range = lens.namedFocalRange, !range.contains(focal) { continue }
            // An 18-200mm isn't the 18mm that has the same numbers in its name.
            if let description, let range = lens.namedFocalRange, range != description.focal { continue }
            // "EF 50mm f/1.8 MkII" is the camera's "EF50mm f/1.8 II": the version is compared.
            let have = Self.tokens(lens.model).subtracting(Self.tokens(lens.maker)).subtracting(["mk", "mark", "mkii", "mkiii"])
            guard !have.isEmpty else { continue }
            // Every word of the database's name (less its maker) must be in the EXIF name.
            guard have.isSubset(of: want), Self.version(lens.model) == version else { continue }
            let score = Double(have.count) / Double(want.count)
            if score > (best?.score ?? 0) { best = (score, lens) }
        }
        return best?.lens ?? description.flatMap { lens(described: $0, camera: camera, focal: focal, fits: fits) }
    }

    /// The lens of a camera that has only one, if the photo's focal length is one it's
    /// calibrated for. That's asked because a phone has several cameras under one name.
    private func fixedLens(of camera: CameraProfile, focal: Double?) -> LensProfile? {
        guard let focal, focal > 0 else { return nil }
        let own = lenses.filter { $0.mounts.contains(camera.mount) }
        // The lens as the camera has it: the others are with a converter, or close up
        // ("X100 & compatibles, with TCL-X100").
        let plain = own.filter { !$0.model.contains(",") }
        guard let lens = own.count == 1 ? own[0] : plain.count == 1 ? plain[0] : nil,
              let range = lens.calibratedFocalRange, focal >= range.lowerBound * 0.9, focal <= range.upperBound * 1.1
        else { return nil }
        return lens
    }

    /// The only lens with these focal lengths and apertures, and with the name's words
    /// ("LUMIX G VARIO 12-32/F3.5-5.6" is the "Lumix G Vario 12-32mm f/3.5-5.6 Asph. Mega
    /// OIS"). Nil when it could be another one, listed for this camera or not:
    /// - lenses by other makers count, whatever the name says about the lens's features
    ///   (a Sigma tells a Nikon it's a "G VR" lens);
    /// - so does a lens listed for another mount only, by a maker that has lenses for this
    ///   one: lensfun often has a Sigma or Tamron under one of the mounts it was sold in.
    private func lens(described d: LensDescription, camera: CameraProfile?, focal: Double?,
                      fits: (LensProfile) -> Bool) -> LensProfile? {
        // Without the camera's mount, focal lengths and apertures alone say too little.
        if d.words.isEmpty && camera == nil { return nil }
        // The focal length is rounded, and may be measured (a 140 mm zoom's 142 mm).
        if let focal, focal > 0, focal < d.focal.lowerBound * 0.95 || focal > d.focal.upperBound * 1.05 { return nil }
        let could = lenses.filter { lens in
            if let range = lens.namedFocalRange, range != d.focal { return false }
            let has = Self.tokens(lens.maker + " " + lens.model)
            return d.numbers.isSubset(of: Set(has.compactMap(Double.init))) && d.words.isSubset(of: has)
        }
        // One lens can have several entries (one for each sensor size it was measured on).
        guard let found = could.first(where: fits),
              could.allSatisfy({ $0.model.lowercased() == found.model.lowercased() || !(fits($0) || mayFit($0, camera)) })
        else { return nil }
        // Another version than the name says: the one it says isn't listed.
        guard Self.version(found.model) == d.version else { return nil }
        return found
    }

    /// Whether a lens not listed for a camera may exist for it all the same: its maker
    /// makes lenses for that mount, and isn't the camera's own maker, whose lenses for its
    /// other mounts are other lenses.
    private func mayFit(_ lens: LensProfile, _ camera: CameraProfile?) -> Bool {
        guard let camera else { return true }
        let maker = lens.maker.lowercased()
        if maker.isEmpty { return true }
        if camera.maker.lowercased().split(separator: " ").first == maker.split(separator: " ").first { return false }
        return lenses.contains { $0.maker.lowercased() == maker && $0.mounts.contains(camera.mount) }
    }

    /// Which version of a lens a name is for: 1 unless it says otherwise, as in "OSS II",
    /// "Mark II", "MK2" or Tamron's "G2". What follows a "+" is a converter's.
    static func version(_ name: String) -> Int {
        let words = words(String(name.prefix { $0 != "+" }))
        let numerals = ["ii": 2, "mkii": 2, "iii": 3, "mkiii": 3, "iv": 4]
        for (before, word) in zip([""] + words, words) {
            // Tamron's Di II and Di III are for smaller sensors and for mirrorless cameras.
            if let version = numerals[word], before != "di" { return version }
            if ["g", "mk", "mark"].contains(before), let version = Int(word), 2...3 ~= version { return version }
        }
        return 1
    }

    static func tokens(_ s: String) -> Set<String> { Set(words(s)) }

    /// Lowercased words, splitting letters from digits ("RF-S18-45mm" → rf, s, 18, 45, mm).
    private static func words(_ s: String) -> [String] {
        var out: [String] = []
        var current = "", kind = 0   // 1 letters, 2 digits
        func flush() { if !current.isEmpty { out.append(current) }; current = "" }
        for ch in s.lowercased() {
            let k = ch.isLetter ? 1 : (ch.isNumber || ch == ".") ? 2 : 0
            if k == 0 { flush(); kind = 0; continue }
            if k != kind { flush() }
            kind = k
            current.append(ch)
        }
        flush()
        return out.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }
    }
}

/// A lens name that says its focal lengths and apertures ("18-140mm f/3.5-5.6", "18.0-140.0
/// mm f/3.5-5.6G", "LUMIX G VARIO 12-32/F3.5-5.6"): what cameras write, and Lightmill when
/// the raw has no name (`CLibRaw`'s shim), for lenses they can't name.
struct LensDescription: Hashable {
    var focal: ClosedRange<Double>
    /// The focal lengths and apertures, each once.
    var numbers: Set<Double>
    /// The name's other words, without the letters cameras add for any maker's lens.
    var words: Set<String>
    var version: Int
    /// Nothing but focal lengths and apertures.
    var isBare: Bool

    init?(_ name: String) {
        let s = name.lowercased()
        let number = #"(\d+(?:\.\d+)?)"#
        let pattern = "\(number)(?:-\(number))?(?:\\s*mm\\s*/?|/)\\s*f\\s*/?\\s*\(number)(?:-\(number))?"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let whole = Range(match.range, in: s) else { return nil }
        let parts = (1...4).map { Range(match.range(at: $0), in: s).flatMap { Double(s[$0]) } }
        guard let short = parts[0], short > 0, let wide = parts[2] else { return nil }
        let long = parts[1] ?? short
        guard long >= short else { return nil }
        focal = short...long
        numbers = [short, long, wide, parts[3] ?? wide]
        // Nikon's: G, D and E lenses and VR, which other makers' lenses claim too.
        words = LensDatabase.tokens(s.replacingCharacters(in: whole, with: " ")).subtracting(["g", "d", "e", "vr", "mm", "f"])
        version = LensDatabase.version(name)
        isBare = words.isEmpty && whole.lowerBound == s.startIndex
    }
}

/// The lens database in use: set by the app once it's downloaded (or loaded from its
/// cache), read by Lens Correction when it renders.
public final class LensProfiles: @unchecked Sendable {
    public static let shared = LensProfiles()
    private let lock = NSLock()
    private var _database: LensDatabase?
    /// Bumped when the database changes, so renders that depend on it are redone.
    public private(set) var revision = 0

    public var database: LensDatabase? {
        get { lock.lock(); defer { lock.unlock() }; return _database }
        set { lock.lock(); _database = newValue; revision += 1; lock.unlock() }
    }
}
