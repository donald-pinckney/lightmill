import Foundation

/// darktable tone mappers Lightmill doesn't have, rendered as its one tone mapping module
/// (sigmoid) with settings fitted to look the same.
///
/// The original item stays in the edit, so a sidecar written back for darktable restores
/// it, until the user changes tone mapping in Lightmill: then it's switched off and a
/// sigmoid item takes over (`EditHistory.update` and friends).
public enum ToneMappingConversion {
    /// Operations converted when they're the edit's tone mapping.
    public static let converted: Set<String> = ["agx"]

    public struct Result: Equatable, Sendable {
        public var module: SigmoidModule
        /// For the render note.
        public var detail: String
    }

    /// AgX (darktable 5.x, module version 7) as sigmoid.
    ///
    /// Measured: darktable-cli rendered grey ramps from −12 to +8 EV through AgX alone, at
    /// contrast 2.5–4.5, toe power 1.5–2.4 and shoulder power 2.5–4 (the settings the
    /// user's 259 AgX edits change; everything else at darktable's defaults, as in all of
    /// them), and sigmoid's contrast and skew were fitted to each in sRGB-encoded output
    /// from −8 to +6.5 EV: within 0.5–2.3 levels RMS in 8-bit (1.2 typical). Settings in
    /// between are interpolated (`table`). Colour uses "smooth"'s primaries, which the
    /// blind tone test found indistinguishable from AgX's.
    public static func sigmoid(fromAgX item: HistoryItem) -> Result {
        var module = SigmoidModule.smooth
        guard item.operation == "agx", item.moduleVersion == 7, item.params.count >= 144 else {
            return Result(module: module, detail: localized("AgX (version \(item.moduleVersion)) shown with Lightmill's default tone mapping"))
        }
        func f(_ i: Int) -> Float {
            Float(bitPattern: UInt32(littleEndian: item.params.subdata(in: 4 * i..<4 * i + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
        }
        let contrast = f(10), toe = f(13), shoulder = f(14)
        let fitted = fit(contrast: contrast, toe: toe, shoulder: shoulder)
        module.contrast = fitted.contrast
        module.skew = fitted.skew
        // Settings the measurements were made at (darktable's defaults); others aren't
        // carried over, and neither are values outside the measured range.
        let measuredAt: [(Int, Float, String)] = [
            (0, 0, localized("lift")), (1, 1, localized("slope")), (2, 1, localized("brightness")), (3, 1, localized("saturation")),
            (5, -10, localized("black relative exposure")), (6, 6.5, localized("white relative exposure")),
            (7, 0.1, localized("dynamic range scaling")), (8, 0.606, localized("pivot")), (9, 0.18, localized("pivot target")),
            (11, 0, localized("toe start")), (12, 0, localized("shoulder start")), (15, 2.2, localized("curve gamma")),
            (17, 0, localized("target black")), (18, 1, localized("target white")),
        ]
        var differing = measuredAt.filter { abs(f($0.0) - $0.1) > 0.005 }.map(\.2)
        if !(contrastAxis.first!...contrastAxis.last!).contains(contrast) { differing.append(localized("contrast beyond \(contrastAxis.first!)–\(contrastAxis.last!)")) }
        if !(toeAxis.first!...toeAxis.last!).contains(toe) { differing.append(localized("toe power beyond \(toeAxis.first!)–\(toeAxis.last!)")) }
        if !(shoulderAxis.first!...shoulderAxis.last!).contains(shoulder) { differing.append(localized("shoulder power beyond \(shoulderAxis.first!)–\(shoulderAxis.last!)")) }
        let (contrastText, skewText) = (String(format: "%.2f", module.contrast), String(format: "%+.2f", module.skew))
        var detail = localized("AgX converted to Tone Mapping (sigmoid contrast \(contrastText), skew \(skewText))")
        if !differing.isEmpty { detail += localized("; AgX's \(differing.joined(separator: ", ")) not carried over") }
        return Result(module: module, detail: detail)
    }

    static let contrastAxis: [Float] = [2.5, 3.0, 3.5, 4.0, 4.5]
    static let toeAxis: [Float] = [1.5, 1.8, 2.1, 2.4]
    static let shoulderAxis: [Float] = [2.5, 3.3, 4.0]
    /// Fitted sigmoid contrast and skew at each measured AgX setting, contrast-major, then
    /// toe, then shoulder (60 settings).
    static let tableContrast: [Float] = [
        1.19, 1.22, 1.24, 1.26, 1.29, 1.30, 1.31, 1.34, 1.36, 1.36, 1.39, 1.41,
        1.40, 1.44, 1.46, 1.49, 1.54, 1.56, 1.58, 1.62, 1.65, 1.69, 1.70, 1.72,
        1.62, 1.68, 1.70, 1.76, 1.81, 1.84, 1.92, 1.94, 1.96, 2.03, 2.09, 2.09,
        1.86, 1.92, 1.95, 2.07, 2.11, 2.14, 2.33, 2.32, 2.33, 2.39, 2.61, 2.57,
        2.12, 2.19, 2.22, 2.45, 2.46, 2.48, 2.73, 2.85, 2.77, 2.81, 3.12, 3.20
    ]
    static let tableSkew: [Float] = [
        -0.14, -0.06, 0.00, -0.30, -0.20, -0.14, -0.44, -0.32, -0.26, -0.58, -0.44, -0.38,
        -0.18, -0.06, 0.02, -0.36, -0.22, -0.14, -0.54, -0.38, -0.30, -0.76, -0.52, -0.42,
        -0.20, -0.06, 0.02, -0.42, -0.24, -0.16, -0.70, -0.44, -0.32, -0.80, -0.66, -0.50,
        -0.22, -0.06, 0.04, -0.50, -0.28, -0.18, -0.80, -0.52, -0.38, -0.80, -0.80, -0.62,
        -0.24, -0.06, 0.04, -0.60, -0.32, -0.20, -0.80, -0.66, -0.44, -0.80, -0.80, -0.74
    ]

    /// Sigmoid's contrast and skew for these AgX settings: trilinear in the measured
    /// table, clamped to its range.
    static func fit(contrast: Float, toe: Float, shoulder: Float) -> (contrast: Float, skew: Float) {
        func locate(_ v: Float, _ axis: [Float]) -> (Int, Float) {
            let x = min(max(v, axis.first!), axis.last!)
            var i = 0
            while i < axis.count - 2 && x > axis[i + 1] { i += 1 }
            return (i, (x - axis[i]) / (axis[i + 1] - axis[i]))
        }
        let (ci, ct) = locate(contrast, contrastAxis), (ti, tt) = locate(toe, toeAxis), (si, st) = locate(shoulder, shoulderAxis)
        func at(_ table: [Float], _ c: Int, _ t: Int, _ s: Int) -> Float {
            table[(c * toeAxis.count + t) * shoulderAxis.count + s]
        }
        func interpolate(_ table: [Float]) -> Float {
            var v: Float = 0
            for (dc, wc) in [(0, 1 - ct), (1, ct)] {
                for (dt, wt) in [(0, 1 - tt), (1, tt)] {
                    for (ds, ws) in [(0, 1 - st), (1, st)] { v += wc * wt * ws * at(table, ci + dc, ti + dt, si + ds) }
                }
            }
            return v
        }
        return (interpolate(tableContrast), interpolate(tableSkew))
    }

    /// The conversion for an item Lightmill renders this way, or nil.
    public static func convert(_ item: HistoryItem) -> Result? {
        item.operation == "agx" ? sigmoid(fromAgX: item) : nil
    }
}

extension EditHistory {
    /// The tone mapper Lightmill renders by conversion (AgX), when it's on and the edit has
    /// no sigmoid item. Any sigmoid item, on or off, takes over from it: the Tone Mapping
    /// panel shows and edits the conversion until the first change records one, and undoing
    /// that change brings the conversion back.
    public func convertedToneMapping() -> HistoryItem? {
        guard current(ModuleInstanceID(operation: SigmoidModule.operation)) == nil else { return nil }
        return items.prefix(end).reversed().first {
            ToneMappingConversion.converted.contains($0.operation) && current($0.instance) == $0 && $0.enabled
        }
    }

    /// Whether an instance is on, counting a converted tone mapper as Tone Mapping.
    public func isEnabled(_ id: ModuleInstanceID) -> Bool {
        if id == ModuleInstanceID(operation: SigmoidModule.operation), convertedToneMapping() != nil { return true }
        return current(id)?.enabled ?? false
    }
}
