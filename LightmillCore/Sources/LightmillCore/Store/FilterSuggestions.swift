import Foundation

/// How a filter reads as a search token or a smart-album rule.
public struct FilterDescription: Equatable, Sendable {
    public var title: String
    /// An SF Symbol name.
    public var symbol: String
}

extension LightmillStore {
    /// Capture times are the camera's wall-clock time, stored as if UTC, so dates are
    /// worked out in UTC to match what the camera said.
    public static var captureCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// A capture time as the camera's clock showed it ("Jan 15, 2025 at 6:20 PM"), not
    /// shifted into this device's time zone. Format to a string with it: SwiftUI's
    /// `Text(date, format:)` puts the view's own time zone back.
    public static func captureTimeText(_ date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, calendar: captureCalendar)
        style.timeZone = captureCalendar.timeZone
        return date.formatted(style)
    }

    public static let colorNames = [localized("Red", comment: "A color label"), localized("Yellow", comment: "A color label"),
                                     localized("Green", comment: "A color label"), localized("Blue", comment: "A color label"),
                                     localized("Purple", comment: "A color label")]

    /// A colour label's name: the user's, or the colour's.
    public func colorLabelTitle(_ label: Int) -> String {
        (try? colorLabelNames()[label]) ?? Self.colorNames[min(max(label, 0), 4)]
    }

    public func shootName(_ id: String) throws -> String? {
        try live("shoots", where: "id = ?", [.text(id)]).first?["name"]?.string
    }

    /// The filter for a whole calendar year or month of capture time.
    public static func capturedIn(year: Int, month: Int? = nil) -> PhotoFilter {
        let cal = captureCalendar
        let start = cal.date(from: DateComponents(year: year, month: month ?? 1, day: 1))!
        let end = cal.date(byAdding: month == nil ? .year : .month, value: 1, to: start)!
        return .captured(from: start, to: end)
    }

    public func describe(_ filter: PhotoFilter) -> FilterDescription {
        func stars(_ n: Int) -> String { String(repeating: "★", count: max(0, n)) }
        switch filter {
        case let .rating(lo, hi):
            if lo == hi { return .init(title: lo == 0 ? localized("No stars") : stars(lo), symbol: "star") }
            if hi >= 5 { return .init(title: localized("\(stars(lo)) or more"), symbol: "star") }
            return .init(title: "\(stars(lo))–\(stars(hi))", symbol: "star")
        case .rejected(let b): return .init(title: b ? localized("Rejected") : localized("Not rejected"), symbol: "xmark.circle")
        case .unmarked: return .init(title: localized("Unmarked"), symbol: "circle.dashed")
        case .colorLabel(let n): return .init(title: colorLabelTitle(n), symbol: "circle.fill")
        case .keyword(let id):
            let path = (try? keywordPath(id).map(\.name)) ?? []
            return .init(title: path.isEmpty ? localized("Deleted keyword") : path.joined(separator: " › "), symbol: "tag")
        case .hasKeywords(let b): return .init(title: b ? localized("Has keywords") : localized("No keywords"), symbol: "tag")
        case .album(let id):
            guard let a = try? album(id) else { return .init(title: localized("Deleted album"), symbol: "rectangle.stack") }
            return .init(title: a.name, symbol: a.kind == .folder ? "folder" : a.kind == .smart ? "gearshape" : "rectangle.stack")
        case .inAnyAlbum(let b): return .init(title: b ? localized("In an album") : localized("Not in any album"), symbol: "rectangle.stack")
        case .shoot(let id): return .init(title: (try? shootName(id)) ?? localized("Deleted shoot"), symbol: "camera")
        case .stack: return .init(title: localized("Stack"), symbol: "square.stack")
        case let .captured(from, to):
            return .init(title: Self.describeRange(from, to), symbol: "calendar")
        case .capturedInLast(let d): return .init(title: localized("Taken in the last \(d) days"), symbol: "calendar")
        case .addedInLast(let d): return .init(title: localized("Added in the last \(d) days"), symbol: "square.and.arrow.down")
        case .camera(let s): return .init(title: s, symbol: "camera")
        case .lens(let s): return .init(title: s, symbol: "camera.aperture")
        case .text(let s): return .init(title: "“\(s)”", symbol: "magnifyingglass")
        case .edited(let b): return .init(title: b ? localized("Edited") : localized("Not edited"), symbol: "slider.horizontal.3")
        case .originalOnThisDevice(let b):
            return .init(title: b ? localized("Original on this device") : localized("Original not on this device"), symbol: "internaldrive")
        case .originalInCloud(let b):
            return .init(title: b ? localized("Original in Lightmill Cloud") : localized("Original not in Lightmill Cloud"), symbol: "icloud")
        case .trashed(let b): return .init(title: b ? localized("In the Trash") : localized("Not in the Trash"), symbol: "trash")
        case .not(let inner):
            let d = describe(inner)
            return .init(title: localized("Not: \(d.title)"), symbol: d.symbol)
        }
    }

    /// A filter bar sentence as text, as a smart album's name: "Red or Purple, and ★★★★
    /// or more, but not Rejected". A comma closes each part read before a change between
    /// adding (or) and narrowing (and, but not), as the bar's brackets do.
    public func describe(_ e: FilterExpression) -> String {
        func word(_ i: Int) -> String {
            switch e.terms[i].op {
            case .and: localized("and")
            case .or: localized("or")
            case .except: i == 0 ? localized("not") : localized("but not")
            }
        }
        func text(_ shape: FilterExpression.Shape) -> String {
            switch shape {
            case .term(let i):
                let title = describe(e.terms[i].filter).title
                return i == 0 ? (e.terms[i].op == .except ? localized("not \(title)") : title) : localized("\(word(i)) \(title)")
            case .group(let children):
                var out = ""
                for (k, child) in children.enumerated() {
                    if k > 0 { out += (k == 1 && { if case .group = children[0] { return true }; return false }()) ? ", " : " " }
                    out += text(child)
                }
                return out
            }
        }
        guard !e.isEmpty else { return "" }
        return text(e.shape)
    }

    static func describeRange(_ from: Date?, _ to: Date?) -> String {
        let cal = captureCalendar
        if let from, let to {
            let c = cal.dateComponents([.year, .month, .day], from: from)
            if c.month == 1, c.day == 1, cal.date(byAdding: .year, value: 1, to: from) == to { return String(c.year!) }
            if c.day == 1, cal.date(byAdding: .month, value: 1, to: from) == to {
                let month = DateFormatter()
                month.timeZone = cal.timeZone
                month.setLocalizedDateFormatFromTemplate("MMMMy")
                return month.string(from: from)
            }
        }
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeZone = cal.timeZone
        switch (from, to) {
        case let (a?, b?): return "\(f.string(from: a)) – \(f.string(from: b.addingTimeInterval(-1)))"
        case let (a?, nil): return localized("From \(f.string(from: a))")
        case let (nil, b?): return localized("Before \(f.string(from: b))")
        default: return localized("Any date")
        }
    }

    /// The cameras in the library (models, by name), for a filter picker.
    public func cameraModels() throws -> [String] {
        try db.query("SELECT DISTINCT model FROM photos WHERE deleted = 0 AND model IS NOT NULL AND model != '' ORDER BY model")
            .compactMap { $0["model"]?.string }
    }

    /// The lenses in the library, by name, for a filter picker.
    public func lensNames() throws -> [String] {
        try db.query("SELECT DISTINCT lens FROM photos WHERE deleted = 0 AND lens IS NOT NULL AND lens != '' ORDER BY lens")
            .compactMap { $0["lens"]?.string }
    }

    /// Search tokens to offer for what's been typed, most specific first, ending with a
    /// plain text search.
    public func filterSuggestions(for text: String, limit: Int = 12) throws -> [PhotoFilter] {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return [] }
        let lower = t.lowercased()
        var out: [PhotoFilter] = []

        if let n = Int(t), (1...5).contains(n) {
            out.append(.rating(min: n, max: 5))
            out.append(.rating(min: n, max: n))
        }
        if t.count == 4, let year = Int(t), (1900...2200).contains(year) {
            out.append(Self.capturedIn(year: year))
        }
        for (i, name) in DateFormatter().monthSymbols.enumerated() where lower.count >= 3 {
            let parts = lower.split(separator: " ")
            guard let first = parts.first, name.lowercased().hasPrefix(first) else { continue }
            if parts.count == 2, let year = Int(parts[1]), (1900...2200).contains(year) {
                out.append(Self.capturedIn(year: year, month: i + 1))
            }
        }
        // Words for states.
        let states: [(String, PhotoFilter)] = [
            ("rejected", .rejected(true)), ("unmarked", .unmarked), ("edited", .edited(true)),
            ("unedited", .edited(false)), ("not edited", .edited(false)), ("no keywords", .hasKeywords(false)),
            ("not in any album", .inAnyAlbum(false)), ("on this device", .originalOnThisDevice(true)),
            ("in lightmill cloud", .originalInCloud(true)), ("cloud", .originalInCloud(true)),
        ]
        for (word, f) in states where word.hasPrefix(lower) && !out.contains(f) { out.append(f) }
        for i in 0..<5 where colorLabelTitle(i).lowercased().hasPrefix(lower) || Self.colorNames[i].lowercased().hasPrefix(lower) {
            out.append(.colorLabel(i))
        }
        out += try suggestKeywords(t, limit: 5).compactMap { $0.last.map { .keyword($0.id) } }
        out += try albums().filter { $0.name.lowercased().contains(lower) }.prefix(4).map { .album($0.id) }
        out += try live("shoots", where: "name LIKE ? ESCAPE '\\'", [.text(QueryCompiler.like(t))]).prefix(4)
            .compactMap { $0["id"]?.string.map(PhotoFilter.shoot) }
        let cameras = try db.query("""
            SELECT DISTINCT model FROM photos WHERE deleted = 0 AND model IS NOT NULL
              AND (COALESCE(maker, '') || ' ' || model) LIKE ? ESCAPE '\\' ORDER BY model LIMIT 3
            """, [.text(QueryCompiler.like(t))]).compactMap { $0["model"]?.string }
        out += cameras.map(PhotoFilter.camera)
        let lenses = try db.query("""
            SELECT DISTINCT lens FROM photos WHERE deleted = 0 AND lens LIKE ? ESCAPE '\\' ORDER BY lens LIMIT 3
            """, [.text(QueryCompiler.like(t))]).compactMap { $0["lens"]?.string }
        out += lenses.map(PhotoFilter.lens)
        var seen: Set<PhotoFilter> = []
        out = out.filter { seen.insert($0).inserted }
        return Array(out.prefix(limit - 1)) + [.text(t)]
    }
}
