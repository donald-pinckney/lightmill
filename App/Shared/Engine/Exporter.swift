import Foundation
import LightmillApple
import LightmillCore

/// Full-resolution export.
enum Exporter {
    typealias Format = PhotoWriter.Format

    /// Renders a photo at full resolution into a temporary file and returns its URL.
    /// Needs the original on this device; otherwise queue an export job instead.
    static func export(original: URL, filename: String, history: EditHistory, format: Format,
                       space: OutputEncoder.Space = .displayP3, renderer: RenderService) async throws -> URL {
        let decoded = try await DecodeQueue.run(priority: .high) { try Platform.withAccess(to: original) { try PhotoDecoding.decode($0, with: .apple) } }
        let result = try await renderer.render(decoded, history: history)
        let stem = (filename as NSString).deletingPathExtension
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(stem).appendingPathExtension(format.type.preferredFilenameExtension ?? "img")
        let image = result.image
        try await DecodeQueue.run(priority: .high) { try PhotoWriter.write(image, format: format, space: space, to: url) }
        return url
    }

    /// Settings stored in a synced export job.
    struct JobSettings: Codable {
        var format: String
        var space: String
    }
}
