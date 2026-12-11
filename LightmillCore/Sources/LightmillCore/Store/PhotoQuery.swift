import Foundation

/// Lightmill's one query model: the filters in the search field, a smart album's rules, the
/// culling queue and the sidebar's views are all `PhotoQuery`s.
///
/// A photo matches if it matches every filter in `all`, at least one filter in each group
/// of `any`, and the `expression` (filters combined with and / or / except, left to right;
/// the filter bar's). Photos in the trash are left out unless a filter asks for them.
///
/// Smart albums store their query as JSON, synced. Each device evaluates it locally.
public struct PhotoQuery: Codable, Equatable, Hashable, Sendable {
    public var all: [PhotoFilter]
    public var any: [[PhotoFilter]]
    public var expression: FilterExpression
    public var sort: PhotoSort
    public var descending: Bool

    public init(all: [PhotoFilter] = [], any: [[PhotoFilter]] = [], expression: FilterExpression = FilterExpression(),
                sort: PhotoSort = .captureTime, descending: Bool = false) {
        self.all = all; self.any = any; self.expression = expression; self.sort = sort; self.descending = descending
    }

    enum CodingKeys: String, CodingKey { case all, any, expression, sort, descending }

    /// Smart albums saved before expressions existed have none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        all = try c.decode([PhotoFilter].self, forKey: .all)
        any = try c.decode([[PhotoFilter]].self, forKey: .any)
        expression = try c.decodeIfPresent(FilterExpression.self, forKey: .expression) ?? FilterExpression()
        sort = try c.decode(PhotoSort.self, forKey: .sort)
        descending = try c.decode(Bool.self, forKey: .descending)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(all, forKey: .all)
        try c.encode(any, forKey: .any)
        if !expression.isEmpty { try c.encode(expression, forKey: .expression) }
        try c.encode(sort, forKey: .sort)
        try c.encode(descending, forKey: .descending)
    }

    /// Photos with no stars that aren't rejected: the default culling queue.
    public static let unmarked = PhotoQuery(all: [.unmarked])
}

public indirect enum PhotoFilter: Codable, Equatable, Hashable, Sendable {
    /// Stars, inclusive.
    case rating(min: Int, max: Int)
    case rejected(Bool)
    /// No stars and not rejected.
    case unmarked
    /// Has this colour label (0 red … 4 purple).
    case colorLabel(Int)
    /// Has this keyword or any keyword under it.
    case keyword(String)
    case hasKeywords(Bool)
    /// In an album; for a smart album, matches its query; for a folder, matches any
    /// album in it.
    case album(String)
    /// In at least one (manual) album.
    case inAnyAlbum(Bool)
    case shoot(String)
    case stack(String)
    /// Captured in [from, to).
    case captured(from: Date?, to: Date?)
    case capturedInLast(days: Int)
    case addedInLast(days: Int)
    /// Make or model contains the text.
    case camera(String)
    case lens(String)
    /// File name, title, description or a keyword's name contains the text.
    case text(String)
    /// Edited away from Lightmill's defaults.
    case edited(Bool)
    /// This device has the original file.
    case originalOnThisDevice(Bool)
    /// Lightmill's cloud storage has the original file.
    case originalInCloud(Bool)
    case trashed(Bool)
    case not(PhotoFilter)
}

extension PhotoFilter {
    /// What a filter is about. Search tokens of one kind are alternatives (see
    /// `PhotoQuery.narrowed(by:)`); `nil` for filters that always narrow.
    public enum Kind: Hashable, Sendable {
        /// Stars and flags (rejected, unmarked).
        case rating
        case colorLabel, keyword, album, shoot, stack, captureDate, camera, lens
    }

    public var kind: Kind? {
        switch self {
        case .rating, .rejected, .unmarked: .rating
        case .colorLabel: .colorLabel
        case .keyword: .keyword
        case .album: .album
        case .shoot: .shoot
        case .stack: .stack
        case .captured, .capturedInLast: .captureDate
        case .camera: .camera
        case .lens: .lens
        case .hasKeywords, .inAnyAlbum, .addedInLast, .text, .edited, .originalOnThisDevice,
             .originalInCloud, .trashed, .not: nil
        }
    }
}

