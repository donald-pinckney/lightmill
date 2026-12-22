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

/// What import stores about a raw comes from LibRaw too (#70): the shim reads the EXIF's own
/// make, model, capture time and lens, in either byte order.
final class LibRawMetadataTests: XCTestCase {
    func write(_ dng: SyntheticDNG) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).dng")
        try dng.data().write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testIdentifyReadsWhatImportStores() throws {
        for bigEndian in [false, true] {
            var dng = SyntheticDNG()
            dng.bigEndian = bigEndian
            dng.make = "NIKON CORPORATION"
            dng.model = "NIKON Z fc"
            dng.orientation = 8
            dng.dateTimeOriginal = "2025:01:12 15:04:05"
            dng.lensModel = "NIKKOR Z 28mm f/2.8 (SE)"
            dng.exposureBias = (2, 3)
            let order = bigEndian ? "big-endian" : "little-endian"
            let id = try LibRawPhotoDecoder().identify(write(dng))
            XCTAssertEqual(id.maker, "NIKON CORPORATION", order)
            XCTAssertEqual(id.model, "NIKON Z fc", order)
            XCTAssertEqual(id.lens, "NIKKOR Z 28mm f/2.8 (SE)", order)
            XCTAssertEqual(id.captureTime, PhotoIdentity.captureTime(exif: "2025:01:12 15:04:05"), order)
            XCTAssertEqual(id.captureTime?.timeIntervalSince1970, 1_736_694_245, order)
            XCTAssertEqual(try XCTUnwrap(id.exposureBias, order), 2.0 / 3, accuracy: 1e-6)
            XCTAssertEqual(id.orientation, FlipModule.orientation(exif: 8), order)
            XCTAssertEqual(id.fullWidth, 128, order)
            XCTAssertEqual(id.fullHeight, 96, order)
            XCTAssertNotNil(id.raw, "LibRaw's own names, for the camera table")
        }
    }

    func testWhatTheFileDoesntSayIsNil() throws {
        let id = try LibRawPhotoDecoder().identify(write(SyntheticDNG()))
        XCTAssertNil(id.exposureBias)
        XCTAssertNil(id.captureTime)
        XCTAssertNil(id.lens)
        XCTAssertEqual(id.maker, "Lightmill")

        var zero = SyntheticDNG()
        zero.exposureBias = (0, 1)
        XCTAssertEqual(try LibRawPhotoDecoder().identify(write(zero)).exposureBias, 0, "0 EV is recorded, not missing")
    }

    /// A raw that doesn't name its lens gets a name from the focal lengths and apertures it
    /// records (#74): Nikon's maker note, or the EXIF. The library's name (identify) and
    /// the one Lens Correction looks up (decode) are the same.
    func testLensWithoutANameIsDescribed() throws {
        func names(_ dng: SyntheticDNG) throws -> Set<String?> {
            let url = try write(dng)
            return [try LibRawPhotoDecoder().identify(url).lens, try LibRawDecoder.decode(file: url).context.camera?.lens]
        }
        var nikon = SyntheticDNG()
        nikon.make = "NIKON CORPORATION"
        nikon.model = "NIKON D5300"
        nikon.makerNote = SyntheticLensNotes.nikon(minFocal: 180, maxFocal: 1400, wide: 35, tele: 56)
        XCTAssertEqual(try names(nikon), ["18-140mm f/3.5-5.6"])
        nikon.makerNote = SyntheticLensNotes.nikon(minFocal: 170, maxFocal: 550, wide: 28, tele: 28)
        XCTAssertEqual(try names(nikon), ["17-55mm f/2.8"], "one aperture for the whole range")
        nikon.lensModel = "NIKKOR Z 28mm f/2.8 (SE)"
        XCTAssertEqual(try names(nikon), ["NIKKOR Z 28mm f/2.8 (SE)"], "a real name comes first")

        var exif = SyntheticDNG()
        exif.lensSpecification = [350, 350, 20, 20]
        XCTAssertEqual(try names(exif), ["35mm f/2"])
        exif.lensSpecification = [69, 176, 18, 40]
        XCTAssertEqual(try names(exif), ["6.9-17.6mm f/1.8-4"])
        exif.lensSpecification = [240, 1050, 0, 0]
        XCTAssertNil(try LibRawPhotoDecoder().identify(write(exif)).lens, "no aperture: not enough to go by")
        exif.lensSpecification = [1050, 240, 40, 40]
        XCTAssertNil(try LibRawPhotoDecoder().identify(write(exif)).lens, "not a range")
    }

    /// Older Panasonics name the lens only in their preview's maker note (#74).
    func testPanasonicLensComesFromThePreview() throws {
        func lens(_ type: String) throws -> String? {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).RW2")
            try SyntheticLensNotes.rw2(model: "DMC-GM1S", lensType: type).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }
            let id = try LibRawPhotoDecoder().identify(url)
            XCTAssertEqual(id.model, "DMC-GM1S")
            return id.lens
        }
        XCTAssertEqual(try lens("LUMIX G VARIO 12-32/F3.5-5.6  "), "LUMIX G VARIO 12-32/F3.5-5.6")
        XCTAssertNil(try lens("N/A"), "a camera with a fixed lens")
    }

    /// The route reads metadata with the decoder it would develop with, and import's
    /// record of the photo is built from it.
    func testImportReadsTheRawThroughLibRaw() throws {
        var dng = SyntheticDNG()
        dng.dateTimeOriginal = "2024:09:01 08:00:00"
        dng.exposureBias = (-1, 3)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)-IMG_0001.DNG")
        try dng.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let (info, identity) = try PhotoInfo.read(url, with: .libRawOnly)
        XCTAssertEqual(identity?.decoder, .libRaw)
        XCTAssertEqual(info.maker, "Lightmill")
        XCTAssertEqual(info.model, "Test Camera")
        XCTAssertEqual(info.width, 128)
        XCTAssertEqual(try XCTUnwrap(info.exposureBias), -1.0 / 3, accuracy: 1e-6)
        XCTAssertEqual(info.captureTime, PhotoIdentity.captureTime(exif: "2024:09:01 08:00:00"))
        XCTAssertTrue(info.isRaw)
    }
}
