import Foundation

/// Where a raw's values sit relative to the sensor's saturation, for exposure's automatic
/// mode (darktable's "deflicker"): the exposure that puts a chosen percentile of the raw
/// histogram at a chosen level below white, so a time-lapse or a series under changing
/// light develops evenly.
///
/// Measured by the raw decoder before highlight reconstruction: every channel of every
/// pixel, as a fraction of that channel's saturation level, in EV (log2), with green
/// counted twice, as a Bayer sensor has two green sites for each red and blue (measured:
/// it puts the automatic exposure within 0.002 EV of darktable's, where counting the
/// channels equally came out 0.13–0.15 EV brighter). Kept as the 0th…100th percentiles,
/// small enough to travel with proxies.
public struct RawLevels: Codable, Equatable, Sendable {
    /// log2 of the value at each whole percentile, 0…100.
    public var percentiles: [Float]

    public init(percentiles: [Float]) { self.percentiles = percentiles }

    /// Darkest level recorded (values at or below 0 count as this).
    static let floor: Float = -24

    /// The level (EV below saturation) at `percentile` (0…100), interpolated.
    public func level(atPercentile p: Float) -> Float {
        guard percentiles.count == 101 else { return 0 }
        let t = min(max(p, 0), 100)
        let i = min(Int(t), 99)
        return percentiles[i] + (percentiles[i + 1] - percentiles[i]) * (t - Float(i))
    }

    /// From camera RGB (RGBA floats) where channel c saturates at `clip[c]`. Every value
    /// counts, green twice; bins are 1/128 EV, read from the float's exponent and top mantissa bits
    /// (no logarithms), then interpolated within the bin.
    public static func measure(_ pixels: [Float], clip: SIMD3<Float>) -> RawLevels {
        let perEV = 128
        let lowest = Int(floor), highest = 1
        let count = (highest - lowest) * perEV
        var histogram = [Int](repeating: 0, count: count)
        let inverse = SIMD3<Float>(1 / max(clip.x, 1e-6), 1 / max(clip.y, 1e-6), 1 / max(clip.z, 1e-6))
        pixels.withUnsafeBufferPointer { px in
            for i in stride(from: 0, to: px.count, by: 4) {
                for c in 0..<3 {
                    let v = px[i + c] * inverse[c]
                    var bin = 0
                    if v > 0 && v.isFinite {
                        // log2 v ≈ exponent + mantissa fraction (piecewise linear within an
                        // octave), at 1/128 EV.
                        let bits = v.bitPattern
                        let exponent = Int((bits >> 23) & 0xFF) - 127
                        let fraction = Int((bits >> 16) & 0x7F)   // top 7 mantissa bits
                        bin = (exponent - lowest) * perEV + fraction
                    }
                    histogram[min(max(bin, 0), count - 1)] += c == 1 ? 2 : 1
                }
            }
        }
        let total = histogram.reduce(0, +)
        guard total > 0 else { return RawLevels(percentiles: [Float](repeating: floor, count: 101)) }
        var out = [Float](repeating: floor, count: 101)
        var cumulative = 0, bin = 0
        for p in 0...100 {
            // Just above zero for the 0th, so it lands in the first non-empty bin.
            let target = max(Double(total) * Double(p) / 100, 1e-9)
            while bin < count - 1 && Double(cumulative + histogram[bin]) < target { cumulative += histogram[bin]; bin += 1 }
            let within = histogram[bin] > 0 ? Float((target - Double(cumulative)) / Double(histogram[bin])) : 0
            // Bin b covers mantissa fractions [b, b+1)/128 of an octave: log2(1 + f).
            let octave = bin / perEV, f = (Float(bin % perEV) + min(max(within, 0), 1)) / Float(perEV)
            out[p] = Float(octave + lowest) + log2f(1 + f)
        }
        return RawLevels(percentiles: out)
    }
}