extension PhotoQuery {
    /// This query narrowed by search filters. Filters of different kinds must all match;
    /// several of one kind are alternatives, as in a filter bar: red or green, Iceland or
    /// Norway, three stars or more or rejected. Typed words (`.text`) and the other
    /// kindless filters each narrow.
    public func narrowed(by filters: [PhotoFilter]) -> PhotoQuery {
        var q = self
        var groups: [PhotoFilter.Kind: [PhotoFilter]] = [:]
        var order: [PhotoFilter.Kind] = []
        for f in filters {
            guard let kind = f.kind else { if !q.all.contains(f) { q.all.append(f) }; continue }
            if groups[kind] == nil { order.append(kind) }
            if !(groups[kind]?.contains(f) ?? false) { groups[kind, default: []].append(f) }
        }
        for kind in order {
            let group = groups[kind]!
            if group.count == 1 { q.all.append(group[0]) } else { q.any.append(group) }
        }
        return q
    }
}

public enum PhotoSort: String, Codable, Hashable, Sendable {
    case captureTime, addedTime, editTime, filename, rating
    /// An album's own order, for a query whose `all` includes an album filter (falls back
    /// to capture time otherwise).
    case albumOrder
}

extension LightmillStore {
    /// Photos matching a query, in its order. With `collapseStacks`, each stack is
    /// represented by one entry (its cover if the cover matches, otherwise its first
    /// matching photo) whose `stackSize` says how many matching photos it stands for.
    public func photos(matching query: PhotoQuery, collapseStacks: Bool = false) throws -> [PhotoSummary] {
        var compiler = QueryCompiler(store: self, now: currentDate)
        let clause = try compiler.compile(query)
        let order = try compiler.order(query)
        var results = try summaries(where: clause, compiler.params, order: order)
        if collapseStacks { results = try collapse(results) }
        return results
    }

    public func count(matching query: PhotoQuery) throws -> Int {
        var compiler = QueryCompiler(store: self, now: currentDate)
        let clause = try compiler.compile(query)
        return Int(try db.query("SELECT COUNT(*) AS n FROM photos p WHERE p.deleted = 0 AND (\(clause))", compiler.params)
            .first?["n"]?.int ?? 0)
    }

    /// A smart album's (or album's, or folder's) photos.
    public func photos(inAlbum id: String, collapseStacks: Bool = false) throws -> [PhotoSummary] {
        try photos(matching: PhotoQuery(all: [.album(id)], sort: .albumOrder), collapseStacks: collapseStacks)
    }

    func collapse(_ photos: [PhotoSummary]) throws -> [PhotoSummary] {
        var members: [String: [Int]] = [:]
        for (i, p) in photos.enumerated() { if let s = p.stackID { members[s, default: []].append(i) } }
        var keep: [Int: Int] = [:]  // index → stack size
        for (s, idx) in members {
            let cover = try stackCover(s)
            let chosen = idx.first { photos[$0].id == cover } ?? idx[0]
            keep[chosen] = idx.count
        }
        return photos.enumerated().compactMap { i, p in
            guard let s = p.stackID else { return p }
            guard let size = keep[i] else { _ = s; return nil }
            var out = p
            out.stackSize = size
            return out
        }
    }
}

/// Turns a query into SQL over `photos p`, with bound parameters.
struct QueryCompiler {
    let store: LightmillStore
    let now: Date
    var params: [SQLiteDatabase.Value] = []
    /// Smart albums being expanded, to stop a smart album that refers to itself.
    var expanding: Set<String> = []

    init(store: LightmillStore, now: Date) { self.store = store; self.now = now }

    static func field(_ name: String) -> String {
        "(SELECT value FROM photo_fields f WHERE f.photo_id = p.id AND f.field = '\(name)' AND f.deleted = 0)"
    }

    static func like(_ text: String) -> String {
        "%" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"
    }

    mutating func compile(_ q: PhotoQuery) throws -> String {
        var parts = try q.all.map { try compile($0) }
        for group in q.any where !group.isEmpty {
            parts.append("(" + (try group.map { try compile($0) }).joined(separator: " OR ") + ")")
        }
        if !q.expression.isEmpty { parts.append(try compile(q.expression)) }
        if !q.mentionsTrash { parts.append("\(Self.field("removed_time")) IS NULL") }
        return parts.isEmpty ? "1" : parts.joined(separator: " AND ")
    }

    /// Left to right: each term combines with everything before it.
    mutating func compile(_ e: FilterExpression) throws -> String {
        var sql = ""
        for (i, t) in e.terms.enumerated() {
            let f = try compile(t.filter)
            if i == 0 { sql = t.op == .except ? "NOT (\(f))" : "(\(f))"; continue }
            switch t.op {
            case .and: sql = "(\(sql) AND (\(f)))"
            case .or: sql = "(\(sql) OR (\(f)))"
            case .except: sql = "(\(sql) AND NOT (\(f)))"
            }
        }
        return sql
    }

    mutating func bind(_ v: SQLiteDatabase.Value) -> String { params.append(v); return "?" }

