import Foundation
import Observation
import LightmillCore

/// Runs export jobs queued on other devices for photos whose original is on this one.
/// The results go to the export folder chosen in Settings (or the app's Exports folder).
@MainActor @Observable
final class ExportJobRunner {
    private let library: Library
    private(set) var running: String?
    private(set) var completed = 0

    init(library: Library) { self.library = library }

    /// The folder exports go to: the user's choice, else Documents/Exports.
    static var destination: URL {
        if let data = LocalData.defaults.data(forKey: "exportFolder"), let url = try? Platform.resolve(bookmark: data) {
            return url
        }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Exports")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func setDestination(_ url: URL) throws {
        LocalData.defaults.set(try Platform.bookmark(for: url), forKey: "exportFolder")
    }

    /// Runs every job this device can do, one at a time.
    func runPending() async {
        guard running == nil, !library.isReadOnly, let jobs = try? library.store.exportJobsRunnableHere() else { return }
        for job in jobs {
            guard let original = library.originalURL(for: job.photoID),
                  let photo = library.photos.first(where: { $0.id == job.photoID }) else { continue }
            running = photo.info.filename
            defer { running = nil }
            do {
                try library.store.claim(job)
                let settings = try? JSONDecoder().decode(Exporter.JobSettings.self, from: job.settings)
                let format = settings.flatMap { Exporter.Format(rawValue: $0.format) } ?? .jpeg
                let temp = try await Exporter.export(original: original, filename: photo.info.filename,
                                                     history: library.edit(for: job.photoID), format: format,
                                                     renderer: library.renderer)
                let dest = try Platform.withAccess(to: Self.destination) { folder -> URL in
                    let dest = folder.appendingPathComponent(temp.lastPathComponent)
                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: temp, to: dest)
                    return dest
                }
                try library.store.complete(job, result: dest.lastPathComponent)
                completed += 1
            } catch {
                Log.export.error("export failed: \(String(describing: error), privacy: .public)")
                try? library.store.fail(job, reason: error.localizedDescription)
            }
        }
    }
}
