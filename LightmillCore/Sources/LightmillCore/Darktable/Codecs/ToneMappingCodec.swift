import Foundation

/// darktable's `sigmoid` v4. Reads and writes v3 (darktable 5.6, the latest release).
extension SigmoidModule: DarktableModule {
    public static let operation = "sigmoid"
    public static let version: Int32 = 4
    public static let sidecarVersion: Int32 = 3

    public init(darktable blob: Data, version: Int32) throws {
        guard version == 3 || version == 4 else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        contrast = try r.f32(); skew = try r.f32()
        displayWhiteTarget = try r.f32(); displayBlackTarget = try r.f32()
        colorProcessing = try r.i32(); huePreservation = try r.f32()
        redInset = try r.f32(); redRotation = try r.f32()
        greenInset = try r.f32(); greenRotation = try r.f32()
        blueInset = try r.f32(); blueRotation = try r.f32()
        purity = try r.f32(); basePrimaries = try r.i32()
        // v3 is v4 without the last field. It had no HDR output to follow; it's read as
        // "follow", as Lightmill's own edits are. That changes nothing on SDR.
        whiteTargetFromOutput = version == 4 ? try r.bool() : true
        try r.finish()
    }

    public func darktableBlob(version: Int32) -> Data? {
        switch version {
        case 4: return darktableBlob()
        case 3: return darktableBlob().dropLast(4)
        default: return nil
        }
    }

    public func darktableBlob() -> Data {
        var w = BlobWriter()
        w.f32(contrast); w.f32(skew); w.f32(displayWhiteTarget); w.f32(displayBlackTarget)
        w.i32(colorProcessing); w.f32(huePreservation)
        w.f32(redInset); w.f32(redRotation); w.f32(greenInset); w.f32(greenRotation)
        w.f32(blueInset); w.f32(blueRotation); w.f32(purity); w.i32(basePrimaries); w.bool(whiteTargetFromOutput)
        return w.data
    }
}
