import Foundation

/// darktable's `exposure` v7. Reads v6.
extension ExposureModule: DarktableModule {
    public static let operation = "exposure"
    public static let version: Int32 = 7

    public init(darktable blob: Data, version: Int32) throws {
        guard version == 6 || version == 7 else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        mode = try r.i32()
        black = try r.f32()
        exposure = try r.f32()
        deflickerPercentile = try r.f32()
        deflickerTargetLevel = try r.f32()
        compensateExposureBias = try r.bool()
        // v6 is v7 without the last field; the compensation didn't exist before v7.
        compensateHighlightPreservation = version == 7 ? try r.bool() : false
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.i32(mode); w.f32(black); w.f32(exposure); w.f32(deflickerPercentile); w.f32(deflickerTargetLevel)
        w.bool(compensateExposureBias); w.bool(compensateHighlightPreservation)
        return w.data
    }
}
