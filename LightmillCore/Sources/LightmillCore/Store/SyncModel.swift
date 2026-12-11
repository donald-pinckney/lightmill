import Foundation

/// A column value that can travel between devices and the server.
///
/// JSON form, chosen to be readable in the server's database: null → `null`, integer →
/// a number, text → a string, double → `{"d": 1.5}`, blob → `{"b": "<base64>"}`.
/// (Doubles are wrapped so they can't be confused with integers.)
public enum SyncValue: Codable, Equatable, Hashable, Sendable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    var sqlite: SQLiteDatabase.Value {
        switch self {
        case .null: return .null
        case .int(let v): return .int(v)
        case .double(let v): return .double(v)
        case .text(let v): return .text(v)
        case .blob(let v): return .blob(v)
        }
    }

    init(_ v: SQLiteDatabase.Value?) {
        switch v {
        case .int(let x)?: self = .int(x)
        case .double(let x)?: self = .double(x)
        case .text(let x)?: self = .text(x)
        case .blob(let x)?: self = .blob(x)
        default: self = .null
        }
    }

    enum WrappedKeys: String, CodingKey { case d, b }

    public init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { self = .null; return }
        if let i = try? single.decode(Int64.self) { self = .int(i); return }
        if let s = try? single.decode(String.self) { self = .text(s); return }
        let keyed = try decoder.container(keyedBy: WrappedKeys.self)
        if let d = try keyed.decodeIfPresent(Double.self, forKey: .d) { self = .double(d); return }
        if let b = try keyed.decodeIfPresent(String.self, forKey: .b), let data = Data(base64Encoded: b) { self = .blob(data); return }
        throw DecodingError.dataCorruptedError(forKey: .b, in: keyed, debugDescription: "not a SyncValue")
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .null: var c = encoder.singleValueContainer(); try c.encodeNil()
        case .int(let v): var c = encoder.singleValueContainer(); try c.encode(v)
        case .text(let v): var c = encoder.singleValueContainer(); try c.encode(v)
        case .double(let v): var c = encoder.container(keyedBy: WrappedKeys.self); try c.encode(v, forKey: .d)
        case .blob(let v): var c = encoder.container(keyedBy: WrappedKeys.self); try c.encode(v.base64EncodedString(), forKey: .b)
        }
    }

    public var int: Int64? { SQLiteDatabase.Value(self).int }
    public var string: String? { if case .text(let s) = self { return s }; return nil }
    public var data: Data? { if case .blob(let d) = self { return d }; return nil }
}

extension SQLiteDatabase.Value {
    init(_ v: SyncValue) { self = v.sqlite }
}

/// One row-level change to a synced table. Changes are idempotent and merge by clock:
/// applying a change only takes effect if its clock is newer than the row's.
public struct SyncChange: Codable, Equatable, Sendable {
    public var table: String
    /// Primary-key columns.
    public var key: [String: SyncValue]
    /// Non-key columns. Ignored for deletions.
    public var values: [String: SyncValue]
    /// The row's clock after this change (an encoded `HLC`, which sorts as text).
    public var clock: String
    public var deleted: Bool

    public init(table: String, key: [String: SyncValue], values: [String: SyncValue], clock: String, deleted: Bool = false) {
        self.table = table
        self.key = key
        self.values = values
        self.clock = clock
        self.deleted = deleted
    }
}

/// Moves changes between a device and the sync service: `SupabaseSyncTransport` (in
/// LightmillSync) in the apps, `InMemorySyncServer` in tests.
public protocol SyncTransport: AnyObject {
    /// Where this transport's pull cursor is kept on the device. Different accounts (or
    /// services) need different cursors.
    var cursorKey: String { get }
    /// Uploads local changes. The server merges them with the same newest-clock rule.
    /// Returns the changes it turned away (new photos beyond the account's photo limit);
    /// the device keeps those and sends them again on later syncs.
    func push(_ changes: [SyncChange]) async throws -> [SyncChange]
    /// Changes accepted by the server after `cursor`, oldest first, and the new cursor.
    /// Rows whose latest version came from `excludingDevice` are left out (that device
    /// already has them), but the cursor still moves past them. May return only a page;
    /// callers pull again until the cursor stops moving.
    func pull(after cursor: Int64, excludingDevice: String?) async throws -> (changes: [SyncChange], cursor: Int64)
}

