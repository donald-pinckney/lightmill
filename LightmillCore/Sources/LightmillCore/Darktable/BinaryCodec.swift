import Foundation

/// Reads darktable parameter blobs: packed little-endian C structs whose fields are
/// all 4 bytes wide (float, int32, gboolean, enums), so there is no padding.
public struct BlobReader {
    public enum Failure: Error, Equatable {
        case truncated(op: String, needed: Int, have: Int)
        case tooLong(op: String, read: Int, have: Int)
    }

    let bytes: [UInt8]
    public private(set) var offset = 0
    let op: String

    public init(_ data: Data, op: String = "") {
        self.bytes = [UInt8](data)
        self.op = op
    }

    public var remaining: Int { bytes.count - offset }
    public var isAtEnd: Bool { offset >= bytes.count }

    public mutating func u32() throws -> UInt32 {
        guard offset + 4 <= bytes.count else { throw Failure.truncated(op: op, needed: offset + 4, have: bytes.count) }
        let v = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        offset += 4
        return v
    }

    public mutating func i32() throws -> Int32 { Int32(bitPattern: try u32()) }
    /// The next `n` bytes as they are (for fields Lightmill keeps but doesn't interpret).
    public mutating func bytes(_ n: Int) throws -> Data {
        guard offset + n <= bytes.count else { throw Failure.truncated(op: op, needed: offset + n, have: bytes.count) }
        defer { offset += n }
        return Data(bytes[offset..<(offset + n)])
    }
    public mutating func f32() throws -> Float { Float(bitPattern: try u32()) }
    public mutating func bool() throws -> Bool { try u32() != 0 }
    public mutating func floats(_ n: Int) throws -> [Float] { try (0..<n).map { _ in try f32() } }

    /// Reads a float if the blob still has room, else returns `fallback`. For structs
    /// that only ever grow at the end (darktable's "append new params" convention).
    public mutating func f32(orDefault fallback: Float) -> Float { (try? f32()) ?? fallback }
    public mutating func i32(orDefault fallback: Int32) -> Int32 { (try? i32()) ?? fallback }

    /// Throws unless every byte was read. darktable checks a blob's size against its
    /// version; one longer than that version's struct is mislabelled or damaged, and
    /// reading the start of it would quietly misread it.
    public func finish() throws {
        guard remaining == 0 else { throw Failure.tooLong(op: op, read: offset, have: bytes.count) }
    }

    /// The bytes after the fields we understood, kept so a re-encode loses nothing.
    public func tail() -> Data { offset < bytes.count ? Data(bytes[offset...]) : Data() }
}

public struct BlobWriter {
    public private(set) var data = Data()
    public init() {}
    public mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    public mutating func i32(_ v: Int32) { u32(UInt32(bitPattern: v)) }
    public mutating func f32(_ v: Float) { u32(v.bitPattern) }
    public mutating func bool(_ v: Bool) { u32(v ? 1 : 0) }
    public mutating func floats(_ v: [Float]) { v.forEach { f32($0) } }
    public mutating func append(_ d: Data) { data.append(d) }
}
