/// A press on a vertical fader with the mouse, and the drag it may become. The press moves
/// nothing, so a fader can be chosen without changing it. Once the pointer has gone a few
/// points the fader moves with it, from the value it had: it never jumps to the pointer.
public struct FaderDrag: Equatable, Sendable {
    /// How far the pointer goes, in points, before the press is a drag.
    public static let threshold = 3.0

    let track: FaderTrack
    let start: Float
    /// The pointer has gone far enough: it's a drag, not a click.
    public private(set) var isMoving = false

    public init(track: FaderTrack, start: Float) {
        self.track = track
        self.start = start
    }

    /// The fader's value with the pointer `distance` points below where it was pressed
    /// (negative above), or nil while it's still only a press. `gain` is how much faster
    /// than the pointer the fader moves: under 1 for fine changes, which also land on finer
    /// steps.
    public mutating func value(draggedBy distance: Double, gain: Float = 1) -> Float? {
        if abs(distance) >= Self.threshold { isMoving = true }
        guard isMoving else { return nil }
        let range = track.range
        let v = start - Float(distance / track.travel) * (range.upperBound - range.lowerBound) * gain
        let steps: Float = gain < 1 ? 100 : 20   // 0.01 or 0.05 EV
        return clamp((v * steps).rounded() / steps, range.lowerBound, range.upperBound)
    }
}
