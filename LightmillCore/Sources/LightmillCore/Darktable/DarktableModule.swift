import Foundation

/// A tool that darktable has a module for: its settings as darktable's binary format, a C
/// struct with a version. Used to import and export, and by `EditHistory`, which still
/// holds darktable's data. Lightmill's own format is `Tool.settings`.
///
/// Each tool's codec is in `Codecs/`, over the fields of its module type. Fields only
/// darktable uses are kept there too, so that writing gives back what was read.
public protocol DarktableModule: Tool {
    /// darktable's operation name, e.g. "sigmoid".
    static var operation: String { get }
    /// The darktable params version this struct matches.
    static var version: Int32 { get }
    /// Decodes a darktable params blob.
    init(darktable blob: Data, version: Int32) throws
    /// Encodes as a darktable params blob at `Self.version`.
    func darktableBlob() -> Data
    /// The version written into XMP sidecars: the newest that darktable's latest
    /// release reads. darktable upgrades older versions but can't read newer ones, so
    /// when Lightmill follows darktable's development branch, sidecars stay a version behind.
    static var sidecarVersion: Int32 { get }
    /// Encodes as a darktable params blob at `version`, or nil if Lightmill can't write it.
    func darktableBlob(version: Int32) -> Data?
}

public extension DarktableModule {
    static var sidecarVersion: Int32 { version }

    func darktableBlob(version: Int32) -> Data? { version == Self.version ? darktableBlob() : nil }

    /// A history item for these settings.
    func historyItem(enabled: Bool = true, multiPriority: Int32 = 0, carryingOver previous: HistoryItem? = nil) -> HistoryItem {
        HistoryItem(operation: Self.operation, moduleVersion: Self.version, enabled: enabled, params: darktableBlob(),
                    blendVersion: previous?.blendVersion ?? BlendSettings.currentVersion,
                    blendParams: previous?.blendParams ?? Data(),
                    multiPriority: multiPriority, multiName: previous?.multiName ?? "",
                    multiNameHandEdited: previous?.multiNameHandEdited ?? false)
    }
}

public enum ModuleDecodeError: Error, Equatable, CustomStringConvertible {
    case unsupportedVersion(operation: String, found: Int32, supported: Int32)
    case malformed(operation: String, detail: String)

    public var description: String {
        switch self {
        case let .unsupportedVersion(op, found, supported):
            return found > supported
                ? localized("\(op) v\(found) is from a newer darktable than Lightmill knows (it reads up to v\(supported))")
                : localized("\(op) v\(found) is older than Lightmill reads (v\(supported)); open the image in darktable once to upgrade it")
        case let .malformed(op, detail):
            return localized("\(op) settings are damaged: \(detail)")
        }
    }
}
