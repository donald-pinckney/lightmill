import Foundation
import LightmillCore

/// What a library view shows: a sidebar item. Each is a `PhotoQuery`; the search field's
/// tokens narrow it further.
enum LibraryScope: Hashable, Codable {
    /// Everything except rejects (rejects stay out of the main view).
    case allPhotos
    /// Unmarked photos: the culling queue.
    case toCull
    case rejected
    case trash
    case shoot(String)
    /// An album, smart album or folder.
    case album(String)
    case keyword(String)
    case label(Int)
    /// One stack, expanded.
    case stack(String)

    var query: PhotoQuery {
        switch self {
        case .allPhotos: PhotoQuery(all: [.rejected(false)])
        case .toCull: .unmarked
        case .rejected: PhotoQuery(all: [.rejected(true)])
        case .trash: PhotoQuery(all: [.trashed(true)], sort: .captureTime, descending: true)
        case .shoot(let id): PhotoQuery(all: [.shoot(id)])
        case .album(let id): PhotoQuery(all: [.album(id)], sort: .albumOrder)
        case .keyword(let id): PhotoQuery(all: [.keyword(id)])
        case .label(let n): PhotoQuery(all: [.colorLabel(n)])
        case .stack(let id): PhotoQuery(all: [.stack(id)])
        }
    }

    @MainActor
    func title(_ library: Library) -> String {
        switch self {
        case .allPhotos: String(localized: "All Photos")
        case .toCull: String(localized: "To Cull")
        case .rejected: String(localized: "Rejected")
        case .trash: String(localized: "Trash")
        case .shoot(let id): library.shoots.first { $0.id == id }?.name ?? String(localized: "Shoot")
        case .album(let id): library.album(id)?.name ?? String(localized: "Album")
        case .keyword(let id): library.keyword(id)?.name ?? String(localized: "Keyword")
        case .label(let n): library.labelTitle(n)
        case .stack: String(localized: "Stack")
        }
    }

    @MainActor
    func symbol(_ library: Library) -> String {
        switch self {
        case .allPhotos: "photo.on.rectangle"
        case .toCull: "rectangle.stack.badge.play"
        case .rejected: "xmark.circle"
        case .trash: "trash"
        case .shoot: "camera"
        case .album(let id):
            switch library.album(id)?.kind {
            case .folder: "folder"
            case .smart: "gearshape"
            default: "rectangle.stack"
            }
        case .keyword: "tag"
        case .label: "circle.fill"
        case .stack: "square.stack"
        }
    }

    /// Views in the user's own order (manual albums) aren't grouped by date.
    @MainActor
    func isManualAlbum(_ library: Library) -> Bool {
        if case .album(let id) = self { return library.album(id)?.kind == .album }
        return false
    }

    var albumID: String? { if case .album(let id) = self { return id }; return nil }

    /// Stacks show as one photo, except in the trash and inside a stack.
    var collapsesStacks: Bool {
        switch self {
        case .trash, .stack: false
        default: true
        }
    }
}

/// A search suggestion; choosing one adds its filter to the filter bar.
struct SearchToken: Identifiable, Hashable {
    let filter: PhotoFilter
    var id: PhotoFilter { filter }
}

/// The search: typed words, and the filter bar's sentence.
struct SearchState: Equatable {
    var text = ""
    var expression = FilterExpression()

    var isEmpty: Bool { expression.isEmpty && text.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The search field's tokens: always none, since a chosen suggestion goes to the
    /// filter bar (where it can be combined), and the typed text it came from goes.
    var tokens: [SearchToken] {
        get { [] }
        set {
            for t in newValue { expression.add(t.filter) }
            if !newValue.isEmpty { text = "" }
        }
    }

    /// The search as a smart album's query: the whole of it as one sentence (the filter
    /// bar's, then the scope's own rules and the typed text), so it can be edited as one.
    /// All Photos' "not rejected" isn't kept: a smart album shows rejects it matches.
    func smartAlbumQuery(in scope: LibraryScope) -> PhotoQuery {
        var q = query(in: scope)
        if scope == .allPhotos { q.all.removeAll { $0 == .rejected(false) } }
        return q.folded() ?? q
    }

    /// The scope's query, narrowed by the filter bar and the typed text.
    func query(in scope: LibraryScope) -> PhotoQuery {
        var q = scope.query
        q.expression = expression
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { q.all.append(.text(t)) }
        // Searching from All Photos includes rejects only if asked for.
        if scope == .allPhotos, expression.terms.contains(where: { $0.filter == .rejected(true) && $0.op != .except }) {
            q.all.removeAll { $0 == .rejected(false) }
        }
        return q
    }
}