/// A sync server in memory: merges pushed changes by clock and hands out everything
/// accepted after a cursor. It's the reference for what the hosted service must do.
public final class InMemorySyncServer: SyncTransport {
    struct RowID: Hashable { let table: String; let key: [String: SyncValue] }

    private var rows: [RowID: SyncChange] = [:]
    private var log: [(seq: Int64, change: SyncChange)] = []
    private var seq: Int64 = 0
    private let lock = NSLock()

    public let cursorKey: String
    /// Largest page `pull` scans, to exercise paging like the real service (5000 rows).
    public var pageSize: Int
    /// Like the service's per-account photo limit: new photos beyond it are turned away.
    public var photoLimit: Int?

    public init(cursorKey: String = "cursor:memory", pageSize: Int = 5000) {
        self.cursorKey = cursorKey
        self.pageSize = pageSize
    }

    public func push(_ changes: [SyncChange]) throws -> [SyncChange] {
        lock.lock(); defer { lock.unlock() }
        var rejected: [SyncChange] = []
        if let limit = photoLimit {
            // Same rule as the server's sync_push: deletions in the batch free room first, then new
            // photos are admitted in key order up to the limit.
            let isLive = { (c: SyncChange?) in c.map { !$0.deleted } ?? false }
            let deletedNow = Set(changes.filter { $0.table == "photos" && $0.deleted }.map { RowID(table: "photos", key: $0.key) })
            var live = rows.filter { $0.key.table == "photos" && isLive($0.value) && !deletedNow.contains($0.key) }.count
            let newPhotos = changes.filter { $0.table == "photos" && !$0.deleted && !isLive(rows[RowID(table: "photos", key: $0.key)]) }
            for c in newPhotos.sorted(by: { $0.key.description < $1.key.description }) {
                if live < limit { live += 1 } else { rejected.append(c) }
            }
        }
        let refused = Set(rejected.map { RowID(table: $0.table, key: $0.key) })
        for c in changes where !refused.contains(RowID(table: c.table, key: c.key)) {
            let id = RowID(table: c.table, key: c.key)
            if let existing = rows[id], existing.clock >= c.clock { continue }
            rows[id] = c
            seq += 1
            log.append((seq, c))
        }
        return rejected
    }

    /// Like the service: the latest state of each row changed after `cursor`, in order,
    /// skipping rows last written by `excludingDevice`.
    public func pull(after cursor: Int64, excludingDevice: String?) throws -> (changes: [SyncChange], cursor: Int64) {
        lock.lock(); defer { lock.unlock() }
        let latest = Dictionary(log.map { (RowID(table: $0.change.table, key: $0.change.key), $0.seq) }, uniquingKeysWith: max)
        let page = log.filter { $0.seq > cursor && latest[RowID(table: $0.change.table, key: $0.change.key)] == $0.seq }
            .prefix(pageSize)
        let rows = page.map(\.change).filter { c in
            guard let device = excludingDevice else { return true }
            return !c.clock.hasSuffix("." + device)
        }
        return (rows, page.last?.seq ?? cursor)
    }

    /// Number of rows the server holds (for tests).
    public var rowCount: Int { lock.lock(); defer { lock.unlock() }; return rows.count }
}

extension HLC {
    /// Encodes so that text order equals clock order: "000001700000000000.000003.ipad".
    public var encoded: String { String(format: "%018lld.%06d.", millis, counter) + device }

    public init?(encoded s: String) {
        let parts = s.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let ms = Int64(parts[0]), let c = Int32(parts[1]) else { return nil }
        self.init(millis: ms, counter: c, device: String(parts[2]))
    }
}
