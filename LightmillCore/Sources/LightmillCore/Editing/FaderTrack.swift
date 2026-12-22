import Foundation

/// A vertical fader's travel: the thumb's center moves between half a thumb from the top
/// and half a thumb from the bottom, so the thumb never leaves the track. Lengths are the
/// view's (points), with y down from the track's top.
public struct FaderTrack: Equatable, Sendable {
    public var height: Double
    public var thumb: Double
    public var range: ClosedRange<Float>

    public init(height: Double, thumb: Double, range: ClosedRange<Float>) {
        self.height = height; self.thumb = thumb; self.range = range
    }

    /// How far the thumb's center can move.
    var travel: Double { max(height - thumb, 1) }

    /// The y of the thumb's center for a value; past the range it stays at the end.
    public func position(of value: Float) -> Double {
        let t = Double((clamp(value, range.lowerBound, range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound))
        return thumb / 2 + (1 - t) * travel
    }

    /// The value with the thumb's center at `y`, kept in the range.
    public func value(at y: Double) -> Float {
        let t = 1 - clamp((y - thumb / 2) / travel, 0, 1)
        return range.lowerBound + Float(t) * (range.upperBound - range.lowerBound)
    }
}
