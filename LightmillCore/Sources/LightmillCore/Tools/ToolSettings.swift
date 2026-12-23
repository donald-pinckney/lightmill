import Foundation

/// Which tool a node is, in Lightmill's own names ("tone_mapping", not darktable's
/// "sigmoid"). Stored in libraries, so a name never changes once it has shipped.
///
/// Any name can be read: a library may hold tools from a newer Lightmill.
public struct ToolID: RawRepresentable, Hashable, Sendable, Codable, Comparable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    init(_ rawValue: String) { self.rawValue = rawValue }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }

    public static func < (a: ToolID, b: ToolID) -> Bool { a.rawValue < b.rawValue }
    public var description: String { rawValue }

    public static let denoise = ToolID("denoise")
    public static let lensCorrection = ToolID("lens_correction")
    public static let rotatePerspective = ToolID("rotate_perspective")
    public static let orientation = ToolID("orientation")
    public static let exposure = ToolID("exposure")
    public static let highlightsShadows = ToolID("highlights_shadows")
    public static let toneEqualizer = ToolID("tone_equalizer")
    public static let crop = ToolID("crop")
    public static let colorCalibration = ToolID("color_calibration")
    public static let sharpening = ToolID("sharpening")
    public static let colorMixer = ToolID("color_mixer")
    public static let colorGrading = ToolID("color_grading")
    public static let toneMapping = ToolID("tone_mapping")
    public static let localContrast = ToolID("local_contrast")
    public static let linearGradient = ToolID("linear_gradient")
    public static let radialGradient = ToolID("radial_gradient")
    public static let mix = ToolID("mix")
}

/// One value in a tool's settings: what JSON can hold, so that settings from a newer
/// Lightmill can be kept without understanding them.
public enum SettingValue: Equatable, Sendable, Codable {
    case bool(Bool)
    case number(Double)
    case text(String)
    case list([SettingValue])
    case object([String: SettingValue])
    case null

    /// A `Float`, as the shortest number that reads back as exactly the same one, so 0.7 is
    /// stored as 0.7 and not as 0.699999988079071.
    public init(_ value: Float) {
        // A whole number is the shortest already.
        let isWhole = value == value.rounded() && abs(value) < 16_777_216
        self = .number(isWhole ? Double(value) : Double("\(value)") ?? Double(value))
    }

    /// The number as a `Float`, exactly the one it was made from.
    public var float: Float? {
        guard case .number(let v) = self else { return nil }
        return Float(v)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        // The most common first: each wrong guess takes longer than reading the value.
        if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode([String: SettingValue].self) { self = .object(v) }
        else if c.decodeNil() { self = .null }
        else { self = .list(try c.decode([SettingValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .text(let v): try c.encode(v)
        case .list(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

/// A tool's settings as they're stored: values by name, and the version of the tool they're
/// for. In JSON: `{"version": 1, "exposure": 0.7, "black": 0}`.
public struct ToolSettings: Equatable, Sendable, Codable {
    public var version: Int
    public var values: [String: SettingValue]

    /// The name the version has in JSON, which no setting can have.
    static let versionKey = "version"

    public init(version: Int, values: [String: SettingValue] = [:]) {
        precondition(values[Self.versionKey] == nil, "a setting can't be called version")
        self.version = version
        self.values = values
    }

    public init(from decoder: Decoder) throws {
        var all = try decoder.singleValueContainer().decode([String: SettingValue].self)
        guard case .number(let v)? = all.removeValue(forKey: Self.versionKey), let version = Int(exactly: v), version > 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "settings without a version"))
        }
        self.version = version
        values = all
    }

    public func encode(to encoder: Encoder) throws {
        var all = values
        all[Self.versionKey] = .number(Double(version))
        var c = encoder.singleValueContainer()
        try c.encode(all)
    }
}
