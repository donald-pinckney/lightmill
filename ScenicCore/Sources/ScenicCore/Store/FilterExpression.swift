import Foundation

/// Filters combined in a row, read left to right: `C ::= C op F | F`, with `op` one of
/// and, or, except (as in darktable's collection rules). Each step changes the photos so
/// far: "or" adds the term's photos, "and" keeps only those that also match it, "except"
/// takes its photos out. `Red or Purple and ★★★★+ except Rejected` is
/// `((Red ∪ Purple) ∩ ★★★★+) − Rejected`.
///
/// A first term with `except` means every photo but its own: `except Rejected or Red` is
/// `(¬Rejected) ∪ Red`. The first term's other ops mean nothing.
///
/// Shown as a sentence, with brackets where left-to-right reading differs from what a
/// reader would assume (see `shape`).
public struct FilterExpression: Codable, Equatable, Hashable, Sendable {
    public enum Op: String, Codable, Hashable, Sendable, CaseIterable {
        case and, or, except

        /// Whether the op adds photos ("or") rather than taking them away.
        var widens: Bool { self == .or }
    }

    public struct Term: Codable, Equatable, Hashable, Sendable {
        public var op: Op
        public var filter: PhotoFilter
        public init(_ op: Op, _ filter: PhotoFilter) { self.op = op; self.filter = filter }
    }

    public var terms: [Term]

    public init(_ terms: [Term] = []) { self.terms = terms }

    public var isEmpty: Bool { terms.isEmpty }
    public var filters: [PhotoFilter] { terms.map(\.filter) }
    public func contains(_ f: PhotoFilter) -> Bool { terms.contains { $0.filter == f } }
    public func index(of f: PhotoFilter) -> Int? { terms.firstIndex { $0.filter == f } }

    /// Adds a filter the way a filter bar would: a second label, keyword, album, star
    /// choice, date, camera or lens goes right after the others of its kind as an
    /// alternative ("Red or Purple"), so it widens that choice rather than everything
    /// before it; anything else narrows, at the end. `op` overrides the op (an excluded
    /// term goes at the end). Already present: nothing changes.
    public mutating func add(_ f: PhotoFilter, op: Op? = nil) {
        guard !contains(f) else { return }
        if terms.isEmpty { terms.append(Term(op == .except ? .except : .and, f)); return }
        if op == nil || op == .or, let kind = f.kind, let last = terms.lastIndex(where: { $0.filter.kind == kind && $0.op != .except }) {
            terms.insert(Term(.or, f), at: last + 1)
            return
        }
        terms.append(Term(op ?? .and, f))
    }

    /// Removes a filter. If it was first, the next term takes its place (keeping an
    /// "except", which then means "every photo but").
    public mutating func remove(_ f: PhotoFilter) {
        guard let i = index(of: f) else { return }
        terms.remove(at: i)
        if i == 0, !terms.isEmpty, terms[0].op == .or { terms[0].op = .and }
    }

    /// Replaces the first term matching `matches` with `f`, keeping its place and op, and
    /// removes any other matches; adds `f` if none matched. For choices that would be
    /// pointless as alternatives (★★★ or more vs ★★★★ or more; edited vs not edited).
    public mutating func replace(where matches: (PhotoFilter) -> Bool, with f: PhotoFilter) {
        guard let i = terms.firstIndex(where: { matches($0.filter) }) else { add(f); return }
        terms[i].filter = f
        terms = terms.enumerated().filter { j, t in j == i || !(matches(t.filter) || t.filter == f) }.map(\.element)
        if terms[0].op == .or { terms[0].op = .and }
    }

    public mutating func setOp(_ op: Op, at i: Int) {
        guard terms.indices.contains(i) else { return }
        terms[i].op = i == 0 && op == .or ? .and : op
    }

    // MARK: Display

    /// How the sentence is drawn: terms in order, with everything before a change between
    /// adding ("or") and narrowing ("and", "except") bracketed, since that's where reading
    /// left to right matters. `Red or Purple and ★★★★+ except Rejected` is
    /// `[Red or Purple] and ★★★★+ except Rejected`; `★★★★+ and Red or Purple` is
    /// `[★★★★+ and Red] or Purple`. And and except don't need brackets between them
    /// (narrowing in any order is the same).
    public indirect enum Shape: Equatable, Sendable {
        case term(Int)
        /// Bracketed when nested.
        case group([Shape])
    }

    public var shape: Shape {
        guard !terms.isEmpty else { return .group([]) }
        var children: [Shape] = [.term(0)]
        var widening: Bool?
        for i in terms.indices.dropFirst() {
            let w = terms[i].op.widens
            if let current = widening, current != w { children = [.group(children)] }
            widening = w
            children.append(.term(i))
        }
        return .group(children)
    }
}

extension PhotoQuery {
    /// Every filter the query mentions.
    var allFilters: [PhotoFilter] { all + any.flatMap { $0 } + expression.filters }

    var mentionsTrash: Bool { allFilters.contains { if case .trashed = $0 { return true }; return false } }
}

extension PhotoQuery {
    /// The same query with its `all` and `any` rules moved into the expression, so the
    /// whole of it reads (and edits) as one sentence: `(any₁ or any₂ …) and expression and
    /// all₁ and all₂ …`. Nil where that can't be said exactly in one left-to-right sentence
    /// (two "any of" groups, or one alongside an expression).
    public func folded() -> PhotoQuery? {
        let groups = any.filter { !$0.isEmpty }
        guard groups.count <= 1 else { return nil }
        let group = groups.first ?? []
        guard group.isEmpty || expression.isEmpty else { return nil }
        var terms = expression.terms
        for (i, f) in group.enumerated() { terms.append(.init(i == 0 ? .and : .or, f)) }
        for f in all where !terms.contains(where: { $0.filter == f && $0.op != .except }) {
            terms.append(.init(.and, f))
        }
        var q = self
        q.all = []
        q.any = []
        q.expression = FilterExpression(terms)
        return q
    }
}
