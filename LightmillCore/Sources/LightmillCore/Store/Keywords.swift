import Foundation

/// A keyword in the hierarchy ("Places › Iceland › Reykjavík").
public struct Keyword: Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// nil for a top-level keyword.
    public var parentID: String?
}

/// Keywords are objects with stable ids, and photos link to them by id, so renaming or
/// moving a keyword is one row whatever its number of photos.
///
/// A keyword's id comes from its parent and its normalised name when it's created, so two
/// devices that both create "Iceland" under "Places" while offline converge on one
/// keyword instead of two. A rename keeps the id.
extension LightmillStore {
    // MARK: Identity

    /// Case-, width- and composition-insensitive form of a keyword name, with whitespace
    /// collapsed.
    public static func normalizedKeywordName(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func cleanedName(_ name: String) -> String {
        name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The id a keyword gets when created: a hash of its parent's id and normalised name.
    public static func keywordID(name: String, parentID: String?) -> String {
        "kw-" + fnv1a64(Array(((parentID ?? "") + "\u{1f}" + normalizedKeywordName(name)).utf8))
    }

    static func fnv1a64(_ bytes: [UInt8]) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in bytes { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        return String(format: "%016llx", h)
    }

    /// darktable and Lightroom write hierarchies as "a|b|c".
    public static func keywordPath(fromDarktableTag tag: String) -> [String] {
        tag.split(separator: "|").map { cleanedName(String($0)) }.filter { !$0.isEmpty }
    }

    // MARK: Reading

    func keyword(from r: [String: SQLiteDatabase.Value]) -> Keyword {
        let parent = r["parent_id"]?.string
        return Keyword(id: r["id"]?.string ?? "", name: r["name"]?.string ?? "", parentID: parent?.isEmpty == true ? nil : parent)
    }

    public func keyword(_ id: String) throws -> Keyword? {
        try live("keywords", where: "id = ?", [.text(id)]).first.map(keyword(from:))
    }

    /// Every keyword, in no particular order.
    public func allKeywords() throws -> [Keyword] {
        try live("keywords", where: "1", []).map(keyword(from:))
    }

    public func childKeywords(of parentID: String?) throws -> [Keyword] {
        try live("keywords", where: "COALESCE(parent_id, '') = ?", [.text(parentID ?? "")]).map(keyword(from:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The keyword and its ancestors, top-level first. A keyword whose parent is missing
    /// (deleted on another device) is treated as top-level.
    public func keywordPath(_ id: String) throws -> [Keyword] {
        var path: [Keyword] = []
        var seen: Set<String> = []
        var next: String? = id
        while let current = next, !seen.contains(current), let k = try keyword(current) {
            path.insert(k, at: 0)
            seen.insert(current)
            next = k.parentID
        }
        return path
    }

    /// The keyword and everything below it.
    public func keywordAndDescendants(_ id: String) throws -> Set<String> {
        let all = try allKeywords()
        var children: [String: [String]] = [:]
        for k in all { children[k.parentID ?? "", default: []].append(k.id) }
        var out: Set<String> = []
        var stack = [id]
        while let k = stack.popLast() {
            guard out.insert(k).inserted else { continue }
            stack.append(contentsOf: children[k] ?? [])
        }
        return out
    }

    /// A photo's keywords (only ones that still exist).
    public func keywords(for photoID: String) throws -> [Keyword] {
        try db.query("""
            SELECT k.* FROM photo_keywords pk JOIN keywords k ON k.id = pk.keyword_id AND k.deleted = 0
            WHERE pk.photo_id = ? AND pk.deleted = 0
            """, [.text(photoID)]).map(keyword(from:))
    }

    /// A photo's keywords as name paths, sorted: [["Places", "Iceland"], ["waterfall"]].
    public func keywordPaths(for photoID: String) throws -> [[String]] {
        try keywords(for: photoID).map { try keywordPath($0.id).map(\.name) }
            .sorted { $0.joined(separator: "|").localizedStandardCompare($1.joined(separator: "|")) == .orderedAscending }
    }

    /// Photos carrying this keyword directly (not through a keyword under it).
    public func photoIDs(withKeyword id: String) throws -> Set<String> {
        Set(try live("photo_keywords", where: "keyword_id = ?", [.text(id)]).compactMap { $0["photo_id"]?.string })
    }

    /// How many photos (not in the trash) carry each keyword directly.
    public func keywordPhotoCounts() throws -> [String: Int] {
        var out: [String: Int] = [:]
        for r in try db.query("""
            SELECT pk.keyword_id AS k, COUNT(*) AS n FROM photo_keywords pk
            JOIN photos p ON p.id = pk.photo_id AND p.deleted = 0
            WHERE pk.deleted = 0 AND NOT EXISTS (SELECT 1 FROM photo_fields f WHERE f.photo_id = p.id
                AND f.field = 'removed_time' AND f.deleted = 0 AND f.value IS NOT NULL)
            GROUP BY pk.keyword_id
            """) {
            if let k = r["k"]?.string { out[k] = Int(r["n"]?.int ?? 0) }
        }
        return out
    }

    /// Type-ahead: keywords matching what's been typed, as full paths, best first.
    /// A keyword whose own name starts with the text beats one with an ancestor that
    /// does, which beats one that merely contains it; ties go to the more used keyword.
    public func suggestKeywords(_ text: String, limit: Int = 10) throws -> [[Keyword]] {
        let needle = Self.normalizedKeywordName(text)
        guard !needle.isEmpty else { return [] }
        let counts = try keywordPhotoCounts()
        var scored: [(rank: Int, uses: Int, path: [Keyword])] = []
        for k in try allKeywords() {
            let name = Self.normalizedKeywordName(k.name)
            let path = try keywordPath(k.id)
            let rank: Int
            if name.hasPrefix(needle) { rank = 0 }
            else if name.split(separator: " ").contains(where: { $0.hasPrefix(needle) }) { rank = 1 }
            else if path.dropLast().contains(where: { Self.normalizedKeywordName($0.name).hasPrefix(needle) }) { rank = 2 }
            else if name.contains(needle) { rank = 3 }
            else { continue }
            scored.append((rank, counts[k.id] ?? 0, path))
        }
        return scored.sorted {
            ($0.rank, -$0.uses, $0.path.count, $0.path.last?.name ?? "") < ($1.rank, -$1.uses, $1.path.count, $1.path.last?.name ?? "")
        }.prefix(limit).map(\.path)
    }

    // MARK: Writing

    /// Finds a live child of `parentID` with this name (ignoring case and the like).
    func existingKeyword(named name: String, parentID: String?) throws -> Keyword? {
        let n = Self.normalizedKeywordName(name)
        return try childKeywords(of: parentID).first { Self.normalizedKeywordName($0.name) == n }
    }

    /// Creates a keyword, or returns the existing one with that name in that place.
    @discardableResult
    public func createKeyword(_ name: String, parentID: String? = nil) throws -> String {
        let clean = Self.cleanedName(name)
        guard !clean.isEmpty else { throw StoreError.wrongKind(localized("a keyword needs a name")) }
        if let k = try existingKeyword(named: clean, parentID: parentID) { return k.id }
        if let parentID, try keyword(parentID) == nil { throw StoreError.notFound(localized("keyword")) }
        // The derived id may already belong to a keyword that was renamed since; then
        // add a suffix. (Devices doing this offline at the same moment may end up with
        // two keywords; merging fixes that.)
        var id = Self.keywordID(name: clean, parentID: parentID)
        var n = 2
        while let other = try keyword(id), Self.normalizedKeywordName(other.name) != Self.normalizedKeywordName(clean) {
            id = Self.keywordID(name: clean, parentID: parentID) + "-\(n)"
            n += 1
            _ = other
        }
        try write("keywords", key: ["id": .text(id)], values: ["name": .text(clean), "parent_id": parentID.map(SyncValue.text) ?? .null])
        return id
    }

    /// Finds or creates each level of a path; returns the last level's id.
    @discardableResult
    public func ensureKeyword(path: [String]) throws -> String {
        guard !path.isEmpty else { throw StoreError.wrongKind(localized("a keyword needs a name")) }
        var parent: String?
        for name in path { parent = try createKeyword(name, parentID: parent) }
        return parent!
    }

    public func addKeyword(_ id: String, to photoIDs: [String]) throws {
        guard try keyword(id) != nil else { throw StoreError.notFound(localized("keyword")) }
        try undoable(localized("Add Keyword", comment: "An undo step")) {
            for p in photoIDs where try !hasKeyword(id, p) {
                try write("photo_keywords", key: ["photo_id": .text(p), "keyword_id": .text(id)])
            }
        }
    }

    /// Adds a keyword given as a path, creating it if needed. Returns its id.
    @discardableResult
    public func addKeyword(path: [String], to photoIDs: [String]) throws -> String {
        try undoable(localized("Add Keyword", comment: "An undo step")) {
            let id = try ensureKeyword(path: path)
            try addKeyword(id, to: photoIDs)
            return id
        }
    }

    public func removeKeyword(_ id: String, from photoIDs: [String]) throws {
        try undoable(localized("Remove Keyword", comment: "An undo step")) {
            for p in photoIDs where try hasKeyword(id, p) {
                try write("photo_keywords", key: ["photo_id": .text(p), "keyword_id": .text(id)], deleted: true)
            }
        }
    }

    func hasKeyword(_ id: String, _ photoID: String) throws -> Bool {
        try !live("photo_keywords", where: "photo_id = ? AND keyword_id = ?", [.text(photoID), .text(id)]).isEmpty
    }

    public func renameKeyword(_ id: String, to name: String) throws {
        guard let k = try keyword(id) else { throw StoreError.notFound(localized("keyword")) }
        let clean = Self.cleanedName(name)
        guard !clean.isEmpty else { throw StoreError.wrongKind(localized("a keyword needs a name")) }
        if let other = try existingKeyword(named: clean, parentID: k.parentID), other.id != id {
            throw StoreError.duplicateName(clean)
        }
        try undoable(localized("Rename Keyword", comment: "An undo step")) {
            try write("keywords", key: ["id": .text(id)], values: ["name": .text(clean), "parent_id": k.parentID.map(SyncValue.text) ?? .null])
        }
    }

    /// Moves a keyword (and everything under it) under another, or to the top level.
    public func moveKeyword(_ id: String, under parentID: String?) throws {
        guard let k = try keyword(id) else { throw StoreError.notFound(localized("keyword")) }
        if let parentID {
            guard try keyword(parentID) != nil else { throw StoreError.notFound(localized("keyword")) }
            if try keywordAndDescendants(id).contains(parentID) { throw StoreError.wouldCreateCycle }
        }
        if let other = try existingKeyword(named: k.name, parentID: parentID), other.id != id {
            throw StoreError.duplicateName(k.name)
        }
        try undoable(localized("Move Keyword", comment: "An undo step")) {
            try write("keywords", key: ["id": .text(id)], values: ["name": .text(k.name), "parent_id": parentID.map(SyncValue.text) ?? .null])
        }
    }

    /// Deletes a keyword and everything under it, and removes them from their photos.
    public func deleteKeyword(_ id: String) throws {
        try undoable(localized("Delete Keyword", comment: "An undo step")) {
            for k in try keywordAndDescendants(id) {
                for r in try live("photo_keywords", where: "keyword_id = ?", [.text(k)]) {
                    try write("photo_keywords", key: ["photo_id": r["photo_id"].map { SyncValue($0) } ?? .null, "keyword_id": .text(k)],
                              deleted: true)
                }
                if let row = try keyword(k) {
                    try write("keywords", key: ["id": .text(k)],
                              values: ["name": .text(row.name), "parent_id": row.parentID.map(SyncValue.text) ?? .null], deleted: true)
                }
            }
        }
    }

    /// Merges one keyword into another: its photos and its children move to the target
    /// (children with the same name merge too), and it's deleted.
    public func mergeKeyword(_ id: String, into target: String) throws {
        guard id != target else { return }
        guard let source = try keyword(id), try keyword(target) != nil else { throw StoreError.notFound(localized("keyword")) }
        if try keywordAndDescendants(id).contains(target) { throw StoreError.wouldCreateCycle }
        try undoable(localized("Merge Keywords", comment: "An undo step")) {
            let photos = try live("photo_keywords", where: "keyword_id = ?", [.text(id)]).compactMap { $0["photo_id"]?.string }
            try addKeyword(target, to: photos)
            for child in try childKeywords(of: id) {
                if let same = try existingKeyword(named: child.name, parentID: target) {
                    try mergeKeyword(child.id, into: same.id)
                } else {
                    try write("keywords", key: ["id": .text(child.id)], values: ["name": .text(child.name), "parent_id": .text(target)])
                }
            }
            try removeKeyword(id, from: photos)
            try write("keywords", key: ["id": .text(id)],
                      values: ["name": .text(source.name), "parent_id": source.parentID.map(SyncValue.text) ?? .null], deleted: true)
        }
    }
}
