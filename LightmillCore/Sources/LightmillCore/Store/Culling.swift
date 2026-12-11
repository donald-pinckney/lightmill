import Foundation

/// Card-swipe culling: a queue of photos, decided one at a time. Swipe right keeps (one
/// star if the photo has none), swipe left rejects, Skip leaves it undecided, and a star
/// button keeps it with that many stars. Each decision moves to the next photo; Undo
/// brings the last one back and restores its marks.
///
/// The queue is fixed when the session starts, so photos don't disappear or reshuffle
/// while you're in it, even if marks change on another device.
public final class CullSession {
    public enum Decision: Equatable, Sendable {
        case keep, reject, skip
        /// Keep with exactly this many stars (1–5).
        case rate(Int)
    }

    struct Step {
        let index: Int
        let photoID: String
        let decision: Decision
        let rating: Int
        let rejected: Bool
    }

    public let store: LightmillStore
    public private(set) var queue: [String]
    /// Index of the current photo in `queue`; equals `queue.count` when done.
    public private(set) var position = 0
    var steps: [Step] = []

    public init(store: LightmillStore, photoIDs: [String]) {
        self.store = store
        self.queue = photoIDs
    }

    /// A session over a query's photos (by default, everything not yet marked).
    public convenience init(store: LightmillStore, query: PhotoQuery = .unmarked) throws {
        self.init(store: store, photoIDs: try store.photos(matching: query).map(\.id))
    }

    public var current: String? { position < queue.count ? queue[position] : nil }
    public var isFinished: Bool { position >= queue.count }
    /// Photos left, counting the current one.
    public var remaining: Int { max(0, queue.count - position) }
    /// Each photo's latest decision: a photo gone back to and decided again counts once.
    var latest: [String: Decision] { Dictionary(steps.map { ($0.photoID, $0.decision) }, uniquingKeysWith: { _, b in b }) }
    public var kept: Int { latest.values.filter { if case .reject = $0 { return false }; return $0 != .skip }.count }
    /// The last decision, for feedback (haptics, animation direction).
    public var lastDecision: Decision? { steps.last?.decision }
    public var rejected: Int { latest.values.filter { $0 == .reject }.count }
    public var canUndo: Bool { !steps.isEmpty }

    /// The next few photos after the current one, to have their previews ready.
    public func upcoming(_ n: Int) -> [String] {
        Array(queue.dropFirst(position + 1).prefix(n))
    }

    /// Decides the current photo and moves to the next.
    public func decide(_ decision: Decision) throws {
        guard let id = current else { return }
        let before = try store.summary(id)
        let rating = before?.rating ?? 0, wasRejected = before?.rejected ?? false
        switch decision {
        case .keep:
            if rating == 0 { try store.setRating(1, for: id) }
            if wasRejected { try store.setRejected(false, for: id) }
        case .reject:
            if !wasRejected { try store.setRejected(true, for: id) }
        case .rate(let stars):
            let n = min(max(stars, 1), 5)
            if rating != n { try store.setRating(n, for: id) }
            if wasRejected { try store.setRejected(false, for: id) }
        case .skip:
            break
        }
        steps.append(Step(index: position, photoID: id, decision: decision, rating: rating, rejected: wasRejected))
        position += 1
    }

    /// Goes to the photo at `index` in the queue without deciding anything (clicking it in
    /// a filmstrip). Decisions already made stay, and undo still takes back the last one.
    public func move(to index: Int) {
        position = min(max(index, 0), queue.count)
    }

    /// The decision made on a photo in this session, if any (its latest).
    public func decision(for photoID: String) -> Decision? { latest[photoID] }

    /// Brings back the last decided photo and restores the marks it had. Returns its id.
    @discardableResult
    public func undo() throws -> String? {
        guard let step = steps.popLast() else { return nil }
        if step.decision != .skip, let now = try store.summary(step.photoID) {
            if now.rating != step.rating { try store.setRating(step.rating, for: step.photoID) }
            if now.rejected != step.rejected { try store.setRejected(step.rejected, for: step.photoID) }
        }
        position = step.index
        return step.photoID
    }
}

/// Apply mode: pick a tool (a keyword, label, rating, album or reject), then tap photos
/// to toggle it on each.
public enum ApplyTool: Equatable, Hashable, Sendable {
    case keyword(String)
    case colorLabel(Int)
    case rating(Int)
    case album(String)
    case reject
}

extension LightmillStore {
    /// Whether a photo already has what the tool applies.
    public func has(_ tool: ApplyTool, _ photoID: String) throws -> Bool {
        switch tool {
        case .keyword(let id): return try hasKeyword(id, photoID)
        case .colorLabel(let n): return try summary(photoID)?.colorLabels.contains(n) ?? false
        case .rating(let n): return try summary(photoID)?.rating == n
        case .album(let id): return try !live("album_photos", where: "album_id = ? AND photo_id = ?", [.text(id), .text(photoID)]).isEmpty
        case .reject: return try summary(photoID)?.rejected ?? false
        }
    }

    /// Toggles a tool on photos and returns whether they now have it. For several photos
    /// (a selection), it's added to all of them unless they all have it already, in which
    /// case it's removed from all. A rating tool sets that many stars, or clears them if
    /// the photos already have exactly that many.
    @discardableResult
    public func toggle(_ tool: ApplyTool, on photoIDs: [String]) throws -> Bool {
        guard !photoIDs.isEmpty else { return false }
        let add = try !photoIDs.allSatisfy { try has(tool, $0) }
        try set(tool, add, on: photoIDs)
        return add
    }

    /// Gives photos the tool (`add`) or takes it off, as apply mode's drag across several
    /// does: one step to undo. Taking off a rating clears the stars.
    public func set(_ tool: ApplyTool, _ add: Bool, on photoIDs: [String]) throws {
        guard !photoIDs.isEmpty else { return }
        switch tool {
        case .keyword(let id):
            if add { try addKeyword(id, to: photoIDs) } else { try removeKeyword(id, from: photoIDs) }
        case .colorLabel(let n):
            try setColorLabel(n, add, for: photoIDs)
        case .rating(let n):
            try setRating(add ? n : 0, for: photoIDs)
        case .album(let id):
            if add { try addPhotos(photoIDs, toAlbum: id) } else { try removePhotos(photoIDs, fromAlbum: id) }
        case .reject:
            try setRejected(add, for: photoIDs)
        }
    }
}

extension PhotoSummary {
    /// The photo as it would be with the tool given (`add`) or taken off, for showing a
    /// change before it's made (apply mode's drag). Keywords and albums don't show on a
    /// summary, so they leave it as it is.
    public func applying(_ tool: ApplyTool, _ add: Bool) -> PhotoSummary {
        var p = self
        switch tool {
        case .colorLabel(let n): if add { p.colorLabels.insert(n) } else { p.colorLabels.remove(n) }
        case .rating(let n): if add { p.rating = n } else if p.rating == n { p.rating = 0 }
        case .reject: p.rejected = add
        case .keyword, .album: break
        }
        return p
    }
}
