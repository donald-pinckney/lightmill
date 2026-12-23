/// Random numbers from a seed, the same on every platform, so that a failure happens again.
public struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    public init(_ seed: UInt64) { state = seed }

    public mutating func next() -> UInt64 {
        // SplitMix64 (Steele, Lea & Flood 2014).
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Any finite float.
    public mutating func float() -> Float {
        while true {
            let f = Float(bitPattern: UInt32(truncatingIfNeeded: next()))
            if f.isFinite { return f }
        }
    }
}
