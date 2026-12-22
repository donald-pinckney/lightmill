/// Which page of tools Develop's inspector shows on the Mac, and with it whether the photo
/// is being cropped: cropping is being on the Geometry page, with no switch of its own that
/// could disagree with it.
public struct InspectorPages: Equatable, Sendable {
    public enum Page: Hashable, Sendable {
        /// Only what differs from the photo's start.
        case edited
        case group(ToolGroup)

        public static let all: [Page] = [.edited] + ToolGroup.allCases.map(Page.group)
        public static let geometry = Page.group(.geometry)
    }

    public private(set) var page: Page
    /// What Find is looking for. Its results show in place of the page.
    public var find = ""
    /// Where leaving Geometry goes back to: the last other page.
    private var previous: Page

    public init(page: Page) {
        self.page = page
        previous = page == .geometry ? .group(.light) : page
    }

    /// The Geometry page is showing: the photo shows the crop's frame.
    public var isCropping: Bool { page == .geometry && find.isEmpty }

    /// Shows a page, in place of Find's results if they were showing.
    public mutating func show(_ new: Page) {
        find = ""
        if page != .geometry { previous = page }
        page = new
    }

    /// The Crop key (C): to Geometry, or from there back to the page before it.
    public mutating func toggleCropping() { show(isCropping ? previous : .geometry) }
}
