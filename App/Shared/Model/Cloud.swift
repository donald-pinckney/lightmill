import CryptoKit
import Foundation
import LightmillCore
import SwiftUI

/// Where the cloud stands, for the views that show it.
enum CloudStatus: Equatable {
    /// This build has no cloud: everything stays on this device.
    case unavailable
    case signedOut
    case idle(email: String?)
    case syncing
    case failed(String)
}

/// Everything the apps use from a cloud service: syncing the library between devices,
/// fetching proxies and originals other devices uploaded, and the account screen.
///
/// The open-source build has no cloud (`LocalOnlyCloud`): the library, editing, culling
/// and export all work on the device alone. Lightmill's hosted sync (Supabase and R2) is a
/// separate, private module that supplies its own `CloudServices` when the app is built
/// with `LIGHTMILL_CLOUD`.
@MainActor
protocol CloudService: AnyObject {
    var status: CloudStatus { get }
    /// Goes up whenever changes from other devices arrive, so open views can reload.
    var generation: Int { get }
    /// Called after changes from other devices were applied.
    var onRemoteChanges: () -> Void { get set }
    /// Restores a saved session and starts syncing.
    func start() async
    /// Syncs shortly, coalescing bursts of local changes.
    func scheduleSoon()
    func syncNow() async
    /// Handles a URL the app was opened with (sign-in links). Returns whether it was one.
    @discardableResult func handle(_ url: URL) -> Bool
    /// A proxy another device made, from the cloud: the proxy and its encoded bytes.
    func downloadProxy(_ record: ProxyInfo, photoID: String) async -> (proxy: Proxy, data: Data)?
    /// An original another device uploaded.
    func downloadRaw(storageKey: String) async -> Data?
    /// The account screen, or nil when there's no cloud.
    func accountView() -> AnyView?
}

extension CloudService {
    /// Whether this build has a cloud at all.
    var isAvailable: Bool { status != .unavailable }
}

/// The open-source build's cloud: none. Nothing leaves the device (lens profiles, which
/// are downloaded from lensfun's project, are the one network request the app makes).
@MainActor
final class LocalOnlyCloud: CloudService {
    let status = CloudStatus.unavailable
    let generation = 0
    var onRemoteChanges: () -> Void = {}
    func start() async {}
    func scheduleSoon() {}
    func syncNow() async {}
    func handle(_ url: URL) -> Bool { false }
    func downloadProxy(_ record: ProxyInfo, photoID: String) async -> (proxy: Proxy, data: Data)? { nil }
    func downloadRaw(storageKey: String) async -> Data? { nil }
    func accountView() -> AnyView? { nil }
}

#if !LIGHTMILL_CLOUD
/// Makes the app's cloud. Built with `LIGHTMILL_CLOUD`, the private cloud module provides
/// this instead.
enum CloudServices {
    @MainActor static func make(store: LightmillStore, proxies: ProxyCache) -> any CloudService { LocalOnlyCloud() }
}
#endif

/// A file's content hash as stored with its record (`ProxyInfo.contentHash`): SHA-256,
/// in hex. Cloud storage checks downloads against it.
enum ContentHash {
    static func of(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
