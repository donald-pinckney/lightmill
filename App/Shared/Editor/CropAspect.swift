import CoreGraphics
import LightmillCore

/// A crop's aspect ratio choice. Stored in darktable's crop settings (its ratio fields:
/// −1/−1 free, 0/0 the photo's own, otherwise width/height), so darktable's crop tool
/// keeps it too.
enum CropAspect: Hashable, CaseIterable, Identifiable {
    case free, original, square, r4x5, r5x4, r3x2, r2x3, r16x9, r9x16

    var id: Self { self }

    /// What the choice is called, in the person's language.
    var title: String {
        switch self {
        case .free: String(localized: "Freeform", comment: "A crop with no fixed aspect ratio")
        case .original: String(localized: "Original", comment: "A crop with the photo's own aspect ratio")
        case .square: String(localized: "Square")
        case .r4x5: "4:5"
        case .r5x4: "5:4"
        case .r3x2: "3:2"
        case .r2x3: "2:3"
        case .r16x9: "16:9"
        case .r9x16: "9:16"
        }
    }

    var darktable: (Int32, Int32) {
        switch self {
        case .free: (-1, -1)
        case .original: (0, 0)
        case .square: (1, 1)
        case .r4x5: (4, 5)
        case .r5x4: (5, 4)
        case .r3x2: (3, 2)
        case .r2x3: (2, 3)
        case .r16x9: (16, 9)
        case .r9x16: (9, 16)
        }
    }

    init(_ crop: CropModule) {
        let pair = (crop.ratioNumerator, crop.ratioDenominator)
        self = Self.allCases.first { $0.darktable == pair } ?? .free
    }

    /// Width over height, or nil for free.
    func ratio(imageAspect: CGFloat) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return imageAspect
        default:
            let (w, h) = darktable
            return CGFloat(w) / CGFloat(h)
        }
    }

    /// The same choice after a quarter turn.
    var turned: CropAspect {
        switch self {
        case .r4x5: .r5x4
        case .r5x4: .r4x5
        case .r3x2: .r2x3
        case .r2x3: .r3x2
        case .r16x9: .r9x16
        case .r9x16: .r16x9
        default: self
        }
    }
}
