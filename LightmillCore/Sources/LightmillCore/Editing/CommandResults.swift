/// The palette's results as they're laid out beside its field: the best match is always the
/// one next to the field, so it stays put while typing changes how many there are. Above a
/// field at the bottom of the panel (Develop) they read upward; under a field at the top
/// (the library), downward.
public struct CommandResults: Sendable {
    public enum Field: Sendable { case above, below }
    public enum Direction: Sendable { case up, down }

    /// Best first.
    public let ranked: [CommandSuggestion]
    /// Where the field is, from the results.
    public let field: Field

    public init(_ ranked: [CommandSuggestion], field: Field) {
        self.ranked = ranked
        self.field = field
    }

    /// The rows from top to bottom, each with its rank (0 is the best match).
    public var rows: [(rank: Int, suggestion: CommandSuggestion)] {
        let rows = ranked.enumerated().map { (rank: $0.offset, suggestion: $0.element) }
        return field == .above ? rows : rows.reversed()
    }

    /// The rank ↑ or ↓ moves to, held to the list.
    public func rank(from rank: Int, moving direction: Direction) -> Int {
        let away = (direction == .down) == (field == .above)
        return min(max(rank + (away ? 1 : -1), 0), max(ranked.count - 1, 0))
    }
}
