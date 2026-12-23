import Foundation

/// darktable's `colorbalancergb` v5. Reads v1–v4, which are prefixes of it.
extension ColorBalanceRGBModule: DarktableModule {
    public static let operation = "colorbalancergb"
    public static let version: Int32 = 5

    public init(darktable blob: Data, version: Int32) throws {
        guard (1...Self.version).contains(version) else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        func wheel() throws -> Wheel { Wheel(luminance: try r.f32(), chroma: try r.f32(), hue: try r.f32()) }
        shadows = try wheel(); midtones = try wheel(); highlights = try wheel(); global = try wheel()
        shadowsWeight = try r.f32(); whiteFulcrum = try r.f32(); highlightsWeight = try r.f32()
        // darktable's field order: shadows, highlights, global, midtones for chroma;
        // global, highlights, midtones, shadows for saturation.
        chroma.shadows = try r.f32(); chroma.highlights = try r.f32(); chroma.global = try r.f32(); chroma.midtones = try r.f32()
        saturation.global = try r.f32(); saturation.highlights = try r.f32(); saturation.midtones = try r.f32(); saturation.shadows = try r.f32()
        hueAngle = try r.f32()
        // Fields added in v2–v5 are appended, so older blobs just stop early.
        brilliance.global = r.f32(orDefault: 0); brilliance.highlights = r.f32(orDefault: 0)
        brilliance.midtones = r.f32(orDefault: 0); brilliance.shadows = r.f32(orDefault: 0)
        maskGreyFulcrum = r.f32(orDefault: 0.1845)
        vibrance = r.f32(orDefault: 0); greyFulcrum = r.f32(orDefault: 0.1845); contrast = r.f32(orDefault: 0)
        saturationFormula = r.i32(orDefault: version < 5 ? 0 : 1)
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        for wh in [shadows, midtones, highlights, global] { w.f32(wh.luminance); w.f32(wh.chroma); w.f32(wh.hue) }
        w.f32(shadowsWeight); w.f32(whiteFulcrum); w.f32(highlightsWeight)
        w.f32(chroma.shadows); w.f32(chroma.highlights); w.f32(chroma.global); w.f32(chroma.midtones)
        w.f32(saturation.global); w.f32(saturation.highlights); w.f32(saturation.midtones); w.f32(saturation.shadows)
        w.f32(hueAngle)
        w.f32(brilliance.global); w.f32(brilliance.highlights); w.f32(brilliance.midtones); w.f32(brilliance.shadows)
        w.f32(maskGreyFulcrum); w.f32(vibrance); w.f32(greyFulcrum); w.f32(contrast); w.i32(saturationFormula)
        return w.data
    }
}