    mutating func compile(_ f: PhotoFilter) throws -> String {
        let F = Self.field
        switch f {
        case let .rating(lo, hi):
            return "COALESCE(\(F("rating")), 0) BETWEEN \(bind(.int(Int64(lo)))) AND \(bind(.int(Int64(hi))))"
        case .rejected(let b):
            return "COALESCE(\(F("rejected")), 0) \(b ? "!=" : "=") 0"
        case .unmarked:
            return "COALESCE(\(F("rating")), 0) = 0 AND COALESCE(\(F("rejected")), 0) = 0"
        case .colorLabel(let n):
            return "(',' || COALESCE(\(F("color_labels")), '') || ',') LIKE \(bind(.text("%,\(n),%")))"
        case .keyword(let id):
            let ids = try store.keywordAndDescendants(id)
            let list = ids.sorted().map { bind(.text($0)) }.joined(separator: ", ")
            return "EXISTS (SELECT 1 FROM photo_keywords pk JOIN keywords k ON k.id = pk.keyword_id AND k.deleted = 0 "
                + "WHERE pk.photo_id = p.id AND pk.deleted = 0 AND pk.keyword_id IN (\(list)))"
        case .hasKeywords(let b):
            return "\(b ? "" : "NOT ")EXISTS (SELECT 1 FROM photo_keywords pk JOIN keywords k ON k.id = pk.keyword_id AND k.deleted = 0 "
                + "WHERE pk.photo_id = p.id AND pk.deleted = 0)"
        case .album(let id):
            return try albumClause(id)
        case .inAnyAlbum(let b):
            return "\(b ? "" : "NOT ")EXISTS (SELECT 1 FROM album_photos ap JOIN albums a ON a.id = ap.album_id AND a.deleted = 0 "
                + "WHERE ap.photo_id = p.id AND ap.deleted = 0)"
        case .shoot(let id):
            return "\(F("shoot")) = \(bind(.text(id)))"
        case .stack(let id):
            return "\(F("stack")) = \(bind(.text(id)))"
        case let .captured(from, to):
            var c: [String] = []
            if let from { c.append("p.capture_time >= \(bind(.double(from.timeIntervalSince1970)))") }
            if let to { c.append("p.capture_time < \(bind(.double(to.timeIntervalSince1970)))") }
            return c.isEmpty ? "p.capture_time IS NOT NULL" : c.joined(separator: " AND ")
        case .capturedInLast(let days):
            return "p.capture_time >= \(bind(.double(now.timeIntervalSince1970 - Double(days) * 86_400)))"
        case .addedInLast(let days):
            return "p.added_time >= \(bind(.double(now.timeIntervalSince1970 - Double(days) * 86_400)))"
        case .camera(let text):
            return "(COALESCE(p.maker, '') || ' ' || COALESCE(p.model, '')) LIKE \(bind(.text(Self.like(text)))) ESCAPE '\\'"
        case .lens(let text):
            return "COALESCE(p.lens, '') LIKE \(bind(.text(Self.like(text)))) ESCAPE '\\'"
        case .text(let text):
            // Words as typed: the start of the file name (or, for text with a digit in it,
            // anywhere in it: "4056" finds IMG_4056), and the start of any word in the
            // title, description or a keyword. Matching anywhere made "d" find the photos
            // whose file names end in .dng, which made no sense (the Mac session,
            // 2026-12-10).
            // Placeholders bind in the order they appear, one value each.
            let escaped = String(Self.like(text).dropFirst().dropLast())
            var sql = "(p.filename LIKE \(bind(.text(escaped + "%"))) ESCAPE '\\'"
            if text.contains(where: \.isNumber) { sql += " OR p.filename LIKE \(bind(.text(Self.like(text)))) ESCAPE '\\'" }
            sql += " OR (' ' || COALESCE(\(F("meta.title")), '')) LIKE \(bind(.text("% " + escaped + "%"))) ESCAPE '\\'"
            sql += " OR (' ' || COALESCE(\(F("meta.description")), '')) LIKE \(bind(.text("% " + escaped + "%"))) ESCAPE '\\'"
            sql += " OR EXISTS (SELECT 1 FROM photo_keywords pk JOIN keywords k ON k.id = pk.keyword_id AND k.deleted = 0"
                + " WHERE pk.photo_id = p.id AND pk.deleted = 0 AND (' ' || k.name) LIKE \(bind(.text("% " + escaped + "%"))) ESCAPE '\\')"
            // A colour label typed by name ("red", or the user's name for it) finds its
            // photos. Bound after the clauses above, in the order they appear.
            let typed = text.trimmingCharacters(in: .whitespaces).lowercased()
            for label in 0..<5 where store.colorLabelTitle(label).lowercased() == typed
                || LightmillStore.colorNames[label].lowercased() == typed {
                sql += " OR " + (try compile(.colorLabel(label)))
            }
            return sql + ")"
        case .edited(let b):
            return "\(F("edit_time")) IS \(b ? "NOT " : "")NULL"
        case .originalOnThisDevice(let b):
            return "\(b ? "" : "NOT ")EXISTS (SELECT 1 FROM originals o WHERE o.photo_id = p.id AND o.deleted = 0 "
                + "AND o.kind = 'device' AND o.device_id = \(bind(.text(store.deviceID))))"
        case .originalInCloud(let b):
            return "\(b ? "" : "NOT ")EXISTS (SELECT 1 FROM originals o WHERE o.photo_id = p.id AND o.deleted = 0 AND o.kind = 'scenic')"
        case .trashed(let b):
            return "\(F("removed_time")) IS \(b ? "NOT " : "")NULL"
        case .not(let inner):
            return "NOT (\(try compile(inner)))"
        }
    }

