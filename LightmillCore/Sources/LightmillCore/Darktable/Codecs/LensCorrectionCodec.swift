import Foundation

/// darktable's `lens` v10.
extension LensModule: DarktableModule {
    public static let operation = "lens"
    public static let version: Int32 = 10

    static let tailBytes = 4 * 4 + 4 + 4 + 4 + 4 + 3 * 4 + 2 * 4
    static let defaultTail: Data = {
        var w = BlobWriter()
        for _ in 0..<4 { w.f32(1) }            // cor_dist_ft, cor_vig_ft, cor_ca_r_ft, cor_ca_b_ft
        w.f32(1); w.i32(1); w.f32(1)           // scale_md_v1, md_version, scale_md
        w.i32(1)                               // has_been_set
        w.f32(0); w.f32(0.5); w.f32(0.5)       // v_strength, v_radius, v_steepness
        w.f32(0); w.f32(0)                     // reserved
        return w.data
    }()

    /// darktable's `has_been_set`: whether the camera, lens, focal length, aperture and
    /// distance were set for this photo. When they weren't (an edit copied from another
    /// photo, or darktable's default), darktable takes them from the photo itself each
    /// time it renders, and so does Lightmill (`forPhoto`).
    public internal(set) var hasBeenSet: Bool {
        get {
            guard tail.count >= 32 else { return true }
            return tail.subdata(in: 28..<32).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) } != 0
        }
        set {
            var w = BlobWriter(); w.bool(newValue)
            tail.replaceSubrange(28..<32, with: w.data)
        }
    }

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        method = try r.i32(); corrections = try r.i32(); inverse = try r.i32()
        scale = try r.f32(); cropFactor = try r.f32(); focalLength = try r.f32(); aperture = try r.f32(); distance = try r.f32()
        targetGeometry = try r.i32()
        camera = Self.string(try r.bytes(128)); lens = Self.string(try r.bytes(128))
        tcaOverride = try r.bool(); tcaRed = try r.f32(); tcaBlue = try r.f32()
        tail = try r.bytes(Self.tailBytes)
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.i32(method); w.i32(corrections); w.i32(inverse)
        w.f32(scale); w.f32(cropFactor); w.f32(focalLength); w.f32(aperture); w.f32(distance)
        w.i32(targetGeometry)
        w.append(Self.chars(camera)); w.append(Self.chars(lens))
        w.bool(tcaOverride); w.f32(tcaRed); w.f32(tcaBlue)
        w.append(tail)
        return w.data
    }

    static func string(_ d: Data) -> String {
        String(decoding: d.prefix { $0 != 0 }, as: UTF8.self)
    }

    static func chars(_ s: String) -> Data {
        var d = Data(s.utf8.prefix(127)); d.append(contentsOf: [UInt8](repeating: 0, count: 128 - d.count)); return d
    }
}
