import Foundation

/// One of Lightmill's tools. Its settings have a stored form of Lightmill's own
/// (`ToolSettings`), described by `format`.
///
/// To change a tool's settings, append to `upgrades`: that raises the version. What a
/// version that has shipped means never changes.
public protocol Tool: EditModule {
    static var tool: ToolID { get }
    /// Every setting that's stored: those that change Lightmill's picture, or what its own
    /// tools do next. The names are permanent.
    static var format: [ToolSetting<Self>] { get }
    /// Turns each older version's values into the next one's: the first is from version 1.
    static var upgrades: [SettingsUpgrade] { get }
}

public typealias SettingsUpgrade = (inout [String: SettingValue]) throws -> Void

public extension Tool {
    static var upgrades: [SettingsUpgrade] { [] }
    static var settingsVersion: Int { upgrades.count + 1 }

    /// The settings as they're stored: every one of them, also those at their defaults, so
    /// an edit doesn't change if a default does.
    var settings: ToolSettings {
        var values: [String: SettingValue] = [:]
        for setting in Self.format { values[setting: setting.name] = setting.get(self) }
        return ToolSettings(version: Self.settingsVersion, values: values)
    }

    /// Reads stored settings, upgrading an older version's. Throws a `ToolSettingsError`
    /// unless every setting is there, with a value it can have.
    init(settings: ToolSettings) throws {
        guard settings.version <= Self.settingsVersion else {
            throw ToolSettingsError.newerVersion(Self.tool, found: settings.version, supported: Self.settingsVersion)
        }
        var values = settings.values
        for upgrade in Self.upgrades.dropFirst(max(settings.version, 1) - 1) { try upgrade(&values) }
        self.init()
        for setting in Self.format {
            guard let value = values[setting: setting.name] else { throw ToolSettingsError.missing(Self.tool, setting: setting.name) }
            guard setting.set(&self, value) else {
                throw ToolSettingsError.wrongValue(Self.tool, setting: setting.name, expected: setting.expected)
            }
        }
        if let unknown = values.settingNames.subtracting(Self.format.map(\.name)).min() {
            throw ToolSettingsError.unknown(Self.tool, setting: unknown)
        }
    }
}

/// One of a tool's stored settings: its name, and how its value is read from and written to
/// the tool.
public struct ToolSetting<T> {
    /// Its name in the stored form. A dot goes into a part of the tool: "shadows.hue" is
    /// `"shadows": {"hue": …}`.
    public let name: String
    /// What its value has to be, for errors: "a number".
    let expected: String
    /// The words it can be, if it's a choice.
    var choices: [String] = []
    let get: (T) -> SettingValue
    /// False if it can't have this value.
    let set: (inout T, SettingValue) -> Bool

    static func number(_ name: String, _ key: WritableKeyPath<T, Float>) -> ToolSetting {
        ToolSetting(name: name, expected: localized("a number"), get: { SettingValue($0[keyPath: key]) }, set: { tool, value in
            guard let number = value.float, number.isFinite else { return false }
            tool[keyPath: key] = number
            return true
        })
    }

    static func whole(_ name: String, _ key: WritableKeyPath<T, Int32>) -> ToolSetting {
        ToolSetting(name: name, expected: localized("a whole number"), get: { .number(Double($0[keyPath: key])) }, set: { tool, value in
            guard case .number(let number) = value, let whole = Int32(exactly: number) else { return false }
            tool[keyPath: key] = whole
            return true
        })
    }

    static func flag(_ name: String, _ key: WritableKeyPath<T, Bool>) -> ToolSetting {
        ToolSetting(name: name, expected: localized("true or false"), get: { .bool($0[keyPath: key]) }, set: { tool, value in
            guard case .bool(let on) = value else { return false }
            tool[keyPath: key] = on
            return true
        })
    }

    static func text(_ name: String, _ key: WritableKeyPath<T, String>) -> ToolSetting {
        ToolSetting(name: name, expected: localized("text"), get: { .text($0[keyPath: key]) }, set: { tool, value in
            guard case .text(let text) = value else { return false }
            tool[keyPath: key] = text
            return true
        })
    }

    /// A choice, stored as a word. Several of darktable's numbers can have the same word
    /// where Lightmill does the same for them; the word is read as the first. A number that
    /// has none is written as `other`, which is what it does.
    static func choice(_ name: String, _ key: WritableKeyPath<T, Int32>, _ words: [(word: String, value: Int32)],
                       other: String) -> ToolSetting {
        var choices: [String] = []
        for (word, _) in words where !choices.contains(word) { choices.append(word) }
        return ToolSetting(name: name, expected: localized("one of \(choices.joined(separator: ", "))"), choices: choices, get: { tool in
            .text(words.first { $0.value == tool[keyPath: key] }?.word ?? other)
        }, set: { tool, value in
            guard case .text(let word) = value, let match = words.first(where: { $0.word == word }) else { return false }
            tool[keyPath: key] = match.value
            return true
        })
    }
}

/// Why stored settings can't be read.
public enum ToolSettingsError: Error, Equatable, CustomStringConvertible {
    case newerVersion(ToolID, found: Int, supported: Int)
    case missing(ToolID, setting: String)
    case wrongValue(ToolID, setting: String, expected: String)
    case unknown(ToolID, setting: String)

    public var description: String {
        switch self {
        case let .newerVersion(tool, found, supported):
            let name = tool.rawValue
            return localized("\(name) settings are from a newer Lightmill (version \(found); this one reads up to \(supported))")
        case let .missing(tool, setting):
            let name = tool.rawValue
            return localized("\(name) settings are damaged: \(setting) is missing")
        case let .wrongValue(tool, setting, expected):
            let name = tool.rawValue
            return localized("\(name) settings are damaged: \(setting) isn't \(expected)")
        case let .unknown(tool, setting):
            let name = tool.rawValue
            return localized("\(name) settings are damaged: it has no setting called \(setting)")
        }
    }
}

extension [String: SettingValue] {
    /// The value of a setting by its name, where a dot goes into a part ("shadows.hue").
    subscript(setting name: String) -> SettingValue? {
        get {
            guard let dot = name.firstIndex(of: ".") else { return self[name] }
            guard case .object(let part)? = self[String(name[..<dot])] else { return nil }
            return part[setting: String(name[name.index(after: dot)...])]
        }
        set {
            guard let dot = name.firstIndex(of: ".") else { self[name] = newValue; return }
            let head = String(name[..<dot])
            var part: [String: SettingValue] = [:]
            if case .object(let now)? = self[head] { part = now }
            part[setting: String(name[name.index(after: dot)...])] = newValue
            self[head] = .object(part)
        }
    }

    /// Every setting's name, those in parts too.
    var settingNames: Set<String> {
        reduce(into: []) { names, item in
            if case .object(let part) = item.value { names.formUnion(part.settingNames.map { item.key + "." + $0 }) } else { names.insert(item.key) }
        }
    }
}
