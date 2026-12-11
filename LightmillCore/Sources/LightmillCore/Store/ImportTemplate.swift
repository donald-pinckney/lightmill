import Foundation

/// Metadata given to every photo as it's imported: who made it, its copyright, and
/// keywords. Kept in the synced settings, so every device imports alike.
///
/// It only fills in: a photo that already has a creator or rights (from a darktable
/// import, say) keeps them, and keywords are added to any it has.
public struct ImportTemplate: Codable, Equatable, Sendable {
    public var creator = ""
    /// "{year}" becomes the year the photo was taken (or imported, if the file doesn't
    /// say): "© {year} Ana Lee".
    public var rights = ""
    /// Keyword paths, each from the top of the hierarchy ("Places", "Spain").
    public var keywords: [[String]] = []
    public var enabled = true

    public init() {}

    public var isEmpty: Bool {
        creator.trimmingCharacters(in: .whitespaces).isEmpty && rights.trimmingCharacters(in: .whitespaces).isEmpty
            && keywords.isEmpty
    }

    /// Whether imports should use it.
    public var applies: Bool { enabled && !isEmpty }

    /// The rights text for a photo taken at `date` (nil: now).
    public func rights(for date: Date?, calendar: Calendar = LightmillStore.captureCalendar) -> String {
        let year = calendar.component(.year, from: date ?? Date())
        return rights.replacingOccurrences(of: "{year}", with: String(year))
    }

    /// Keywords as typed: comma-separated, each a path with "|", "›" or ">" between
    /// levels ("Places › Spain, travel").
    public static func keywords(fromText text: String) -> [[String]] {
        text.split(separator: ",").compactMap { part in
            let path = part.split(whereSeparator: { "|›>".contains($0) })
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return path.isEmpty ? nil : path
        }
    }

    /// The keywords as they'd be typed.
    public var keywordsText: String { keywords.map { $0.joined(separator: " › ") }.joined(separator: ", ") }
}

public extension LightmillStore {
    static let importTemplateKey = "import_template"

    func importTemplate() throws -> ImportTemplate {
        guard let json = try setting(Self.importTemplateKey), let data = json.data(using: .utf8),
              let t = try? JSONDecoder().decode(ImportTemplate.self, from: data) else { return ImportTemplate() }
        return t
    }

    func setImportTemplate(_ template: ImportTemplate) throws {
        let data = try JSONEncoder().encode(template)
        try setSetting(Self.importTemplateKey, String(decoding: data, as: UTF8.self))
    }

    /// Gives the photos the template's metadata, filling in only what they don't have.
    func applyImportTemplate(_ template: ImportTemplate, to photoIDs: [String]) throws {
        guard template.applies, !photoIDs.isEmpty else { return }
        let creator = template.creator.trimmingCharacters(in: .whitespaces)
        for id in photoIDs {
            if !creator.isEmpty, (try metadata("creator", for: id) ?? "").isEmpty {
                try setMetadata("creator", creator, for: id)
            }
            if !template.rights.trimmingCharacters(in: .whitespaces).isEmpty, (try metadata("rights", for: id) ?? "").isEmpty {
                try setMetadata("rights", template.rights(for: try photo(id)?.captureTime), for: id)
            }
        }
        for path in template.keywords { _ = try addKeyword(path: path, to: photoIDs) }
    }
}
