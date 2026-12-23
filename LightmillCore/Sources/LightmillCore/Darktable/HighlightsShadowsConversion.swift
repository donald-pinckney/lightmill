import Foundation

/// darktable has no module for these settings. A Tone Equalizer comes closest: it changes
/// brightness by brightness too, and keeps local contrast. What it can't do is noted where
/// it's written (`EditGraph.forDarktable`).
extension HighlightsShadowsModule {
    /// The Tone Equalizer whose curve goes through this one's at its nine zones.
    var asToneEqualizer: ToneEqualizerModule {
        var module = ToneEqualizerModule()
        // Its mask reads a gray's Euclidean norm, √3 × its value.
        module.exposureBoost = -log2f(Self.middleGray * Float(3).squareRoot()) - Self.brightestZone
        let curve = curve
        module.gains = ToneEqualizerModule.centers.map {
            let x = $0 + Self.brightestZone
            return clamp(curve(x) - x, -Self.largestGain, Self.largestGain)
        }
        return module
    }

    /// Where the zones go: from −4.25 to +3.75 EV from middle gray. darktable's own curve
    /// doesn't go exactly through its gains, and with these it comes closest and always rises
    /// (measured with darktable-cli 5.6 on gray ramps, 2026-12-23).
    private static let brightestZone: Float = 3.75

    /// darktable changes no pixel by more, whatever the gains are (measured the same way).
    static let largestGain: Float = 2
}
