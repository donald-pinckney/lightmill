import Foundation

/// Brings a branch back in: another version of the picture, made from any node before, is mixed
/// into the one under it. How much is the node's opacity, for each pixel through its mask if it
/// has one.
///
/// The picture under it is the node's `Link.image` input, as every tool's is, so an edit's path
/// is still one line. The branch is its `Link.over` input. With no branch it does nothing.
public struct MixModule: Tool {
    public static let displayName = localized("Mix", comment: "A module (editing tool): mixes a branch of an edit back in")

    /// What's made of the two pictures. All of them work on light, a scene's or a display's.
    public enum Mode: Int32, CaseIterable, Sendable {
        /// The branch takes the place of what's under it.
        case normal
        /// Their light together: a glow.
        case add
        case multiply
        /// The light together too, but never more than white: as two projectors would look if
        /// white were the most there is. So it's only for pictures after tone mapping.
        case screen
    }

    public var mode = Mode.normal

    public init() {}
    public init(_ mode: Mode) { self.mode = mode }

    public static let tool = ToolID.mix
    public static let format: [ToolSetting<Self>] = [
        .choice("mode", \.modeNumber, [("normal", Mode.normal.rawValue), ("add", Mode.add.rawValue), ("multiply", Mode.multiply.rawValue), ("screen", Mode.screen.rawValue)],
                other: "normal"),
    ]
    private var modeNumber: Int32 {
        get { mode.rawValue }
        set { mode = Mode(rawValue: newValue) ?? .normal }
    }

    /// A mix has two pictures (`process(_:over:)`). On one alone it does nothing.
    public func process(_ image: inout ImageBuffer, context: RenderContext) {}

    /// Makes `image` the mix at full strength. They have the same size.
    func process(_ image: inout ImageBuffer, over branch: ImageBuffer) {
        guard mode != .normal else { return image = branch }
        let mode = mode, count = image.pixelCount
        image.pixels.withUnsafeMutableBufferPointer { under in
            branch.pixels.withUnsafeBufferPointer { over in
                let under = under.baseAddress!, over = over.baseAddress!
                Parallel.forChunks(count: count) { range in
                    for i in range {
                        for c in 4 * i..<4 * i + 3 {
                            let u = under[c], o = over[c]
                            switch mode {
                            case .normal: under[c] = o
                            case .add: under[c] = u + o
                            case .multiply: under[c] = u * o
                            case .screen:
                                let a = clamp(u, 0, 1), b = clamp(o, 0, 1)
                                under[c] = a + b - a * b
                            }
                        }
                    }
                }
            }
        }
    }
}
