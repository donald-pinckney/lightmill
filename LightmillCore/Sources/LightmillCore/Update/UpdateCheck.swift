import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A release's version, as its tag names it: `v0.2.0`, `0.1.0-alpha.2`. Ordered as
/// semantic versioning orders them, so 0.1.0-alpha.2 comes after 0.1.0-alpha.1 and before
/// 0.1.0.
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    /// Major, minor, patch (missing parts count as 0).
    public var numbers: [Int]
    /// The parts after the hyphen ("alpha", "2"); empty for a full release.
    public var prerelease: [String]

    public init?(_ text: String) {
        var s = Substring(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if s.first == "v" || s.first == "V" { s = s.dropFirst() }
        if let plus = s.firstIndex(of: "+") { s = s[..<plus] }  // build metadata doesn't order
        let core: Substring
        if let dash = s.firstIndex(of: "-") {
            core = s[..<dash]
            prerelease = s[s.index(after: dash)...].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !prerelease.isEmpty, !prerelease.contains(where: \.isEmpty) else { return nil }
        } else {
            core = s
            prerelease = []
        }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.allSatisfy(\.isASCII), let n = Int(p), n >= 0 else { return nil }
            numbers.append(n)
        }
        self.numbers = numbers + Array(repeating: 0, count: 3 - numbers.count)
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        numbers.map(String.init).joined(separator: ".") + (prerelease.isEmpty ? "" : "-" + prerelease.joined(separator: "."))
    }

    public static func < (a: ReleaseVersion, b: ReleaseVersion) -> Bool {
        if a.numbers != b.numbers { return a.numbers.lexicographicallyPrecedes(b.numbers) }
        // A full release comes after its prereleases.
        if a.prerelease.isEmpty || b.prerelease.isEmpty { return !a.prerelease.isEmpty && b.prerelease.isEmpty }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (m?, n?): return m < n
            case (.some, nil): return true    // numbers before words
            case (nil, .some): return false
            case (nil, nil): return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }
}

/// Whether a newer Lightmill has been released: the Mac app asks GitHub for the public
/// repository's releases at most once a day. The request carries no account and nothing
/// about the person or their photos, and the app only says that the new version exists,
/// with a link to lightmill.app; it doesn't download or install anything.
public enum UpdateCheck {
    /// The public repository's releases, newest first (GitHub's API, no sign-in).
    public static let releasesURL = URL(string: "https://api.github.com/repos/donald-pinckney/lightmill/releases?per_page=30")!
    /// Where the notice sends people to download the new version.
    public static let downloadURL = URL(string: "https://lightmill.app/")!
    /// How long after a check the next one is due.
    public static let interval: TimeInterval = 24 * 60 * 60

    /// What the app remembers between launches.
    public struct State: Codable, Equatable, Sendable {
        /// When GitHub was last asked (successfully or not).
        public var checked: Date?
        /// The newest release the last check found that's newer than this app.
        public var available: String?
        /// A version the person chose not to hear about again.
        public var dismissed: String?
        public init(checked: Date? = nil, available: String? = nil, dismissed: String? = nil) {
            self.checked = checked; self.available = available; self.dismissed = dismissed
        }
    }

    /// Whether it's time to ask GitHub again. A clock that has gone backwards counts as due.
    public static func isDue(_ state: State, now: Date) -> Bool {
        guard let checked = state.checked else { return true }
        return now.timeIntervalSince(checked) >= interval || now < checked
    }

    /// The version to tell the person about, if any: the one found, if it's newer than the
    /// running app and they haven't dismissed it.
    public static func notice(_ state: State, current: ReleaseVersion) -> ReleaseVersion? {
        guard let text = state.available, let v = ReleaseVersion(text), v > current, text != state.dismissed else { return nil }
        return v
    }

    /// The newest published release newer than `current`, from GitHub's list of releases.
    /// Drafts are skipped, and prereleases (alphas, betas) count only while the running
    /// app is one: someone on a full release hears only of full releases.
    public static func newest(in releases: Data, newerThan current: ReleaseVersion) throws -> ReleaseVersion? {
        struct Release: Decodable {
            var tag_name: String
            var draft: Bool?
            var prerelease: Bool?
        }
        let list = try JSONDecoder().decode([Release].self, from: releases)
        return list
            .filter { $0.draft != true && (current.isPrerelease || $0.prerelease != true) }
            .compactMap { ReleaseVersion($0.tag_name) }
            .filter { $0 > current && (current.isPrerelease || !$0.isPrerelease) }
            .max()
    }

    /// Asks GitHub if it's due, and returns the state to remember. A failed request (no
    /// network, GitHub's rate limit) keeps what was known and waits for the next day.
    /// `fetch` gets a URL's contents (over the network by default).
    public static func run(_ state: State, current: ReleaseVersion, now: Date,
                           fetch: @Sendable (URL) async throws -> Data = Self.download) async -> State {
        guard isDue(state, now: now) else { return state }
        var next = state
        next.checked = now
        do {
            // Nothing newer clears what an earlier check found (a release taken down).
            next.available = try newest(in: try await fetch(releasesURL), newerThan: current)?.description
        } catch {}
        return next
    }

    /// Fetches a URL with no cookies, cache or stored credentials, and a plain user agent.
    @Sendable public static func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Lightmill", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
