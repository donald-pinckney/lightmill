import Foundation

/// Something the command palette can do besides go to a control, offered by the app
/// (before / after, crop 4:5, next photo, rate 3…). The engine only matches them.
public struct CommandAction: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let aliases: [String]
    /// A hint beside the title: what it does, or its shortcut.
    public let detail: String

    public init(id: String, title: String, aliases: [String] = [], detail: String = "") {
        self.id = id; self.title = title; self.aliases = aliases; self.detail = detail
    }
}

/// What a palette row does.
public enum EditCommand: Equatable, Sendable {
    /// Make a control the active one: the keyboard nudges it.
    case focus(control: String)
    /// A control back to the photo's start.
    case reset(control: String)
    /// A module back to the photo's start.
    case resetModule(operation: String)
    /// Switch a module on, off, or (nil) the other way.
    case switchModule(operation: String, on: Bool?)
    case action(id: String)
}

/// One row the palette offers for what's typed.
public struct CommandSuggestion: Equatable, Sendable {
    public var title: String
    public var detail: String
    /// For a control or a module, the group of tools it's in.
    public var group: ToolGroup? = nil
    /// For a control, its value now.
    public var value: String
    public var command: EditCommand
    public var score: Int
}

/// The command palette (⌘K): search, not a language. Typing finds controls (Return makes
/// one active, and the keyboard nudges it), modules (switch on or off, reset) and the
/// app's actions. Names match fuzzily: a whole name beats the start of one, which beats
/// the starts of its words, which beats its letters in order.
///
/// A typed grammar ("exp +.3", "temp 5600") was tried first (2026-12-10) and dropped the
/// same day: the user judged search plus keyboard nudging enough.
public struct CommandPalette {
    public var controls: [EditControl]
    public var actions: [CommandAction]

    public init(controls: [EditControl] = EditControls.all, actions: [CommandAction] = []) {
        self.controls = controls
        self.actions = actions
    }

    /// Modules, by the controls that belong to them.
    var modules: [(operation: String, name: String, group: ToolGroup)] {
        var seen = Set<String>(), out: [(String, String, ToolGroup)] = []
        for c in controls where seen.insert(c.operation).inserted { out.append((c.operation, c.moduleName, c.group)) }
        return out
    }

    /// What to offer for `text`, best first. `edit` (and the photo it's of) gives each
    /// control's value and each module's on/off state; without one (the library, with no
    /// photo open) only actions are offered.
    public func suggestions(for text: String, edit: (history: EditHistory, context: RenderContext)? = nil, limit: Int = 10) -> [CommandSuggestion] {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [CommandSuggestion] = []
        for c in controls {
            guard let edit else { break }
            let s = Self.score(q, c.searchNames)
            guard s > 0 else { continue }
            out.append(CommandSuggestion(title: c.title, detail: "\(c.group.title) · \(c.moduleName)", group: c.group,
                                         value: c.format(c.value(in: edit.history, context: edit.context)), command: .focus(control: c.id), score: s))
        }
        for m in modules {
            guard let history = edit?.history else { break }
            let names = [m.name, m.operation] + (EditControls.moduleAliases[m.operation] ?? [])
            let s = Self.score(q, names)
            guard s > 0 else { continue }
            let on = history.isEnabled(ModuleInstanceID(operation: m.operation, multiPriority: 0))
            // Just under the module's own controls.
            out.append(CommandSuggestion(title: on ? localized("Turn \(m.name) Off") : localized("Turn \(m.name) On"),
                                         detail: localized("\(m.group.title) · module", comment: "A tool group, and that this is a module"),
                                         group: m.group, value: "", command: .switchModule(operation: m.operation, on: !on), score: s - 2))
            out.append(CommandSuggestion(title: localized("Reset \(m.name)"),
                                         detail: localized("\(m.group.title) · module", comment: "A tool group, and that this is a module"),
                                         group: m.group, value: "", command: .resetModule(operation: m.operation), score: s - 3))
        }
        for a in actions {
            let s = Self.score(q, [a.title] + a.aliases)
            guard s > 0 else { continue }
            out.append(CommandSuggestion(title: a.title, detail: a.detail, value: "", command: .action(id: a.id), score: s - 1))
        }
        // Letters scattered through a name are only a guess: they're offered when nothing
        // has a word that starts like what's typed.
        if out.contains(where: { $0.score >= Self.wordScore }) { out.removeAll { $0.score < Self.wordScore } }
        return Array(out.sorted { $0.score > $1.score }.prefix(limit))
    }

    // MARK: Matching

    /// Under the least a match by whole words or their starts scores, and over the most a
    /// match by letters does.
    static let wordScore = 600

