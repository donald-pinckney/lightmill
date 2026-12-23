import LightmillCore

/// How different two pictures look, in levels of the 255 that a screen shows.
public struct PictureDifference: CustomStringConvertible {
    /// On average, and what 99 of 100 values stay within.
    public var mean = 0.0, most = 0, largest = 0
    /// The most that an area of 32 × 32 pixels is lighter or darker: a shift in tone, which the
    /// eye sees better than single pixels.
    public var area = 0.0

    /// Two pictures of `width` pixels across, as R, G, B, A bytes.
    public init(_ a: [UInt8], _ b: [UInt8], width: Int) {
        precondition(a.count == b.count)
        let height = a.count / 4 / width
        var counts = [Int](repeating: 0, count: 256), areas = [Int](repeating: 0, count: (width / 32) * (height / 32))
        a.withUnsafeBufferPointer { a in
            b.withUnsafeBufferPointer { b in
                for y in 0..<height {
                    for x in 0..<width {
                        let i = 4 * (y * width + x)
                        for c in 0..<3 { counts[abs(Int(a[i + c]) - Int(b[i + c]))] += 1 }
                        if x / 32 < width / 32, y / 32 < height / 32 { areas[y / 32 * (width / 32) + x / 32] += Int(a[i + 1]) - Int(b[i + 1]) }
                    }
                }
            }
        }
        let count = 3 * width * height
        mean = Double(counts.enumerated().reduce(0) { $0 + $1.offset * $1.element }) / Double(count)
        var within = 0
        most = counts.firstIndex { within += $0; return within * 100 >= count * 99 } ?? 255
        largest = counts.lastIndex { $0 > 0 } ?? 0
        area = Double(areas.map { abs($0) }.max() ?? 0) / 1024
    }

    public var description: String { "mean \(mean), 99% within \(most), at most \(largest), an area \(area)" }
}

extension ImageBuffer {
    /// The part that `inner` says (`PreparedRegion.inner`), as a screen shows it.
    public func shown(_ inner: NormalizedRect = .full) -> (rgba: [UInt8], width: Int) {
        let w = Int((inner.width * Double(width)).rounded()), h = Int((inner.height * Double(height)).rounded())
        let part = cropped(x: Int((inner.x * Double(width)).rounded()), y: Int((inner.y * Double(height)).rounded()), width: w, height: h)
        return (OutputEncoder.rgba8(part, space: .displayP3), w)
    }
}
