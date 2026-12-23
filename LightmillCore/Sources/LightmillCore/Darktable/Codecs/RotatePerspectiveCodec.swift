import Foundation

/// darktable's `ashift` v5, its "rotate and perspective".
extension RotatePerspectiveModule: DarktableModule {
    public static let operation = "ashift"
    public static let version: Int32 = 5

    static let guideBytes = 200 * 4 + 4 + 8 * 4

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        rotation = try r.f32(); lensShiftV = try r.f32(); lensShiftH = try r.f32(); shear = try r.f32()
        focalLength = try r.f32(); cropFactor = try r.f32(); orthoCorrection = try r.f32(); aspect = try r.f32()
        mode = try r.i32(); cropMode = try r.i32()
        cropLeft = try r.f32(); cropRight = try r.f32(); cropTop = try r.f32(); cropBottom = try r.f32()
        guides = try r.bytes(Self.guideBytes)
        try r.finish()
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.f32(rotation); w.f32(lensShiftV); w.f32(lensShiftH); w.f32(shear)
        w.f32(focalLength); w.f32(cropFactor); w.f32(orthoCorrection); w.f32(aspect)
        w.i32(mode); w.i32(cropMode)
        w.f32(cropLeft); w.f32(cropRight); w.f32(cropTop); w.f32(cropBottom)
        w.append(guides)
        return w.data
    }
}
