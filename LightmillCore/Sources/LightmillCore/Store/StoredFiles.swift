import Foundation

/// Where a photo's files live in cloud storage, by key: what `ProxyInfo.storageKey` and
/// `.lightmillCloud(storageKey:)` record. The store keeps these keys whether or not a cloud
/// is in use, so a library can start syncing later without rewriting its records.
public enum StoredFiles {
    public enum Kind: String, Sendable {
        case proxies, raws
    }

    public static func key(_ kind: Kind, photoID: String, name: String) -> String {
        "\(kind.rawValue)/\(photoID)/\(name)"
    }
}
