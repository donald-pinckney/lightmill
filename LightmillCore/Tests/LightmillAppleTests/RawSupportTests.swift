#if canImport(CoreImage)
import Foundation
import LightmillApple
import LightmillCore
import XCTest

/// What import asks of every raw (`RawSupport`), end to end from a file.
final class RawSupportTests: XCTestCase {
    func temporary(_ name: String, _ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// A raw neither LibRaw nor Apple's decoder can read isn't imported, and developing it
    /// is an error, not an empty photo (#19).
    func testARawNeitherDecoderReadsIsLeftOut() throws {
        let url = try temporary("IMG_0001.CR2", Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) }))
        XCTAssertEqual(RawSupport.check(url), RawSupport.Check(verdict: .cantDevelop, camera: nil))
        XCTAssertNil(RawSupport.knownProblem(url))
        XCTAssertThrowsError(try PhotoDecoding.decode(url, DecodeRequest(maxEdge: 256), with: .apple))
    }

    /// Real raws (not committed) are checked, quickly, and named by their camera:
    ///
    ///     LIGHTMILL_RAW_SAMPLES=~/raws swift test --filter RawSupportTests
    func testRealRaws() throws {
        guard let dir = ProcessInfo.processInfo.environment["LIGHTMILL_RAW_SAMPLES"] else { throw XCTSkip("set LIGHTMILL_RAW_SAMPLES") }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: (dir as NSString).expandingTildeInPath),
                                                                includingPropertiesForKeys: nil)
            .filter { PhotoInfo.isRaw(filename: $0.lastPathComponent) }
        XCTAssertFalse(files.isEmpty)
        let start = Date()
        for url in files {
            let check = RawSupport.check(url)
            XCTAssertNotNil(check.camera, url.lastPathComponent)
            print("\(url.lastPathComponent): \(check.camera ?? "?") — \(check.verdict)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start) / Double(files.count), 0.05, "fast enough to ask of every raw at import")
    }
}
#endif
