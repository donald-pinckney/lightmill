import Foundation

/// Exposure: multiplies scene light by 2^EV, with an optional black-level offset.
public struct ExposureModule: Tool {
    public static let displayName = localized("Exposure", comment: "A module (editing tool)")

    /// 0 manual, 1 automatic (deflicker).
    public var mode: Int32 = 0
    /// Black level correction, in working-space units (-1…1).
    public var black: Float = 0
    /// Exposure in EV (-18…18).
    public var exposure: Float = 0
    public var deflickerPercentile: Float = 50
    public var deflickerTargetLevel: Float = -4
    /// Undo the camera's exposure compensation, so bracketed shots develop alike.
    public var compensateExposureBias = false
    /// Add back the exposure a camera hides when shooting in a highlight-priority mode
    /// (v7): `RenderContext.highlightPreservation`.
    public var compensateHighlightPreservation = true

    public init() {}

    public static let tool = ToolID.exposure
    public static let format: [ToolSetting<Self>] = [
        .number("exposure", \.exposure),
        .number("black_level", \.black),
        .flag("compensate_exposure_bias", \.compensateExposureBias),
        .flag("compensate_highlight_preservation", \.compensateHighlightPreservation),
        .choice("mode", \.mode, [("manual", 0), ("automatic", 1)], other: "manual"),
        .number("automatic.percentile", \.deflickerPercentile),
        .number("automatic.target_level", \.deflickerTargetLevel),
    ]

    /// The camera's own exposure is made up for once, by the photo's Exposure.
    public static var maskStart: Self { var m = Self(); m.compensateHighlightPreservation = false; return m }

    /// The exposure applied, in EV. Automatic mode (deflicker) puts the raw histogram's
    /// `deflickerPercentile` at `deflickerTargetLevel` EV below saturation, in place of
    /// the manual exposure; without the raw's levels (a JPEG, an old proxy) it falls back
    /// to the manual exposure.
    ///
    /// The automatic exposure already accounts for how the shot was exposed, so the
    /// camera's exposure compensation isn't undone on top of it (measured: darktable
    /// doesn't either; with it, shots at +1 EV came out 15 L* darker than darktable's).
    public func effectiveExposure(_ context: RenderContext) -> Float {
        let hp = compensateHighlightPreservation ? context.highlightPreservation : 0
        if mode == 1, let levels = context.rawLevels {
            return deflickerTargetLevel - levels.level(atPercentile: deflickerPercentile) + hp
        }
        return exposure - (compensateExposureBias ? context.exposureBias : 0) + hp
    }

    public func process(_ image: inout ImageBuffer, context: RenderContext) {
        let ev = effectiveExposure(context)
        let white = exp2f(-ev)
        let scale = 1 / (white - black)
        let black = self.black
        image.mapRGB { ($0 - black) * scale }
    }
}
