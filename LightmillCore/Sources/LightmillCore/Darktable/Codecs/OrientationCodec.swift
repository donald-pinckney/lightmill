import Foundation

/// darktable's `flip` v2.
extension FlipModule: DarktableModule {
    public static let operation = "flip"
    public static let version: Int32 = 2

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        orientation = try r.i32()
        try r.finish()
    }

    public func darktableBlob() -> Data { var w = BlobWriter(); w.i32(orientation); return w.data }
}
