/// Which page of tools Develop's inspector shows on the Mac, and with it whether the photo
/// is being cropped: cropping is being on the Geometry page, with no switch of its own that
/// could disagree with it. Also whether they're the whole photo's or one mask's, and what's
/// open on them, so which controls are showing.
public struct InspectorPages: Equatable, Sendable {
    public enum Page: Hashable, Sendable {
        /// Only what differs from the photo's start.
        case edited
        case group(ToolGroup)
        /// The photo's masks, and adding one.
        case masks

        public static let all: [Page] = [.edited] + ToolGroup.allCases.map(Page.group) + [.masks]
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
    /// Also while cropping.
    private var chosenMask: NodeID?
    /// The gradient that the next drag on the photo draws.
    public private(set) var drawing: ToolID?
    /// The red overlay stays on, not only while a handle is dragged.
    public private(set) var keepsOverlay = false

    public init(page: Page) {
        chosen = page
        previous = page == .geometry ? .group(.light) : page
    }

    /// The page showing: the chosen one, or Light in place of one that isn't there.
    public var page: Page { has(chosen) ? chosen : .group(.light) }

    public func has(_ page: Page) -> Bool {
        switch page {
        case .edited, .masks, .geometry: true
        case .group(let group): controls.contains { $0.group == group }
        }
    }

    /// The Geometry page is showing: the photo shows the crop's frame.
    public var isCropping: Bool { chosen == .geometry }

    /// Goes to a page, if it's there.
    public mutating func show(_ new: Page) {
        guard has(new) else { return }
        if !isCropping { previous = chosen }
        chosen = new
        if new != .masks { drawing = nil }
    }

    /// The Crop key (C): to Geometry, or from there back to the page before it.
    public mutating func toggleCropping() {
        if isCropping { chosen = previous } else { show(.geometry) }
    }

    // MARK: A mask's tools

    /// The mask whose tools the pages have, in place of the whole photo's. None while cropping,
    /// which is always of the whole photo; it's back after that.
    public var mask: NodeID? { isCropping ? nil : chosenMask }

    /// Turns the pages to a mask, or back to the whole photo.
    public mutating func choose(_ mask: NodeID?) {
        (chosenMask, drawing) = (mask, nil)
        if mask == nil { keepsOverlay = false } else if isCropping { show(.masks) }
    }

    /// The next drag on the photo draws a gradient, on the Masks page. Asked again, or without a
    /// tool, it doesn't.
    public mutating func draw(_ tool: ToolID?) {
        let new = tool == drawing ? nil : tool
        if new != nil { show(.masks) }
        drawing = new
    }

    /// A mask was drawn: it's chosen, and the page is the first one to adjust it with.
    public mutating func drew(_ mask: NodeID) {
        choose(mask)
        show(.group(.light))
    }

    /// Follows the edit. If the chosen mask is gone from it (deleted, or its drawing undone), the
    /// page is Masks: the sliders of the whole photo in its place would be moved by mistake.
    public mutating func use(_ masks: [PhotoMask]) {
        guard let chosenMask, !masks.contains(where: { $0.id == chosenMask }) else { return }
        choose(nil)
        if isCropping { previous = .masks } else { chosen = .masks }
    }

    /// O: keeps the red overlay on, or puts it away.
    public mutating func toggleOverlay() { keepsOverlay = mask != nil && !keepsOverlay }

    public enum Release: CaseIterable, Sendable { case drag, drawing, overlay, control, mask }

    /// What Escape lets go of, the innermost first: a drag of a handle, which is taken back; a
    /// gradient about to be drawn; the red overlay; the active control; the mask. The control
    /// comes before its mask, or the keyboard would go on to adjust the whole photo.
    ///
    /// - Returns: the one it was, for what isn't kept here (the drag and the control).
    public mutating func escape(isDragging: Bool, hasActiveControl: Bool) -> Release? {
        if isDragging { return .drag }
        if drawing != nil { drawing = nil; return .drawing }
        if mask != nil, keepsOverlay { keepsOverlay = false; return .overlay }
        if hasActiveControl { return .control }
        guard mask != nil else { return nil }
        choose(nil)
        return .mask
    }

    /// The tool's node that the pages change.
    public func node(_ tool: ToolID) -> NodeID { mask.map { NodeID(tool, in: $0) } ?? NodeID(tool) }

    /// The control with an id, of the mask or the whole photo.
    public func control(_ id: String) -> EditControl? { mask.map { EditControls.control(id, ofMask: $0) } ?? EditControls.control(id) }

    /// Every control of the mask or the whole photo, also those that this photo has no use for.
    public var allControls: [EditControl] { mask.map(EditControls.controls(ofMask:)) ?? EditControls.all }

    /// Those that are on the pages.
    public var controls: [EditControl] { allControls.filter(tools.shows) }

    /// Whether a tool is on the pages.
    public func shows(_ tool: ToolID) -> Bool { mask == nil ? tools.shows(tool) : controls.contains { $0.tool == tool } }

    // MARK: Controls

    /// The controls showing, in reading order: what ↑ ↓ move between. `changed` is what
    /// differs from the photo's start (the Edited page).
    public func controls(changed: [EditControl]) -> [EditControl] {
        switch page {
        case .edited: return changed
        case .masks: return []
        case .group(let group):
            return controls.filter { c in
                guard c.group == group else { return false }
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
