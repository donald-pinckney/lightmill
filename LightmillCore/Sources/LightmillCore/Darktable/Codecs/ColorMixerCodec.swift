import Foundation

/// darktable's `colorequal` v4, its color equalizer.
extension ColorEqualizerModule: DarktableModule {
    public static let operation = "colorequal"
    public static let version: Int32 = 4

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        threshold = try r.f32(); smoothingHue = try r.f32(); contrast = try r.f32()
        whiteLevel = try r.f32(); chromaSize = try r.f32(); paramSize = try r.f32()
        useFilter = try r.bool()
        saturation = try r.floats(8); hue = try r.floats(8); brightness = try r.floats(8)
        hueShift = try r.f32()
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.f32(threshold); w.f32(smoothingHue); w.f32(contrast)
        w.f32(whiteLevel); w.f32(chromaSize); w.f32(paramSize)
        w.bool(useFilter)
        w.floats(saturation); w.floats(hue); w.floats(brightness)
        w.f32(hueShift)
        return w.data
    }
}
