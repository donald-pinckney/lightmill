import Foundation

/// Position keys for user-ordered lists (photos in an album, albums in a folder) that
/// sync well: moving an item rewrites only that item's key, so two devices reordering
/// different items don't conflict.
///
/// Keys compare bytewise. A key is an integer part, whose first character gives its
/// length ("a0"…"az", then "b00"…), so appending stays short (log₆₂ of the list's
/// length), followed by an optional fraction for inserting between neighbours. Fractions
/// never end in "0", so there's always room between two keys. Ties from concurrent
/// inserts at the same spot are broken by the item's id.
///
/// This is the well-known "fractional indexing" scheme (as described by Evan Wallace and
/// implemented by rocicorp's `fractional-indexing`), written from that description.
public enum FractionalIndex {
    static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    static let value: [Character: Int] = Dictionary(uniqueKeysWithValues: digits.enumerated().map { ($1, $0) })
    static let base = digits.count
    static let smallestInteger = "A" + String(repeating: "0", count: 26)

    /// The key for an empty list.
    public static let first = "a0"

    /// A key after `a` (or the first key).
    public static func after(_ a: String?) -> String { between(a, nil) }

    /// A key before `b` (or the first key).
    public static func before(_ b: String?) -> String { between(nil, b) }

    /// A key strictly between `a` and `b` (nil means the start or end of the list). If `a`
    /// isn't below `b` (two items share a key after concurrent inserts), the result is
    /// just after `a`.
    public static func between(_ a: String?, _ b: String?) -> String {
        if let a, let b, a >= b { return between(a, nil) }
        switch (a, b) {
        case (nil, nil):
            return first
        case (nil, let b?):
            let (ib, fb) = split(b)
            if ib == smallestInteger { return ib + midpoint("", fb) }
            if ib < b { return ib }
            return decrement(ib) ?? (ib + midpoint("", fb))
        case (let a?, nil):
            let (ia, fa) = split(a)
            return increment(ia) ?? (ia + midpoint(fa, nil))
        case (let a?, let b?):
            let (ia, fa) = split(a), (ib, _) = split(b)
            if ia == ib { return ia + midpoint(fa, String(b.dropFirst(ia.count))) }
            if let i = increment(ia), i < b { return i }
            return ia + midpoint(fa, nil)
        }
    }

    /// `count` keys in order, strictly between `a` and `b`. Appending makes consecutive
    /// integers; inserting bisects, so key length grows with log(count).
    public static func keys(_ count: Int, between a: String?, _ b: String?) -> [String] {
        guard count > 0 else { return [] }
        if b == nil {
            var out: [String] = []
            var last = a
            for _ in 0..<count { let k = between(last, nil); out.append(k); last = k }
            return out
        }
        if a == nil {
            var out: [String] = []
            var next = b
            for _ in 0..<count { let k = between(nil, next); out.insert(k, at: 0); next = k }
            return out
        }
        let mid = between(a, b)
        let left = (count - 1) / 2
        return keys(left, between: a, mid) + [mid] + keys(count - 1 - left, between: mid, b)
    }

    // MARK: Integer part

    /// Total length of the integer part starting with `head`: "a"–"z" are 2–27 characters
    /// (non-negative integers), "Z"–"A" the same lengths for negative ones.
    static func integerLength(_ head: Character) -> Int {
        let v = head.asciiValue.map(Int.init) ?? 0
        if v >= 97 && v <= 122 { return v - 97 + 2 }
        if v >= 65 && v <= 90 { return 90 - v + 2 }
        return 1
    }

    static func split(_ key: String) -> (integer: String, fraction: String) {
        let n = min(key.count, integerLength(key.first ?? "a"))
        return (String(key.prefix(n)), String(key.dropFirst(n)))
    }

    static func increment(_ x: String) -> String? {
        let head = x.first!
        var d = Array(x.dropFirst())
        var carry = true
        for i in stride(from: d.count - 1, through: 0, by: -1) where carry {
            let v = value[d[i]]! + 1
            if v == base { d[i] = "0" } else { d[i] = digits[v]; carry = false }
        }
        guard carry else { return String(head) + String(d) }
        if head == "Z" { return "a0" }
        if head == "z" { return nil }
        let h = Character(UnicodeScalar(head.asciiValue! + 1))
        if h > "a" { d.append("0") } else { d.removeLast() }
        return String(h) + String(d)
    }

    static func decrement(_ x: String) -> String? {
        let head = x.first!
        var d = Array(x.dropFirst())
        var borrow = true
        for i in stride(from: d.count - 1, through: 0, by: -1) where borrow {
            let v = value[d[i]]! - 1
            if v == -1 { d[i] = digits[base - 1] } else { d[i] = digits[v]; borrow = false }
        }
        guard borrow else { return String(head) + String(d) }
        if head == "a" { return "Z" + String(digits[base - 1]) }
        if head == "A" { return nil }
        let h = Character(UnicodeScalar(head.asciiValue! - 1))
        if h < "Z" { d.append(digits[base - 1]) } else { d.removeLast() }
        return String(h) + String(d)
    }

    // MARK: Fraction

    /// Digits strictly between fractions `a` and `b` (nil = 1), with no trailing zero.
    static func midpoint(_ a: String, _ b: String?) -> String {
        let a = Array(a), b = b.map(Array.init)
        if let b {
            // Shared prefix (a padded with zeros).
            var n = 0
            while n < b.count && (n < a.count ? a[n] : "0") == b[n] { n += 1 }
            if n > 0 {
                return String(b[..<n]) + midpoint(String(a.dropFirst(n)), String(b.dropFirst(n)))
            }
        }
        let da = a.first.map { value[$0]! } ?? 0
        let db = b.map { $0.first.map { value[$0]! } ?? base } ?? base
        if db - da > 1 { return String(digits[(da + db) / 2]) }
        if let b, b.count > 1 { return String(b[0]) }
        return String(digits[da]) + midpoint(String(a.dropFirst()), nil)
    }
}
