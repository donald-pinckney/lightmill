import Foundation
import LightmillCore

/// Where lensfun's lens profiles stand on this device.
enum LensProfilesState: Equatable {
    /// Not downloaded yet (nothing has needed them).
    case none
    case downloading
    case ready
    case failed(String)
}

extension Library {
    var lensProfileUpdater: LensProfileUpdater { LensProfileUpdater(folder: LocalData.lensProfiles) }

    /// At launch: the profiles downloaded before, if any; refreshed in the background
    /// when they're over a month old.
    func loadLensProfiles() {
        let updater = lensProfileUpdater
        Task {
            let db = await Task.detached(priority: .utility) { updater.cached() }.value
            guard let db else { return }
            useLensProfiles(db)
            let age = (try? FileManager.default.attributesOfItem(atPath: updater.folder.appendingPathComponent("timestamp").path)[.modificationDate]
                       as? Date).map { Date().timeIntervalSince($0) } ?? 0
            if age > 30 * 86_400 { _ = await ensureLensProfiles(refresh: true) }
        }
    }

    /// Downloads lensfun's profiles from lensfun's site if this device doesn't have them
    /// (downloaded on demand, never bundled). Returns whether they're ready.
    @discardableResult
    func ensureLensProfiles(refresh: Bool = false) async -> Bool {
        if LensProfiles.shared.database != nil && !refresh { return true }
        if let running = lensDownload { return await running.value }
        let updater = lensProfileUpdater
        if !refresh { lensProfiles = .downloading }
        let task = Task<Bool, Never> {
            do {
                let db = try await updater.update()
                useLensProfiles(db)
                return true
            } catch {
                if LensProfiles.shared.database == nil {
                    lensProfiles = .failed(String(localized: "Couldn't download lens profiles. Check the connection and try again."))
                }
                return LensProfiles.shared.database != nil
            }
        }
        lensDownload = task
        let ok = await task.value
        lensDownload = nil
        return ok
    }

    /// Puts a database in use, and redraws whatever it changes.
    private func useLensProfiles(_ db: LensDatabase) {
        LensProfiles.shared.database = db
        lensProfiles = .ready
        lensProfilesChanged()
    }

    /// Whether any edit in the library corrects its lens: then the profiles are needed.
    func editsNeedLensProfiles(_ graph: EditGraph) -> Bool {
        graph.path().contains { graph.nodes[$0].map { $0.tool == .lensCorrection && $0.isOn } ?? false }
    }
}
