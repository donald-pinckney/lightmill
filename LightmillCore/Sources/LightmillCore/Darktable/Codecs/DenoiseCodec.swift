import Foundation

/// darktable's `denoiseprofile` v12 (darktable 5.6): luminance and color are its wavelet
/// curves for Y0 and U0V0 (flat; 0.5 is darktable's default) and `strength` its overall
/// strength.
extension DenoiseModule: DarktableModule {
    public static let operation = "denoiseprofile"
    public static let version: Int32 = 12

    static let bands = 7
    static let channelY0 = 4, channelU0V0 = 5, channelAll = 0

    /// `dt_iop_denoiseprofile_params_t` v12, minus the two curves Lightmill edits.
    public struct Fields: Sendable, Equatable {
        public var radius: Float = 1, nbhood: Float = 7, shadows: Float = 1, bias: Float = 0
        public var scattering: Float = 0, centralPixelWeight: Float = 0.1, overshooting: Float = 1
        /// The noise profile darktable uses; a[0] = −1 asks darktable to pick its own.
        public var a: [Float] = [-1, 0, 0], b: [Float] = [0, 0, 0]
        /// 0 non-local means, 1 wavelets, 3 / 4 their "auto" versions, 2 compute variance.
        public var mode: Int32 = 1
        /// The six per-frequency curves (all, R, G, B, Y0, U0V0), seven points each.
        public var x: [[Float]] = Array(repeating: (0..<7).map { Float($0) / 6 }, count: 6)
        public var y: [[Float]] = Array(repeating: Array(repeating: 0.5, count: 7), count: 6)
        public var wbAdaptiveAnscombe = true, fixAnscombeAndNLMeansNorm = true, useNewVST = true
        /// 0 RGB, 1 Y0U0V0.
        public var waveletColorMode: Int32 = 1
        public var compensateHighlightPreservation = false

        public init() {}
    }

    public init(darktable blob: Data, version: Int32) throws {
        guard version == Self.version else {
            throw ModuleDecodeError.unsupportedVersion(operation: Self.operation, found: version, supported: Self.version)
        }
        var r = BlobReader(blob, op: Self.operation)
        var f = Fields()
        f.radius = try r.f32(); f.nbhood = try r.f32(); strength = try r.f32(); f.shadows = try r.f32()
        f.bias = try r.f32(); f.scattering = try r.f32(); f.centralPixelWeight = try r.f32(); f.overshooting = try r.f32()
        f.a = try r.floats(3); f.b = try r.floats(3)
        f.mode = try r.i32()
        f.x = try (0..<6).map { _ in try r.floats(Self.bands) }
        f.y = try (0..<6).map { _ in try r.floats(Self.bands) }
        f.wbAdaptiveAnscombe = try r.bool(); f.fixAnscombeAndNLMeansNorm = try r.bool(); f.useNewVST = try r.bool()
        f.waveletColorMode = try r.i32()
        f.compensateHighlightPreservation = try r.bool()
        try r.finish()
        darktable = f
        if f.mode == 0 || f.mode == 3 {
            // Non-local means has no per-channel curves: a moderate setting of both.
            luminance = 0.5; color = 0.5
        } else if f.waveletColorMode == 0 {
            luminance = Self.mean(f.y[Self.channelAll]); color = luminance
        } else {
            luminance = Self.mean(f.y[Self.channelY0]); color = Self.mean(f.y[Self.channelU0V0])
        }
    }

    /// Exactly the points' own value when they're all the same.
    static func mean(_ v: [Float]) -> Float {
        guard let first = v.first, v.contains(where: { $0 != first }) else { return v.first ?? 0 }
        return v.reduce(0, +) / Float(v.count)
    }

    public func darktableBlob() -> Data {
        var f = darktable
        // A curve darktable left alone keeps its shape; one Lightmill changed becomes flat.
        func curve(_ ch: Int, _ v: Float) {
            if Self.mean(f.y[ch]) != v { f.y[ch] = Array(repeating: v, count: Self.bands) }
        }
        if f.mode == 1 || f.mode == 4, f.waveletColorMode == 1 {
            curve(Self.channelY0, luminance); curve(Self.channelU0V0, color)
        } else if f.mode == 1 || f.mode == 4 {
            curve(Self.channelAll, (luminance + color) / 2)
        }
        var w = BlobWriter()
        w.f32(f.radius); w.f32(f.nbhood); w.f32(strength); w.f32(f.shadows)
        w.f32(f.bias); w.f32(f.scattering); w.f32(f.centralPixelWeight); w.f32(f.overshooting)
        w.floats(f.a); w.floats(f.b)
        w.i32(f.mode)
        for row in f.x { w.floats(row) }
        for row in f.y { w.floats(row) }
        w.bool(f.wbAdaptiveAnscombe); w.bool(f.fixAnscombeAndNLMeansNorm); w.bool(f.useNewVST)
        w.i32(f.waveletColorMode)
        w.bool(f.compensateHighlightPreservation)
        return w.data
    }
}
