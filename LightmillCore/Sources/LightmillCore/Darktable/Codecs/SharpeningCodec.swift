import Foundation

/// darktable's `sharpen` v1.
extension SharpenModule: DarktableModule {
    public static let operation = "sharpen"
    public static let version: Int32 = 1

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        radius = try r.f32(); amount = try r.f32(); threshold = try r.f32()
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter(); w.f32(radius); w.f32(amount); w.f32(threshold); return w.data
    }
}
