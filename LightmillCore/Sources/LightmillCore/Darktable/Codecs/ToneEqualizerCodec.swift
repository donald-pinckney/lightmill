import Foundation

/// darktable's `toneequal` v2.
extension ToneEqualizerModule: DarktableModule {
    public static let operation = "toneequal"
    public static let version: Int32 = 2

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        gains = try r.floats(9)
        blending = try r.f32(); smoothing = try r.f32(); feathering = try r.f32(); quantization = try r.f32()
        contrastBoost = try r.f32(); exposureBoost = try r.f32()
        details = try r.i32(); method = try r.i32(); iterations = try r.i32()
        try r.finish()
        canInvert = wouldInvert
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.floats(gains); w.f32(blending); w.f32(smoothing); w.f32(feathering); w.f32(quantization)
        w.f32(contrastBoost); w.f32(exposureBoost); w.i32(details); w.i32(method); w.i32(iterations)
        return w.data
    }
}
