import LightmillCore
import SwiftUI

/// The filter bar under the search field: a row of categories (stars, labels, keywords,
/// albums, date, camera, lens, more), each dropping down its choices in a popover, so the
/// grid stays in view and changes as choices are made.
///
/// What's chosen reads as a sentence on a second row: `[Red or Purple] and ★★★★ or more
/// but not Rejected`. It's a `FilterExpression`, read left to right; the words between
/// terms are menus (and / or / but not), and brackets show what each word applies to
/// wherever that matters. A second choice of one kind joins the first as an alternative
/// ("Red or Purple"); other choices narrow ("and").
struct FilterBar: View {
    @Environment(Library.self) private var library
    @Binding var expression: FilterExpression
    /// How many photos match, shown after the sentence; nil to leave it out.
    var count: Int? = nil
    @State private var open: FilterCategory?
    @State private var cameras: [String] = []
    @State private var lenses: [String] = []

    var categories: [FilterCategory] {
        FilterCategory.allCases.filter { c in
            switch c {
            case .albums: !library.albums.filter { $0.kind != .folder }.isEmpty || active(c) > 0
            case .shoots: !library.shoots.isEmpty || active(c) > 0
            case .camera: cameras.count > 1 || active(c) > 0
            case .lens: lenses.count > 1 || active(c) > 0
            default: true
            }
        }
    }

    func active(_ c: FilterCategory) -> Int { expression.filters.filter { FilterCategory.of($0) == c }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(categories) { c in categoryChip(c) }
                }
                .padding(.horizontal, 12)
            }
            if !expression.isEmpty {
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        ExpressionGroup(children: groupChildren(expression.shape), nested: false, expression: $expression)
                            .padding(.horizontal, 12)
                    }
                    if let count {
                        Text("\(count) photos").font(.caption).foregroundStyle(Theme.inkTertiary)
                            .lineLimit(1).fixedSize()
                    }
                    Button { withAnimation(.snappy) { expression = FilterExpression() } } label: {
                        Image(systemName: "xmark.circle.fill").font(.body).foregroundStyle(Theme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear filters")
                    .padding(.trailing, 12)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 8)
        .animation(.snappy(duration: 0.2), value: expression)
        .task(id: library.revision) {
            cameras = (try? library.store.cameraModels()) ?? []
            lenses = (try? library.store.lensNames()) ?? []
        }
    }

    func groupChildren(_ shape: FilterExpression.Shape) -> [FilterExpression.Shape] {
        if case .group(let children) = shape { return children }
        return [shape]
    }

    func categoryChip(_ c: FilterCategory) -> some View {
        let n = active(c)
        return Button { open = c } label: {
            HStack(spacing: 5) {
                Image(systemName: c.symbol).font(.footnote)
                Text(c.title).lineLimit(1)
                if n > 0 {
                    Text("\(n)").font(.caption2.weight(.bold)).monospacedDigit()
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Theme.onAccent.opacity(0.18), in: Capsule())
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).opacity(0.7)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(n > 0 ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 11).frame(height: 32)
            .background(n > 0 ? Theme.accent : Theme.raised, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(n > 0 ? String(localized: "\(c.title), \(n) chosen") : c.title)
        .popover(isPresented: Binding(get: { open == c }, set: { if !$0 { open = nil } }), arrowEdge: .top) {
            FilterOptions(category: c, expression: $expression, cameras: cameras, lenses: lenses)
                #if os(iOS)
                .presentationCompactAdaptation(.popover)
                #endif
        }
    }
}

/// One bracket of the sentence: terms and nested brackets, in order.
private struct ExpressionGroup: View {
    @Environment(Library.self) private var library
    let children: [FilterExpression.Shape]
    let nested: Bool
    @Binding var expression: FilterExpression

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                switch child {
                case .term(let i):
                    if expression.terms.indices.contains(i) { term(i) }
                case .group(let inner):
                    AnyView(ExpressionGroup(children: inner, nested: true, expression: $expression))
                }
            }
        }
        .padding(nested ? 3 : 0)
        .background {
            if nested {
                RoundedRectangle(cornerRadius: 19).fill(Theme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 19).strokeBorder(Theme.hairlineStrong))
            }
        }
    }

    @ViewBuilder
    func term(_ i: Int) -> some View {
        let t = expression.terms[i]
        if i > 0 || t.op == .except { connector(i) }
        Menu {
            if t.op == .except {
                Button { expression.setOp(.and, at: i) } label: { Label("Include These", systemImage: "plus.circle") }
            } else {
                Button { expression.setOp(.except, at: i) } label: { Label("Leave These Out", systemImage: "minus.circle") }
            }
            Button(role: .destructive) { expression.remove(t.filter) } label: { Label("Remove", systemImage: "xmark") }
        } label: {
            FilterLabel(filter: t.filter)
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 10).frame(height: 30)
                .background(Theme.raised, in: Capsule())
                .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(i == 0 && t.op == .except ? String(localized: "Not \(library.describe(t.filter).title)") : library.describe(t.filter).title)
    }

    /// The word before a term, a menu of the three ways to combine it.
    func connector(_ i: Int) -> some View {
        let op = expression.terms[i].op
        return Menu {
            // Toggles, so the menu draws the tick and keeps the three rows aligned.
            ForEach(FilterExpression.Op.allCases.filter { !(i == 0 && $0 == .or) }, id: \.self) { o in
                Toggle(isOn: Binding(get: { o == op }, set: { if $0 { expression.setOp(o, at: i) } })) {
                    o.menuTitle(first: i == 0)
                }
            }
        } label: {
            Text(op.word(first: i == 0))
                .font(.subheadline.weight(.semibold))
                // One colour for all three words: the word says what it does.
                .foregroundStyle(Theme.accent)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Combine with: \(op.word(first: i == 0))")
    }
}

