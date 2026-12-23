/// Which page of tools Develop's inspector shows on the Mac, and with it whether the photo
/// is being cropped: cropping is being on the Geometry page, with no switch of its own that
/// could disagree with it. Also what's open on the pages, so which controls are showing.
public struct InspectorPages: Equatable, Sendable {
    public enum Page: Hashable, Sendable {
        /// Only what differs from the photo's start.
        case edited
        case group(ToolGroup)

        public static let all: [Page] = [.edited] + ToolGroup.allCases.map(Page.group)
        public static let geometry = Page.group(.geometry)
    }

    /// The page someone went to last. It stays that while `tools` leaves it out, so it's back
    /// with the next photo that has it.
    public private(set) var chosen: Page
    /// What the photo's edit can use. A page with nothing on it isn't there.
    public var tools = UsableTools(EditGraph(), photo: RenderContext())
    /// The Tone page's Mask group is open.
    public var maskOpen = false
    /// The color whose three sliders the Color Mixer shows.
    public var mixerColor = 0
    /// Where leaving Geometry goes back to: the last other page.
    private var previous: Page

    public init(page: Page) {
        chosen = page
        previous = page == .geometry ? .group(.light) : page
    }

    /// The page showing: the chosen one, or Light in place of one that isn't there.
    public var page: Page { has(chosen) ? chosen : .group(.light) }

    public func has(_ page: Page) -> Bool {
        if case .group(let group) = page { tools.shows(group) } else { true }
    }

    /// The Geometry page is showing: the photo shows the crop's frame.
    public var isCropping: Bool { page == .geometry }

    /// Goes to a page, if it's there.
    public mutating func show(_ new: Page) {
        guard has(new) else { return }
        if !isCropping { previous = chosen }
        chosen = new
    }

    /// The Crop key (C): to Geometry, or from there back to the page before it.
    public mutating func toggleCropping() {
        if isCropping { chosen = previous } else { show(.geometry) }
    }

    /// The controls showing, in reading order: what ↑ ↓ move between. `changed` is what
    /// differs from the photo's start (the Edited page).
    public func controls(changed: [EditControl]) -> [EditControl] {
        switch page {
        case .edited: return changed
        case .group(let group):
            return EditControls.controls(in: group).filter { c in
                guard tools.shows(c) else { return false }
                if Self.isMask(c) { return maskOpen }
                return Self.mixerColor(of: c).map { $0 == mixerColor } ?? true
            }
        }
    }

    /// Goes to where a control is, and opens the group it's in. Stays on a page that shows
    /// it already (Edited).
    public mutating func reveal(_ control: EditControl, changed: [EditControl]) {
        guard !controls(changed: changed).contains(where: { $0.id == control.id }) else { return }
        show(.group(control.group))
        if Self.isMask(control) { maskOpen = true }
        if let color = Self.mixerColor(of: control) { mixerColor = color }
    }

    static func isMask(_ control: EditControl) -> Bool { EditControls.mask.contains { $0.id == control.id } }

    /// Which of the Color Mixer's colors a control belongs to, if it's one of its.
    static func mixerColor(of control: EditControl) -> Int? {
        guard control.tool == ColorEqualizerModule.tool else { return nil }
        return EditControls.mixer.firstIndex { $0.id == control.id }.map { $0 / 3 }
    }
}
