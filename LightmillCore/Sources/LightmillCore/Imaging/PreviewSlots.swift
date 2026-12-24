import Foundation

/// What the editor shows of a photo, and whether a render that has just finished may still
/// be shown.
///
/// The preview is the whole photo (`edited`) and, zoomed in, a sharp piece of it (`detail`)
/// drawn over it, and the red picture of where a mask is (`overlay`) over both. Renders take a while, and by the time a piece is ready the photo can have
/// been cropped, straightened or zoomed out, or another one opened. So:
/// - a piece is only taken if it's the one wanted when it finishes, whatever was wanted
///   when it started;
/// - a piece, or an overlay, is only drawn over a render of the same photo in the same shape,
///   so the two can't disagree whichever finishes first.
///
/// Changes to light and color don't count: while a slider moves, each piece that finishes
/// is a step behind, and showing none of them would freeze the picture until it stops.
public struct PreviewSlots<Image> {
    public enum Slot: Hashable, Sendable { case edited, before, detail, overlay }

    /// What a render is of.
    public struct Subject: Hashable, Sendable {
        public var photo: String
        public var shape: RegionRender.Shape

        public init(photo: String, shape: RegionRender.Shape) { self.photo = photo; self.shape = shape }
    }

    /// A zoomed-in piece, as the view asks for it.
    public struct Piece: Hashable, Sendable {
        public var subject: Subject
        /// The part of the finished photo, as fractions of it.
        public var region: NormalizedRect
        /// How wide the whole finished photo is on screen at this zoom, in pixels.
        public var photoWidthOnScreen: Double

        public init(subject: Subject, region: NormalizedRect, photoWidthOnScreen: Double) {
            self.subject = subject; self.region = region; self.photoWidthOnScreen = photoWidthOnScreen
        }
    }

    private var shown: [Slot: (image: Image, subject: Subject)] = [:]
    /// The piece the view needs now, or nil when the whole photo is sharp enough.
    public private(set) var wanted: Piece?

    public init() {}

    /// The image to draw for a slot.
    public subscript(slot: Slot) -> Image? {
        guard let entry = shown[slot] else { return nil }
        if slot == .detail || slot == .overlay, entry.subject != shown[.edited]?.subject { return nil }
        return entry.image
    }

    /// What the whole photo on screen is a render of.
    public var subject: Subject? { shown[.edited]?.subject }

    /// Shows a render of the whole photo. Returns the image it replaces.
    public mutating func show(_ image: Image, in slot: Slot, of subject: Subject) -> Image? {
        precondition(slot != .detail, "pieces go through finish(_:for:)")
        return shown.updateValue((image, subject), forKey: slot)?.image
    }

    /// Takes an image away, and returns it.
    public mutating func hide(_ slot: Slot) -> Image? { shown.removeValue(forKey: slot)?.image }

    /// Asks for a piece. The one shown stays until this one is ready, if it's of the same
    /// thing; nil, or a piece of something else, takes it away. Returns the image taken away.
    public mutating func want(_ piece: Piece?) -> Image? {
        wanted = piece
        guard let old = shown[.detail], old.subject != piece?.subject else { return nil }
        shown[.detail] = nil
        return old.image
    }

    /// A piece is rendered: shows it if it's still the one wanted. Returns the image that's
    /// free now: the one it replaces, or `image` itself.
    public mutating func finish(_ image: Image, for piece: Piece) -> (shown: Bool, free: Image?) {
        guard piece == wanted else { return (false, image) }
        return (true, shown.updateValue((image, piece.subject), forKey: .detail)?.image)
    }
}