extension FilterExpression.Op {
    /// The word in the sentence; a first choice that's left out reads "not".
    func word(first: Bool) -> String {
        switch self {
        case .and: String(localized: "and", comment: "Joins choices in the filter bar's sentence")
        case .or: String(localized: "or", comment: "Joins choices in the filter bar's sentence")
        case .except: first ? String(localized: "not", comment: "Joins choices in the filter bar's sentence") : String(localized: "but not", comment: "Joins choices in the filter bar's sentence")
        }
    }

    /// A menu row: the word and what it does. For the sentence's first choice: show these
    /// photos, or every photo but these.
    @ViewBuilder
    func menuTitle(first: Bool) -> some View {
        if first && self == .and {
            Text("Show")
            Text("Only these photos")
        } else {
            Text(word(first: first).localizedCapitalized)
            Text(explanation)
        }
    }

    var explanation: String {
        switch self {
        case .and: String(localized: "Only photos that also match")
        case .or: String(localized: "Add these photos too")
        case .except: String(localized: "Leave these photos out")
        }
    }
}

/// A filter's name with its symbol; a colour label shows its colour.
struct FilterLabel: View {
    @Environment(Library.self) private var library
    let filter: PhotoFilter
    var tint: Color = Theme.inkSecondary

    var body: some View {
        let d = library.describe(filter)
        HStack(spacing: 5) {
            if case .colorLabel(let n) = filter {
                Circle().fill(Thumbnail.labelColors[min(max(n, 0), 4)]).frame(width: 10, height: 10)
            } else if case .rating = filter {
                // Its name is stars already.
            } else {
                Image(systemName: d.symbol).foregroundStyle(tint)
            }
            Text(d.title).foregroundStyle(Theme.ink).lineLimit(1)
        }
    }
}

/// The groups of choices in the filter bar.
enum FilterCategory: String, CaseIterable, Identifiable {
    case stars, labels, keywords, albums, shoots, date, camera, lens, more
    var id: Self { self }

    var title: String {
        switch self {
        case .stars: String(localized: "Stars")
        case .labels: String(localized: "Labels")
        case .keywords: String(localized: "Keywords")
        case .albums: String(localized: "Albums")
        case .shoots: String(localized: "Shoots")
        case .date: String(localized: "Date")
        case .camera: String(localized: "Camera")
        case .lens: String(localized: "Lens")
        case .more: String(localized: "More")
        }
    }

    var symbol: String {
        switch self {
        case .stars: "star"
        case .labels: "circle.hexagongrid"
        case .keywords: "tag"
        case .albums: "rectangle.stack"
        case .shoots: "camera"
        case .date: "calendar"
        case .camera: "camera"
        case .lens: "camera.aperture"
        case .more: "ellipsis"
        }
    }

