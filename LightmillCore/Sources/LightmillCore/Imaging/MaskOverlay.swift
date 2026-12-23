/// The red picture that's laid over the photo to show where a mask is: half covered where the mask
/// is 1, and nothing where it's 0.
public enum MaskOverlay {
    /// How much of the photo it covers at most.
    public static let alpha: Float = 0.5

    /// 8-bit RGBA with the color multiplied by the alpha, from `Pipeline.mask`: the first of each
    /// pixel's four numbers.
    public static func rgba8(_ mask: ImageBuffer) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: mask.pixels.count)
        for i in stride(from: 0, to: out.count, by: 4) {
            let a = UInt8(min(max(mask.pixels[i], 0), 1) * alpha * 255 + 0.5)
            (out[i], out[i + 3]) = (a, a)
        }
        return out
    }
}
