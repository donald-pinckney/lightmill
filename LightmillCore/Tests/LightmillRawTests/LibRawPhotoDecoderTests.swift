import Foundation
import LightmillTestSupport
import XCTest
@testable import LightmillCore
@testable import LightmillRaw

/// LibRaw as the apps' raw decoder (`LibRawPhotoDecoder`): what it reads from the file
/// itself, with nothing filled in from another decoder, and the size it decodes at.
final class LibRawPhotoDecoderTests: XCTestCase {
    func write(_ dng: SyntheticDNG, _ name: String = "test.dng") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)-\(name)")
        try dng.data().write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// The camera's exposure compensation, which LibRaw itself doesn't keep (#65): read by
    /// the shim, in either byte order, from a file and from memory.
    func testReadsTheExposureCompensation() throws {
        for bigEndian in [false, true] {
            var dng = SyntheticDNG()
            dng.bigEndian = bigEndian
            dng.exposureBias = (-1, 2)
            let order = bigEndian ? "big-endian" : "little-endian"
            XCTAssertEqual(try LibRawDecoder.decode(file: write(dng)).context.exposureBias, -0.5, order)
            XCTAssertEqual(try LibRawDecoder.decode(data: dng.data()).context.exposureBias, -0.5, order)
            XCTAssertEqual(try LibRawDecoder.headers(file: write(dng)).exposureBias, -0.5, order)
            XCTAssertEqual(try LibRawPhotoDecoder().decode(write(dng), DecodeRequest(maxEdge: 64)).context.exposureBias, -0.5, order)
            dng.exposureBias = (2, 3)
            XCTAssertEqual(try LibRawDecoder.decode(data: dng.data()).context.exposureBias, 2.0 / 3, accuracy: 1e-6, order)
        }
    }

    func testNoExposureCompensationIsZero() throws {
        XCTAssertEqual(try LibRawDecoder.decode(data: SyntheticDNG().data()).context.exposureBias, 0)
        XCTAssertEqual(try LibRawDecoder.headers(file: write(SyntheticDNG())).exposureBias, 0)
    }

    /// Big-endian files decode like little-endian ones (the writer's other byte order).
    func testBothByteOrdersDecodeAlike() throws {
        var dng = SyntheticDNG()
        dng.scene = { x, y in SIMD3(Double(x) / 128, Double(y) / 96, 0.3) }
        let little = try LibRawDecoder.decode(data: dng.data()).image
        dng.bigEndian = true
        let big = try LibRawDecoder.decode(data: dng.data()).image
        XCTAssertEqual(little.pixels, big.pixels)
    }

    func testHeadersSayTheFullSizeAndOrientation() throws {
        var dng = SyntheticDNG()
        dng.orientation = 6
        let headers = try LibRawDecoder.headers(file: write(dng))
        XCTAssertEqual(headers.fullWidth, 128)
        XCTAssertEqual(headers.fullHeight, 96)
        XCTAssertEqual(headers.orientation, try LibRawDecoder.decode(data: dng.data()).context.fileOrientation)
        let id = try LibRawPhotoDecoder().identify(write(dng))
        XCTAssertEqual(id.fullWidth, 128)
        XCTAssertEqual(id.raw?.make, "Lightmill")
    }

    /// Half size only when that's still at least as big as asked for, from LibRaw's own
    /// size of the raw, the same on every platform (#68).
    func testDecodesAtHalfSizeOnlyWhenThatsBigEnough() throws {
        XCTAssertFalse(LibRawPhotoDecoder.decodesAtHalfSize(fullWidth: 128, fullHeight: 96, maxEdge: nil))
        XCTAssertFalse(LibRawPhotoDecoder.decodesAtHalfSize(fullWidth: 128, fullHeight: 96, maxEdge: 100))
        XCTAssertTrue(LibRawPhotoDecoder.decodesAtHalfSize(fullWidth: 128, fullHeight: 96, maxEdge: 64))
        XCTAssertTrue(LibRawPhotoDecoder.decodesAtHalfSize(fullWidth: 96, fullHeight: 128, maxEdge: 40))

        let url = try write(SyntheticDNG())
        let fit = try LibRawPhotoDecoder().decode(url, DecodeRequest(maxEdge: 100))
        XCTAssertEqual(fit.image.width, 100, "a full decode, downscaled")
        XCTAssertEqual(fit.fullWidth, 128)
        XCTAssertEqual(fit.context.scale, 100.0 / 128, accuracy: 1e-6)
        let half = try LibRawPhotoDecoder().decode(url, DecodeRequest(maxEdge: 64))
        XCTAssertEqual(half.image.width, 64, "a half-size decode")
        XCTAssertEqual(half.context.scale, 0.5, accuracy: 1e-6)
        let full = try LibRawPhotoDecoder().decode(url, DecodeRequest())
        XCTAssertEqual(full.image.width, 128)
        XCTAssertEqual(full.decoder, .libRaw)
    }

    /// Highlight reconstruction is the decoder's setting: off, blown areas clip to white.
    func testHighlightReconstructionIsTheDecodersSetting() throws {
        var dng = SyntheticDNG()
        dng.sensitivity = SIMD3(0.55, 1.0, 0.7)
        dng.scene = { _, _ in SIMD3(1.0, 0.8, 0.55) * 2 }
        let url = try write(dng)
        let rebuilt = try LibRawPhotoDecoder().decode(url, DecodeRequest()).image.rgb(64, 48)
        let clipped = try LibRawPhotoDecoder(reconstructHighlights: false).decode(url, DecodeRequest()).image.rgb(64, 48)
        XCTAssertGreaterThan(rebuilt.y, 1.05)
        XCTAssertEqual(clipped.x, 1, accuracy: 2e-3)
        XCTAssertEqual(clipped.y, 1, accuracy: 2e-3)
        XCTAssertEqual(clipped.z, 1, accuracy: 2e-3)
    }

    /// On Linux, where LibRaw is the only decoder, the route still works for raws, and says
    /// so for photos it can't open.
    func testLibRawOnlyRoute() throws {
        let photo = try PhotoDecoding.decode(write(SyntheticDNG(), "IMG_0001.DNG"), DecodeRequest(maxEdge: 64), with: .libRawOnly)
        XCTAssertEqual(photo.decoder, .libRaw)
        XCTAssertEqual(photo.image.width, 64)
        let jpeg = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).jpg")
        try Data([0xff, 0xd8, 0xff]).write(to: jpeg)
        defer { try? FileManager.default.removeItem(at: jpeg) }
        XCTAssertThrowsError(try PhotoDecoding.decode(jpeg, with: .libRawOnly))
    }
}