    /// Albums match their members, smart albums their query, folders any album inside.
    /// Missing albums, unreadable queries and smart albums that refer back to themselves
    /// match nothing.
    mutating func albumClause(_ id: String) throws -> String {
        guard let album = try store.album(id) else { return "0" }
        switch album.kind {
        case .album:
            return "EXISTS (SELECT 1 FROM album_photos ap WHERE ap.album_id = \(bind(.text(id))) AND ap.photo_id = p.id AND ap.deleted = 0)"
        case .smart:
            guard let query = album.query, !expanding.contains(id) else { return "0" }
            expanding.insert(id)
            defer { expanding.remove(id) }
            var inner = query
            // The smart album's own trash rule doesn't apply inside another query.
            if !query.mentionsTrash { inner.all.append(.trashed(false)) }
            return "(" + (try compile(inner)) + ")"
        case .folder:
            let children = try store.albums(in: id).map(\.id)
            guard !children.isEmpty else { return "0" }
            return "(" + (try children.map { try albumClause($0) }).joined(separator: " OR ") + ")"
        }
    }

    mutating func order(_ q: PhotoQuery) throws -> String {
        let dir = q.descending ? "DESC" : "ASC"
        let tie = "p.filename \(dir), p.version \(dir), p.id"
        switch q.sort {
        case .captureTime: return "p.capture_time IS NULL, p.capture_time \(dir), \(tie)"
        case .addedTime: return "p.added_time \(dir), \(tie)"
        case .editTime: return "\(Self.field("edit_time")) IS NULL, \(Self.field("edit_time")) \(dir), \(tie)"
        case .filename: return tie
        case .rating: return "COALESCE(\(Self.field("rating")), 0) \(dir), p.capture_time, \(tie)"
        case .albumOrder:
            for case .album(let id) in q.all {
                guard let a = try store.album(id), a.kind == .album else { continue }
                return "(SELECT ap.position FROM album_photos ap WHERE ap.album_id = \(bind(.text(id))) AND ap.photo_id = p.id "
                    + "AND ap.deleted = 0) \(dir), p.id"
            }
            return "p.capture_time IS NULL, p.capture_time \(dir), \(tie)"
        }
    }
}

// MARK: - Browsing by date

public enum DateGranularity: Sendable { case year, month, day }

/// Photos grouped by capture date, for Years / Months / Days.
public struct DateGroup: Equatable, Sendable {
    /// The start of the year, month or day; nil for photos without a capture time.
    public var start: Date?
    public var photoIDs: [String]
}

public enum DateGrouping {
    /// Groups photos (in the order given) by capture date. Undated photos come last.
    public static func group(_ photos: [PhotoSummary], by granularity: DateGranularity,
                             calendar: Calendar = .current) -> [DateGroup] {
        let component: Calendar.Component = switch granularity { case .year: .year; case .month: .month; case .day: .day }
        var groups: [DateGroup] = []
        var index: [Date: Int] = [:]
        var undated: [String] = []
        for p in photos {
            guard let t = p.info.captureTime, let start = calendar.dateInterval(of: component, for: t)?.start else {
                undated.append(p.id)
                continue
            }
            if let i = index[start] {
                groups[i].photoIDs.append(p.id)
            } else {
                index[start] = groups.count
                groups.append(DateGroup(start: start, photoIDs: [p.id]))
            }
        }
        if !undated.isEmpty { groups.append(DateGroup(start: nil, photoIDs: undated)) }
        return groups
    }
}
