import Foundation

/// darktable's `channelmixerrgb` v4. Reads and writes v3 (darktable 5.6, the latest release).
extension ColorCalibrationModule: DarktableModule {
    public static let operation = "channelmixerrgb"
    public static let version: Int32 = 4
    public static let sidecarVersion: Int32 = 3

    public init(darktable blob: Data, version: Int32) throws {
        guard version == 3 || version == 4 else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        red = try r.floats(4); green = try r.floats(4); blue = try r.floats(4)
        saturation = try r.floats(4); lightness = try r.floats(4); grey = try r.floats(4)
        normalizeR = try r.bool(); normalizeG = try r.bool(); normalizeB = try r.bool()
        normalizeSaturation = try r.bool(); normalizeLightness = try r.bool(); normalizeGrey = try r.bool()
        illuminant = try r.i32(); fluorescentType = try r.i32(); ledType = try r.i32(); adaptation = try r.i32()
        x = try r.f32(); y = try r.f32(); temperature = try r.f32(); gamut = try r.f32(); clip = try r.bool()
        algorithmVersion = try r.i32()
        // v4 added the colour checker's position on screen (UI only; no effect on the
        // render). v3 has none.
        if version == 4 { checkerBoxSet = try r.bool(); checkerBox = try r.floats(8) }
        try r.finish()
    }

    public func darktableBlob(version: Int32) -> Data? {
        switch version {
        case 4: return darktableBlob()
        case 3: return darktableBlob().dropLast(4 + 8 * 4)
        default: return nil
        }
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        for row in [red, green, blue, saturation, lightness, grey] { w.floats(row) }
        for b in [normalizeR, normalizeG, normalizeB, normalizeSaturation, normalizeLightness, normalizeGrey] { w.bool(b) }
        w.i32(illuminant); w.i32(fluorescentType); w.i32(ledType); w.i32(adaptation)
        w.f32(x); w.f32(y); w.f32(temperature); w.f32(gamut); w.bool(clip)
        w.i32(algorithmVersion); w.bool(checkerBoxSet); w.floats(checkerBox)
        return w.data
    }
}
