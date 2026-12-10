import CBZip2
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Fetches lensfun's lens database from lensfun's own site and keeps it in a folder of
/// its XML files, unmodified. Scenic never bundles or redistributes it (DECISIONS.md:
/// "Lens profiles come from lensfun, downloaded on demand").
///
/// lensfun publishes `versions.json` (`[timestamp, [format versions], [other base URLs]]`)
/// and an archive per format version, `version_N.tar.bz2`, next to it.
public struct LensProfileUpdater: Sendable {
    public static let baseURL = URL(string: "https://lensfun.github.io/db/")!
    /// The database formats Scenic reads.
    public static let formats = [2, 1]
    public static let credit = "Lens profiles: the lensfun database by the lensfun contributors (lensfun.github.io), "
        + "CC BY-SA 3.0, downloaded from lensfun's site."

    public var folder: URL
    public var baseURL: URL

    public init(folder: URL, baseURL: URL = Self.baseURL) { self.folder = folder; self.baseURL = baseURL }

    public enum Failure: Error, Equatable { case noUsableVersion, badArchive(String), download(Int) }

    /// When the database in the folder was published (lensfun's timestamp), if there is one.
    public var cachedTimestamp: Int? {
        (try? String(contentsOf: folder.appendingPathComponent("timestamp"), encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The database in the folder, if it's been downloaded.
    public func cached() -> LensDatabase? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        let files = names.filter { $0.hasSuffix(".xml") }.sorted().compactMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }
        guard !files.isEmpty else { return nil }
        return try? LensDatabase(xml: files)
    }

    /// Downloads the newest database if lensfun has published a newer one than the folder
    /// has (or the folder is empty), and returns the database in the folder. `fetch` gets a
    /// URL's contents (over the network by default).
    public func update(fetch: @Sendable (URL) async throws -> Data = Self.download) async throws -> LensDatabase {
        let index = try Self.parseIndex(try await fetch(baseURL.appendingPathComponent("versions.json")))
        guard let version = Self.formats.first(where: index.versions.contains) else { throw Failure.noUsableVersion }
        if let have = cachedTimestamp, have >= index.timestamp, let db = cached() { return db }
        let archive = try await fetch(baseURL.appendingPathComponent("version_\(version).tar.bz2"))
        return try install(archive: archive, timestamp: index.timestamp)
    }

    @Sendable public static func download(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        try check(response)
        return data
    }

    /// Unpacks a `version_N.tar.bz2` into the folder (replacing what was there) and
    /// returns the database.
    public func install(archive: Data, timestamp: Int) throws -> LensDatabase {
        let files = try TarArchive.files(try BZip2.decompress(archive)).filter { $0.name.hasSuffix(".xml") }
        guard !files.isEmpty else { throw Failure.badArchive("no XML files") }
        let db = try LensDatabase(xml: files.map(\.data))
        let fm = FileManager.default
        let staging = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".new")
        try? fm.removeItem(at: staging)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        for f in files {
            let name = (f.name as NSString).lastPathComponent
            try f.data.write(to: staging.appendingPathComponent(name))
        }
        try Data("\(timestamp)\n".utf8).write(to: staging.appendingPathComponent("timestamp"))
        try? fm.removeItem(at: folder)
        try fm.moveItem(at: staging, to: folder)
        return db
    }

    static func check(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw Failure.download(http.statusCode) }
    }

    static func parseIndex(_ data: Data) throws -> (timestamp: Int, versions: [Int]) {
        guard let array = try JSONSerialization.jsonObject(with: data) as? [Any], array.count >= 2,
              let ts = (array[0] as? NSNumber)?.intValue, let versions = array[1] as? [NSNumber]
        else { throw Failure.badArchive("versions.json") }
        return (ts, versions.map(\.intValue))
    }
}

/// bzip2 decompression (the system's libbz2).
public enum BZip2 {
    public static func decompress(_ input: Data) throws -> Data {
        var stream = bz_stream()
        guard BZ2_bzDecompressInit(&stream, 0, 0) == BZ_OK else { throw LensProfileUpdater.Failure.badArchive("bzip2 init") }
        defer { BZ2_bzDecompressEnd(&stream) }
        var output = Data()
        let chunk = 1 << 16
        var buffer = [CChar](repeating: 0, count: chunk)
        var source = [CChar](repeating: 0, count: input.count)
        input.withUnsafeBytes { raw in source.withUnsafeMutableBytes { $0.copyMemory(from: raw) } }
        var result: Int32 = BZ_OK
        try source.withUnsafeMutableBufferPointer { src in
            stream.next_in = src.baseAddress
            stream.avail_in = UInt32(src.count)
            repeat {
                try buffer.withUnsafeMutableBufferPointer { out in
                    stream.next_out = out.baseAddress
                    stream.avail_out = UInt32(chunk)
                    result = BZ2_bzDecompress(&stream)
                    guard result == BZ_OK || result == BZ_STREAM_END else {
                        throw LensProfileUpdater.Failure.badArchive("bzip2 data (\(result))")
                    }
                    let produced = chunk - Int(stream.avail_out)
                    out.baseAddress!.withMemoryRebound(to: UInt8.self, capacity: produced) { output.append($0, count: produced) }
                }
                if result == BZ_OK && stream.avail_in == 0 && stream.avail_out != 0 {
                    throw LensProfileUpdater.Failure.badArchive("bzip2 data ends early")
                }
            } while result != BZ_STREAM_END
        }
        return output
    }
}

/// Reads the regular files of a tar archive (ustar / GNU, as `tar` writes them).
public enum TarArchive {
    public struct File: Sendable { public var name: String; public var data: Data }

    public static func files(_ tar: Data) throws -> [File] {
        let bytes = [UInt8](tar)
        var out: [File] = []
        var offset = 0
        var longName: String?
        func field(_ start: Int, _ length: Int) -> String {
            let slice = bytes[(offset + start)..<(offset + start + length)]
            return String(decoding: slice.prefix { $0 != 0 }, as: UTF8.self)
        }
        while offset + 512 <= bytes.count {
            if bytes[offset..<(offset + 512)].allSatisfy({ $0 == 0 }) { break }
            let sizeText = field(124, 12).trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
            guard let size = Int(sizeText, radix: 8) else { throw LensProfileUpdater.Failure.badArchive("tar header") }
            let type = bytes[offset + 156]
            var name = field(0, 100)
            let prefix = field(345, 155)
            if field(257, 5) == "ustar", !prefix.isEmpty { name = prefix + "/" + name }
            let start = offset + 512
            guard start + size <= bytes.count else { throw LensProfileUpdater.Failure.badArchive("tar truncated") }
            let body = Data(bytes[start..<(start + size)])
            switch type {
            case UInt8(ascii: "L"):   // GNU long name for the next entry
                longName = String(decoding: body.prefix { $0 != 0 }, as: UTF8.self)
            case 0, UInt8(ascii: "0"):
                out.append(File(name: longName ?? name, data: body))
                longName = nil
            default:
                longName = nil
            }
            offset = start + (size + 511) / 512 * 512
        }
        return out
    }
}
