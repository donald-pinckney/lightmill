import Foundation

/// darktable's `crop` v3. Reads v2.
extension CropModule: DarktableModule {
    public static let operation = "crop"
    public static let version: Int32 = 3

    public init(darktable blob: Data, version: Int32) throws {
        guard version == 2 || version == 3 else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        left = try r.f32(); top = try r.f32(); right = try r.f32(); bottom = try r.f32()
        ratioNumerator = try r.i32(); ratioDenominator = try r.i32()
        // v2 ends with an "aligned" flag (round a fixed-ratio crop to exact dimensions on
        // export). darktable now derives that from the ratio, so v3 dropped it; same crop.
        if version == 2 { _ = try r.bool() }
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.f32(left); w.f32(top); w.f32(right); w.f32(bottom); w.i32(ratioNumerator); w.i32(ratioDenominator)
        return w.data
    }
}
