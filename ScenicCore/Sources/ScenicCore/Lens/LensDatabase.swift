import Foundation

/// A lens's measured corrections, as lensfun's database describes them (its XML format,
/// versions 1 and 2): distortion, lateral chromatic aberration (TCA) and vignetting, each
/// calibrated at some focal lengths (and, for vignetting, apertures and distances).
///
/// Scenic doesn't ship lensfun's data: it's downloaded from lensfun's own site when a
/// photo needs it (see `LensProfileUpdater` and DECISIONS.md).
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
        return lo...(nums.count > 1 ? nums[1] : lo)
    }
}

/// A camera body: what lensfun needs from it is its mount and crop factor.
public struct CameraProfile: Sendable, Hashable {
    public var maker: String
    public var model: String
    public var mount: String
    public var cropFactor: Double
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
    /// all of them). Entries Scenic can't use (the "acm" models) are left out.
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
    }

    /// The mounts a camera's lenses can have: its own and those it's compatible with.
    func mounts(for camera: CameraProfile) -> Set<String> {
        var out: Set<String> = [camera.mount]
        var queue = [camera.mount]
        while let m = queue.popLast() {
            for c in compatible[m] ?? [] where out.insert(c).inserted { queue.append(c) }
        }
        return out
    }

    /// A lens by name: lensfun's own model name exactly (what darktable stores), or the
    /// name a camera writes in EXIF, matched by its words and numbers ("RF-S18-45mm
    /// F4.5-6.3 IS STM" finds "Canon RF-S 18-45mm F4.5-6.3 IS STM"). With a camera, only
    /// lenses that fit it are considered; with a focal length, only lenses that reach it.
    public func lens(named name: String, camera: CameraProfile? = nil, focal: Double? = nil) -> LensProfile? {
        let fits: (LensProfile) -> Bool = { lens in
            guard let camera else { return true }
            let ok = self.mounts(for: camera)
            return lens.mounts.isEmpty || lens.mounts.contains(where: ok.contains)
        }
        let lower = name.lowercased()
        if let exact = lenses.first(where: { $0.model.lowercased() == lower && fits($0) })
            ?? lenses.first(where: { $0.model.lowercased() == lower }) {
            return exact
        }
        let want = Self.tokens(name)
        guard !want.isEmpty else { return nil }
        var best: (score: Double, lens: LensProfile)?
        for lens in lenses where fits(lens) {
            if let focal, focal > 0, let range = lens.namedFocalRange, !range.contains(focal) { continue }
            let have = Self.tokens(lens.model).subtracting(Self.tokens(lens.maker))
            guard !have.isEmpty else { continue }
            // Every word of the database's name (less its maker) must be in the EXIF name.
            guard have.isSubset(of: want) else { continue }
            let score = Double(have.count) / Double(want.count)
            if score > (best?.score ?? 0) { best = (score, lens) }
        }
        return best?.lens
    }

    /// Lowercased words, splitting letters from digits ("RF-S18-45mm" → rf, s, 18, 45, mm).
    static func tokens(_ s: String) -> Set<String> {
        var out: Set<String> = []
        var current = "", kind = 0   // 1 letters, 2 digits
        func flush() { if !current.isEmpty { out.insert(current) }; current = "" }
        for ch in s.lowercased() {
            let k = ch.isLetter ? 1 : (ch.isNumber || ch == ".") ? 2 : 0
            if k == 0 { flush(); kind = 0; continue }
            if k != kind { flush() }
            kind = k
            current.append(ch)
        }
        flush()
        return Set(out.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 })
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
