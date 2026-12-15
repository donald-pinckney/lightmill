#if os(macOS)
import Foundation
import LightmillCore
import Observation

/// Whether a newer Lightmill is out (`UpdateCheck`), for the Mac app's sidebar. Only
/// builds from the release script know their version (`LightmillRelease` in Info.plist),
/// so builds from source never ask. iPhone and iPad are updated by the App Store.
///
/// To see the notice in a build from source:
///
///     -LightmillRelease 0.1.0-alpha.1 -LightmillUpdateAvailable 0.1.0-alpha.2
@MainActor @Observable
final class AppUpdates {
    /// The newer version to tell the person about.
    private(set) var available: ReleaseVersion?

    /// Off in Settings stops the daily request.
    static let enabledKey = "LightmillCheckForUpdates"
    private static let stateKey = "LightmillUpdateState"
    private let defaults = UserDefaults.standard

    /// The running app's version, as the release script tagged it.
    var current: ReleaseVersion? {
        (defaults.string(forKey: "LightmillRelease") ?? Bundle.main.object(forInfoDictionaryKey: "LightmillRelease") as? String)
            .flatMap(ReleaseVersion.init)
    }

    var enabled: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    private var state: UpdateCheck.State {
        get {
            var s = defaults.data(forKey: Self.stateKey).flatMap { try? JSONDecoder().decode(UpdateCheck.State.self, from: $0) } ?? .init()
            if let shown = defaults.string(forKey: "LightmillUpdateAvailable") { s.available = shown }
            return s
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.stateKey) }
    }

    /// At launch: shows what an earlier check found, then asks GitHub if a day has passed.
    func start() async {
        guard let current, enabled else { available = nil; return }
        available = UpdateCheck.notice(state, current: current)
        let next = await UpdateCheck.run(state, current: current, now: Date())
        if next != state {
            state = next
            Log.library.info("Update check: \(next.available ?? "nothing newer", privacy: .public)")
        }
        available = UpdateCheck.notice(state, current: current)
    }

    /// Not now: this version isn't mentioned again; a later one is.
    func dismiss() {
        guard let available else { return }
        state.dismissed = available.description
        self.available = nil
    }
}
#endif