    static func of(_ f: PhotoFilter) -> FilterCategory? {
        switch f {
        case .rating, .rejected, .unmarked: .stars
        case .colorLabel: .labels
        case .keyword: .keywords
        case .album: .albums
        case .shoot: .shoots
        case .captured, .capturedInLast: .date
        case .camera: .camera
        case .lens: .lens
        case .edited, .hasKeywords, .inAnyAlbum, .originalOnThisDevice, .originalInCloud, .addedInLast: .more
        case .stack, .text, .trashed, .not: nil
        }
    }
}

/// One category's choices, in the filter bar's popover. Tapping a choice adds it to the
/// sentence or takes it out; touch and hold to leave its photos out instead.
struct FilterOptions: View {
    @Environment(Library.self) private var library
    let category: FilterCategory
    @Binding var expression: FilterExpression
    let cameras: [String]
    let lenses: [String]
    @State private var keywordText = ""
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(category.title.uppercased()).font(Theme.eyebrow).foregroundStyle(Theme.inkSecondary)
                content
                Text("Touch and hold a choice to add it with or, or but not.")
                    .font(.caption).foregroundStyle(Theme.inkTertiary)
            }
            .padding(16)
            .frame(width: 330, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        }
        .frame(width: 330, height: min(max(height, 80), 420))
        .background(Theme.surface)
    }

    @ViewBuilder
    var content: some View {
        switch category {
        case .stars:
            FlowLayout {
                ForEach(1...5, id: \.self) { n in
                    let f = PhotoFilter.rating(min: n, max: 5)
                    chip(f, title: n < 5 ? String(localized: "\(String(repeating: "★", count: n)) or more", comment: "Stars, or more stars") : String(repeating: "★", count: n), showsIcon: false) {
                        expression.replace(where: Self.isStarMinimum, with: f)
                    }
                }
                chip(.unmarked, title: String(localized: "Unmarked"))
                chip(.rejected(true), title: String(localized: "Rejected"))
            }
        case .labels:
            FlowLayout { ForEach(0..<5, id: \.self) { n in chip(.colorLabel(n)) } }
        case .keywords:
            keywords
        case .albums:
            let albums = library.albums.filter { $0.kind != .folder }
                .sorted { library.albumPath($0.id).localizedStandardCompare(library.albumPath($1.id)) == .orderedAscending }
            FlowLayout {
                ForEach(albums) { a in chip(.album(a.id), title: library.albumPath(a.id)) }
            }
        case .shoots:
            // As the sidebar lists them.
            FlowLayout {
                ForEach(library.shoots) { s in chip(.shoot(s.id), title: s.name) }
            }
        case .date:
            let year = LightmillStore.captureCalendar.component(.year, from: Date())
            FlowLayout {
                chip(.capturedInLast(days: 7), title: String(localized: "Last 7 days"))
                chip(.capturedInLast(days: 30), title: String(localized: "Last 30 days"))
                ForEach(0..<4, id: \.self) { back in
                    chip(LightmillStore.capturedIn(year: year - back))
                }
            }
        case .camera:
            FlowLayout { ForEach(cameras, id: \.self) { chip(.camera($0)) } }
        case .lens:
            FlowLayout { ForEach(lenses, id: \.self) { chip(.lens($0)) } }
        case .more:
            FlowLayout {
                chip(.edited(true)) { expression.replace(where: Self.isEdited, with: .edited(true)) }
                chip(.edited(false)) { expression.replace(where: Self.isEdited, with: .edited(false)) }
                chip(.hasKeywords(false))
                chip(.inAnyAlbum(false))
                chip(.addedInLast(days: 7))
                chip(.originalOnThisDevice(true))
            }
        }
    }

    @ViewBuilder
    var keywords: some View {
        let chosen: [String] = expression.filters.compactMap { if case .keyword(let id) = $0 { return id }; return nil }
        VStack(alignment: .leading, spacing: 10) {
            TextField("Find a keyword", text: $keywordText)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .textFieldStyle(.plain)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.control))
            let typed = keywordText.trimmingCharacters(in: .whitespaces)
            let offered: [String] = typed.isEmpty
                ? library.recentKeywordIDs.filter { library.keyword($0) != nil && !chosen.contains($0) }
                : library.suggestKeywords(typed).compactMap { $0.last?.id }.filter { !chosen.contains($0) }
            if !chosen.isEmpty || !offered.isEmpty {
                FlowLayout {
                    ForEach(chosen, id: \.self) { id in chip(.keyword(id), title: library.keywordTitle(id)) }
                    ForEach(offered.prefix(12), id: \.self) { id in chip(.keyword(id), title: library.keywordTitle(id)) }
                }
            } else if !typed.isEmpty {
                Text("No keyword matches “\(typed)”.").font(.footnote).foregroundStyle(Theme.inkSecondary)
            } else {
                Text("Keywords you use show here.").font(.footnote).foregroundStyle(Theme.inkSecondary)
            }
        }
    }

    static func isStarMinimum(_ f: PhotoFilter) -> Bool {
        if case .rating(let lo, 5) = f, lo > 0 { return true }
        return false
    }

    static func isEdited(_ f: PhotoFilter) -> Bool { if case .edited = f { return true }; return false }

    /// A choice: on when it's in the sentence (outlined, with a minus, when its photos are
    /// left out). Tapping takes it out, or adds it with the usual word (with `add`, if
    /// given); touching and holding offers all three words: and, or, but not.
    func chip(_ f: PhotoFilter, title: String? = nil, showsIcon: Bool = true, add: (() -> Void)? = nil) -> some View {
        let term = expression.terms.first { $0.filter == f }
        let on = term != nil
        let excluded = term?.op == .except
        let d = library.describe(f)
        let icon: String? = showsIcon ? d.symbol : nil
        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                if on { expression.remove(f) } else if let add { add() } else { expression.add(f) }
            }
        } label: {
            HStack(spacing: 5) {
                if excluded {
                    Image(systemName: "minus").foregroundStyle(Theme.accent)
                } else if case .colorLabel(let n) = f {
                    Circle().fill(Thumbnail.labelColors[min(max(n, 0), 4)]).frame(width: 10, height: 10)
                        .overlay { if on { Circle().strokeBorder(Theme.onAccent.opacity(0.5)) } }
                } else if let icon {
                    Image(systemName: icon).foregroundStyle(on ? Theme.onAccent : Theme.inkSecondary)
                }
                Text(title ?? d.title).lineLimit(1)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(on && !excluded ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 12).frame(minHeight: 34)
            .background(on && !excluded ? Theme.accent : Theme.raised, in: Capsule())
            .overlay { if excluded { Capsule().strokeBorder(Theme.accent, lineWidth: 1.5) } }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .contextMenu {
            let index = expression.index(of: f)
            // "Or" means nothing for the sentence's first choice (there's nothing before it).
            let first = index == 0 || expression.isEmpty
            ForEach(FilterExpression.Op.allCases.filter { !(first && $0 == .or) }, id: \.self) { op in
                Toggle(isOn: Binding(get: { term?.op == op }, set: { on in
                    guard on else { return }
                    withAnimation(.snappy(duration: 0.2)) {
                        if let index { expression.setOp(op, at: index) } else if let add {
                            add()
                            if let i = expression.index(of: f) { expression.setOp(op, at: i) }
                        } else {
                            expression.add(f, op: op)
                        }
                    }
                })) {
                    op.menuTitle(first: first)
                }
            }
            if on {
                Divider()
                Button(role: .destructive) { expression.remove(f) } label: { Label("Remove", systemImage: "xmark") }
            }
        }
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityLabel(excluded ? String(localized: "Leaving out \(title ?? d.title)") : title ?? d.title)
    }
}

/// Lays its children out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    /// Between rows, when it isn't the same.
    var rowSpacing: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + (rowSpacing ?? spacing) * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.indices {
                let size = subviews[i].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
            y += row.height + (rowSpacing ?? spacing)
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let w = min(size.width, width)
            if !rows[rows.count - 1].indices.isEmpty && rows[rows.count - 1].width + spacing + w > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + w
            row.height = max(row.height, size.height)
            row.indices.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.indices.isEmpty }
    }
}
