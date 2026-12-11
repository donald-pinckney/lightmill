import CBZip2
import XCTest
@testable import LightmillCore

final class LensProfileUpdaterTests: XCTestCase {
    func bzip2(_ data: Data) -> Data {
        var src = [CChar](repeating: 0, count: data.count)
        data.withUnsafeBytes { raw in src.withUnsafeMutableBytes { $0.copyMemory(from: raw) } }
        var out = [CChar](repeating: 0, count: data.count + data.count / 100 + 600)
        var len = UInt32(out.count)
        XCTAssertEqual(BZ2_bzBuffToBuffCompress(&out, &len, &src, UInt32(src.count), 9, 0, 0), BZ_OK)
        return Data(out.prefix(Int(len)).map { UInt8(bitPattern: $0) })
    }

    func tar(_ files: [(String, Data)]) -> Data {
        var d = Data()
        for (name, body) in files {
            var h = [UInt8](repeating: 0, count: 512)
            func put(_ s: String, _ at: Int) { for (i, b) in s.utf8.enumerated() { h[at + i] = b } }
            put(name, 0); put("0000644", 100); put("0000000", 108); put("0000000", 116)
            put(String(format: "%011o", body.count), 124); put("00000000000", 136)
            h[156] = UInt8(ascii: "0"); put("ustar", 257); put("00", 263)
            put("        ", 148)
            let sum = h.reduce(0) { $0 + Int($1) }
            put(String(format: "%06o", sum) + "\0 ", 148)
            d.append(contentsOf: h); d.append(body)
            d.append(Data(count: (512 - body.count % 512) % 512))
        }
        d.append(Data(count: 1024))
        return d
    }

    func testUnpacksAndCachesTheDatabase() throws {
        let archive = bzip2(tar([("db/mil-test.xml", Data(LensCorrectionTests.xml.utf8)), ("db/README", Data("x".utf8))]))
        XCTAssertEqual(try BZip2.decompress(archive).count, try TarArchive.files(BZip2.decompress(archive)).reduce(0) { $0 + 512 + ($1.data.count + 511) / 512 * 512 } + 1024)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lensfun-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let updater = LensProfileUpdater(folder: folder)
        XCTAssertNil(updater.cached())
        let db = try updater.install(archive: archive, timestamp: 1234)
        XCTAssertEqual(db.lenses.count, 2)
        XCTAssertEqual(updater.cachedTimestamp, 1234)
        XCTAssertEqual(updater.cached()?.lenses.map(\.model), db.lenses.map(\.model))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), ["mil-test.xml", "timestamp"],
                       "only the XML files, unmodified")
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("mil-test.xml")), Data(LensCorrectionTests.xml.utf8))
        XCTAssertThrowsError(try BZip2.decompress(Data("not bzip2".utf8)))
    }

    /// The download: picks the newest format Lightmill reads, and doesn't download again
    /// until lensfun publishes something newer.
    func testDownloadsOnlyWhenNewer() async throws {
        let site = FileManager.default.temporaryDirectory.appendingPathComponent("lensfun-site-\(UUID().uuidString)")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lensfun-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: site); try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("[1000, [0, 1, 2, 3], []]".utf8).write(to: site.appendingPathComponent("versions.json"))
        try bzip2(tar([("mil-test.xml", Data(LensCorrectionTests.xml.utf8))])).write(to: site.appendingPathComponent("version_2.tar.bz2"))
        let updater = LensProfileUpdater(folder: folder, baseURL: site)
        let local: @Sendable (URL) async throws -> Data = { try Data(contentsOf: $0) }
        let first = try await updater.update(fetch: local)
        XCTAssertEqual(first.lenses.count, 2)
        XCTAssertEqual(updater.cachedTimestamp, 1000)
        // Same timestamp: the archive isn't fetched again (it's gone, and that's fine).
        try FileManager.default.removeItem(at: site.appendingPathComponent("version_2.tar.bz2"))
        let again = try await updater.update(fetch: local)
        XCTAssertEqual(again.lenses.count, 2)
        // A format Lightmill can't read only: an error, not a wrong database.
        try Data("[2000, [3], []]".utf8).write(to: site.appendingPathComponent("versions.json"))
        do { _ = try await updater.update(fetch: local); XCTFail("should fail") } catch {
            XCTAssertEqual(error as? LensProfileUpdater.Failure, .noUsableVersion)
        }
    }
}
