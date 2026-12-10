import Foundation

/// Hybrid logical clock timestamp: wall-clock milliseconds, a counter for events in the
/// same millisecond, and the device that made the change as a tie-breaker. Orders edits
/// across devices even when their clocks disagree a little.
public struct HLC: Codable, Comparable, Hashable, Sendable, CustomStringConvertible {
    public var millis: Int64
    public var counter: Int32
    public var device: String

    public init(millis: Int64, counter: Int32 = 0, device: String) {
        self.millis = millis; self.counter = counter; self.device = device
    }

    public static func < (a: HLC, b: HLC) -> Bool {
        (a.millis, a.counter, a.device) < (b.millis, b.counter, b.device)
    }

    public var description: String { "\(millis).\(counter)@\(device)" }
}

/// Issues HLC timestamps for one device.
public final class HLCClock: @unchecked Sendable {
    public let device: String
    private var last: HLC
    private let lock = NSLock()
    private let now: () -> Int64

    public init(device: String, now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.device = device
        self.now = now
        last = HLC(millis: 0, device: device)
    }

    /// A timestamp for a local change.
    public func tick() -> HLC {
        lock.lock(); defer { lock.unlock() }
        let wall = now()
        last = wall > last.millis ? HLC(millis: wall, device: device) : HLC(millis: last.millis, counter: last.counter + 1, device: device)
        return last
    }

    /// Advances past a timestamp seen from another device, so later local changes win.
    public func observe(_ remote: HLC) {
        lock.lock(); defer { lock.unlock() }
        if remote.millis > last.millis || (remote.millis == last.millis && remote.counter >= last.counter) {
            last = HLC(millis: remote.millis, counter: remote.counter, device: device)
        }
    }
}

/// A stable identity for a photo that doesn't depend on where it's stored: the same raw
/// in a Mac folder, an iPad's Files app and the Photos library gets the same key, so
/// devices importing it independently agree on its id.
public struct PhotoKey: Codable, Hashable, Sendable, CustomStringConvertible {
    /// FNV-1a hash of the file's size and its first 256 KB (headers and the start of the
    /// image data, which differ between any two shots).
    public var contentHash: String
    /// darktable duplicate number (0 for the original), so virtual copies sync separately.
    public var version: Int

    public init(contentHash: String, version: Int = 0) {
        self.contentHash = contentHash
        self.version = version
    }

    public static func forFile(at url: URL, version: Int = 0) throws -> PhotoKey {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: 256 * 1024) ?? Data()
        let size = try handle.seekToEnd()
        return PhotoKey(contentHash: fingerprint(head: head, size: size), version: version)
    }

    public static func fingerprint(head: Data, size: UInt64) -> String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        func eat(_ b: UInt8) { h ^= UInt64(b); h = h &* 0x0000_0100_0000_01b3 }
        withUnsafeBytes(of: size.littleEndian) { $0.forEach(eat) }
        head.forEach(eat)
        return String(format: "%016llx", h)
    }

    public var description: String { version == 0 ? contentHash : "\(contentHash)_\(version)" }
}