    /// How well `query` names one of `names`: 0 for not at all. A whole name, then its
    /// start, then the starts of its words in order ("blue sat" → Blue saturation), then
    /// its letters in order.
    public static func score(_ query: String, _ names: [String]) -> Int {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return 0 }
        return names.enumerated().map { i, name in
            let n = name.lowercased()
            // The title (first name) beats an alias a little.
            let bonus = i == 0 ? 5 : 0
            if n == q { return 1000 + bonus }
            if n.hasPrefix(q) { return 900 - min(n.count - q.count, 50) + bonus }
            let words = n.split(whereSeparator: { $0 == " " || $0 == "-" || $0 == "&" }).map(String.init)
            let qWords = q.split(separator: " ").map(String.init)
            if wordStarts(qWords, words) { return 800 - min(words.count, 20) + bonus }
            if words.contains(where: { $0.hasPrefix(q) }) { return 700 + bonus }
            if let gaps = subsequenceGaps(q.replacingOccurrences(of: " ", with: ""), n.replacingOccurrences(of: " ", with: "")),
               q.count >= 2 {
                return max(300 - gaps * 10, 100) + bonus
            }
            return 0
        }.max() ?? 0
    }

    /// Whether each query word starts a different word of the name, in order.
    static func wordStarts(_ q: [String], _ words: [String]) -> Bool {
        guard q.count > 1 else { return false }
        var i = 0
        for w in words where i < q.count && w.hasPrefix(q[i]) { i += 1 }
        return i == q.count
    }

    /// The letters of `q` in order in `s`: how many letters were skipped between them,
    /// or nil if they aren't all there.
    static func subsequenceGaps(_ q: String, _ s: String) -> Int? {
        var gaps = 0, started = false
        var it = s.makeIterator()
        for ch in q {
            var found = false
            while let c = it.next() {
                if c == ch { found = true; break }
                if started { gaps += 1 }
            }
            guard found else { return nil }
            started = true
        }
        return gaps
    }
}

extension EditHistory {
    /// Applies what the palette (or a key) asked for: controls reset, modules reset or
    /// switched. Focus and actions are the app's; they're skipped here.
    /// `start` is the photo's starting edit, which reset goes back to; `context` the photo's.
    public mutating func apply(_ commands: [EditCommand], start: EditHistory, context: RenderContext, controls: [EditControl] = EditControls.all) {
        func control(_ id: String) -> EditControl? { controls.first { $0.id == id } }
        for command in commands {
            switch command {
            case .reset(let id):
                control(id)?.reset(in: &self, to: start, context: context)
            case .resetModule(let op):
                reset(ModuleInstanceID(operation: op, multiPriority: 0), to: start)
            case .switchModule(let op, let on):
                let id = ModuleInstanceID(operation: op, multiPriority: 0)
                let isOn = isEnabled(id)
                let want = on ?? !isOn
                guard want != isOn else { continue }
                if current(id) == nil, want, let type = ModuleRegistry.type(for: op) {
                    record(type.init().historyItem(multiPriority: 0))
                } else {
                    setEnabled(want, for: id)
                }
            case .focus, .action:
                break
            }
        }
    }

    /// The controls whose value differs from `start`'s: what the Edited view lists.
    public func changedControls(from start: EditHistory, context: RenderContext, controls: [EditControl] = EditControls.all) -> [EditControl] {
        controls.filter { c in
            // Only modules that are on count: a change in a switched-off module shows nothing.
            guard isEnabled(ModuleInstanceID(operation: c.operation, multiPriority: 0)) else { return false }
            // The same goes for color on a gray photo.
            if context.isGray, c.needsColor { return false }
            return c.differs(c.value(in: self, context: context), c.value(in: start, context: context))
        }
    }
}

// MARK: - Copying edits between photos

extension EditHistory {
    /// What Paste Edit leaves alone by default: framing (orientation, crop, straightening,
    /// perspective) belongs to each photo, and lens correction and darktable's raw stages
    /// (black levels, white balance multipliers, the input profile) belong to the camera
    /// and lens that took it.
    public static let pasteKeepsOwn: Set<String> = [
        FlipModule.operation, CropModule.operation, RotatePerspectiveModule.operation, WarpChain.operation,
        LensModule.operation, "clipping",
        "rawprepare", "demosaic", "highlights", "temperature", "colorin", "colorout", "gamma",
        "rawdenoise", "hotpixels", "cacorrect", "cacorrectrgb",
    ]

    /// This edit with `source`'s settings pasted over it (Lightroom's Paste Settings):
    /// every module `source` has, except those in `keeping`, takes `source`'s settings
    /// and on/off state. Modules only this edit has stay as they are. Each pasted module
    /// is a history step, so Undo can take the paste back.
    public func pasting(_ source: EditHistory, keeping: Set<String> = EditHistory.pasteKeepsOwn) -> EditHistory {
        var out = self
        for item in source.resolved where !keeping.contains(item.operation) {
            if out.current(item.instance) != item { out.append(item) }
        }
        return out
    }
}
