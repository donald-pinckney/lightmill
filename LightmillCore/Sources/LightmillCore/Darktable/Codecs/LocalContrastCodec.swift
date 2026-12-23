import Foundation

/// darktable's `bilat` v3, its "local contrast".
extension LocalContrastModule: DarktableModule {
    public static let operation = "bilat"
    public static let version: Int32 = 3

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        mode = try r.i32(); highlights = try r.f32(); shadows = try r.f32(); detail = try r.f32(); midtoneRange = try r.f32()
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.i32(mode); w.f32(highlights); w.f32(shadows); w.f32(detail); w.f32(midtoneRange)
        return w.data
    }
}
