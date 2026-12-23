import Foundation

/// The tools Lightmill has, and the darktable modules they stand for.
public enum ModuleRegistry {
    /// Every tool, also those darktable has no module for.
    public static let tools: [any Tool.Type] = all + [HighlightsShadowsModule.self, LinearGradientModule.self, RadialGradientModule.self, MixModule.self]
    private static let toolsByID: [ToolID: any Tool.Type] = Dictionary(uniqueKeysWithValues: tools.map { ($0.tool, $0) })

    public static func tool(for tool: ToolID) -> (any Tool.Type)? { toolsByID[tool] }

    /// The tools that are darktable modules too.
    public static let all: [any DarktableModule.Type] = [
        DenoiseModule.self,
        LensModule.self,
        RotatePerspectiveModule.self,
        FlipModule.self,
        ExposureModule.self,
        ToneEqualizerModule.self,
        CropModule.self,
        ColorCalibrationModule.self,
        ColorBalanceRGBModule.self,
        ColorEqualizerModule.self,
        SigmoidModule.self,
        LocalContrastModule.self,
        SharpenModule.self,
    ]

    static let byOperation: [String: any DarktableModule.Type] =
        Dictionary(uniqueKeysWithValues: all.map { ($0.operation, $0) })

    private static let byTool: [ToolID: any DarktableModule.Type] = Dictionary(uniqueKeysWithValues: all.map { ($0.tool, $0) })

    public static func type(for operation: String) -> (any DarktableModule.Type)? { byOperation[operation] }
    /// Nil for a tool that isn't a darktable module.
    public static func type(for tool: ToolID) -> (any DarktableModule.Type)? { byTool[tool] }

    public static func decode(_ item: HistoryItem) throws -> (any DarktableModule)? {
        guard let type = byOperation[item.operation] else { return nil }
        return try type.init(darktable: item.params, version: item.moduleVersion)
    }

    /// Operations Lightmill's raw decoder takes care of (or that only matter to darktable's
    /// own display). They're kept in the history but not reported as missing.
    ///
    /// Only what Lightmill's decoder really does, or what doesn't affect Lightmill's output:
    /// lens correction, denoising, hot pixels and chromatic aberration aren't done, so
    /// they're reported as missing like any other module. `temperature` and `highlights`
    /// are checked (`decoderNote`): Lightmill matches them only in some settings.
    public static let handledByDecoder: Set<String> = [
        "rawprepare", "demosaic", "colorin", "colorout", "gamma", "temperature", "highlights",
        "dither", "finalscale", "mask_manager", "overexposed", "rawoverexposed",
    ]

    /// Where a module the decoder stands in for is set differently from what the decoder
    /// does, what the user should know.
    static func decoderNote(_ item: HistoryItem) -> RenderNote? {
        var r = BlobReader(item.params, op: item.operation)
        switch item.operation {
        case "temperature":
            // v4 ends with how the white balance was chosen; 3 and 4 are "camera
            // reference" (D65 neutral), which is what Lightmill's decoder delivers, leaving
            // white balance to color calibration. Anything else balances here.
            let preset = item.moduleVersion >= 4 && item.params.count >= 20
                ? Int32(littleEndian: item.params.subdata(in: 16..<20).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
                : -1
            guard preset != 3 && preset != 4 else { return nil }
            return RenderNote(instance: item.instance, kind: .partial,
                              detail: localized("white balance in the legacy white balance module isn't applied; Lightmill starts from camera reference"))
        case "highlights":
            // Lightmill's decoder rebuilds clipped channels the way darktable's default,
            // "inpaint opposed" (mode 5), is described (`HighlightReconstruction`), at
            // its default clipping threshold. v2 and later have the threshold at byte 16.
            let mode = (try? r.i32()) ?? -1
            var threshold: Float = 1
            if item.moduleVersion >= 2, item.params.count >= 20 {
                threshold = Float(bitPattern: UInt32(littleEndian: item.params.subdata(in: 16..<20).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
            }
            switch mode {
            case 5 where abs(threshold - 1) < 0.01: return nil
            case 5: return RenderNote(instance: item.instance, kind: .partial,
                                      detail: localized("highlight reconstruction uses the default clipping threshold, not \(String(format: "%.2f", threshold))"))
            case 0: return RenderNote(instance: item.instance, kind: .partial,
                                      detail: localized("highlights were clipped in darktable; Lightmill rebuilds them"))
            default: return RenderNote(instance: item.instance, kind: .substituted,
                                       detail: localized("highlights are rebuilt Lightmill's way (like darktable's inpaint opposed), not with this method"))
            }
        default:
            return nil
        }
    }

    /// Display transforms: if an edit has none Lightmill can render, it adds a default one so
    /// the image doesn't come out as raw scene light.
    public static let displayTransforms: Set<String> = ["sigmoid", "filmicrgb", "filmic", "agx", "basecurve"]
}
