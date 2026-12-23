import Foundation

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
