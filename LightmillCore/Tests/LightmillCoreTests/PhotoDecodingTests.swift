import Foundation
import XCTest
@testable import LightmillCore

/// The one route every photo is decoded by (`PhotoDecoding`), with stand-in decoders: which
/// decoder a file goes to, and that its output comes back as that decoder made it.
final class PhotoDecodingTests: XCTestCase {
    struct Unreadable: Error, LocalizedError {
        let what: String
        var errorDescription: String? { what }
    }

    /// Returns a 2×2 photo whose context says which decoder made it, or throws.
    struct Fake: PhotoDecoder {
        let kind: DecoderKind
        var fails = false
        var exposureBias: Float = 0
        var orientation: Int32 = 0

        func identify(_ url: URL) throws -> PhotoIdentity {
            if fails { throw Unreadable(what: "\(kind.rawValue) can't") }
            return PhotoIdentity(fullWidth: 2, fullHeight: 2)
        }

        func decode(_ url: URL, _ request: DecodeRequest) throws -> DecodedPhoto {
            if fails { throw Unreadable(what: "\(kind.rawValue) can't") }
            var context = RenderContext(exposureBias: exposureBias, fileOrientation: orientation)
            context.sceneReferred = kind != .imageIO
            return DecodedPhoto(image: ImageBuffer(width: 2, height: 2), context: context, fullWidth: 4, fullHeight: 4)
        }
    }

    func file(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)-\(name)")
        try Data([0]).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testARawGoesToTheFirstRawDecoder() throws {
        let decoders = PhotoDecoders(raw: [Fake(kind: .libRaw), Fake(kind: .coreImage)], image: [Fake(kind: .imageIO)])
        XCTAssertEqual(try PhotoDecoding.decode(file("IMG_0001.CR3"), with: decoders).decoder, .libRaw)
        XCTAssertEqual(try PhotoDecoding.decode(file("IMG_0001.dng"), with: decoders).decoder, .libRaw)
    }

    func testTheNextRawDecoderOnlyWhenTheFirstCantReadIt() throws {
        let decoders = PhotoDecoders(raw: [Fake(kind: .libRaw, fails: true), Fake(kind: .coreImage)], image: [])
        XCTAssertEqual(try PhotoDecoding.decode(file("IMG_0001.CR3"), with: decoders).decoder, .coreImage)
    }

    func testOtherPhotosGoToTheImageDecoders() throws {
        let decoders = PhotoDecoders(raw: [Fake(kind: .libRaw)], image: [Fake(kind: .imageIO)])
        for name in ["IMG_0001.HEIC", "photo.jpg", "scan.tiff", "noextension"] {
            XCTAssertEqual(try PhotoDecoding.decode(file(name), with: decoders).decoder, .imageIO, name)
        }
    }

    /// Nothing is filled in from another decoder: the output is the chosen decoder's own,
    /// even when another decoder would have said something different.
    func testTheChosenDecodersOutputIsReturnedAsItIs() throws {
        let decoders = PhotoDecoders(raw: [Fake(kind: .libRaw, exposureBias: -0.5, orientation: 6),
                                           Fake(kind: .coreImage, exposureBias: 1, orientation: 3)],
                                     image: [Fake(kind: .imageIO, exposureBias: 2, orientation: 5)])
        let photo = try PhotoDecoding.decode(file("IMG_0001.ARW"), DecodeRequest(maxEdge: 100), with: decoders)
        XCTAssertEqual(photo.context.exposureBias, -0.5)
        XCTAssertEqual(photo.context.fileOrientation, 6)
        XCTAssertEqual(photo.fullWidth, 4)
        XCTAssertTrue(photo.context.sceneReferred)
    }

    /// When nothing reads the file, people see the last decoder's error (the most general:
    /// Apple's, on a Mac), and tools every decoder's.
    func testWhenNoDecoderCanReadIt() throws {
        let decoders = PhotoDecoders(raw: [Fake(kind: .libRaw, fails: true), Fake(kind: .coreImage, fails: true)], image: [])
        XCTAssertThrowsError(try PhotoDecoding.decode(file("IMG_0001.CR3"), with: decoders)) { error in
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "Core Image can't")
            XCTAssertEqual(String(describing: error), "LibRaw: LibRaw can't; Core Image: Core Image can't")
        }
    }

    /// Linux has no decoder for photos that aren't raws.
    func testAPhotoWithNoDecoderHereSaysSo() throws {
        XCTAssertThrowsError(try PhotoDecoding.decode(file("photo.jpg"), with: PhotoDecoders(raw: [Fake(kind: .libRaw)], image: []))) { error in
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "Lightmill can't open this kind of file here.")
        }
    }

    func testAMissingFileSaysSo() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("not-here-\(UUID().uuidString).CR3")
        XCTAssertThrowsError(try PhotoDecoding.decode(url, with: PhotoDecoders(raw: [Fake(kind: .libRaw)], image: []))) { error in
            XCTAssertEqual((error as? LocalizedError)?.errorDescription, "\(url.lastPathComponent) isn't where Lightmill last saw it.")
        }
    }
}

/// Import's record of a photo (`PhotoInfo.read`), from the decoder that develops it.
final class PhotoReadingTests: XCTestCase {
    struct Reader: PhotoDecoder {
        let kind: DecoderKind
        var fails = false
        func identify(_ url: URL) throws -> PhotoIdentity {
            if fails { throw PhotoDecodingTests.Unreadable(what: "no") }
            return PhotoIdentity(fullWidth: 30, fullHeight: 20, captureTime: Date(timeIntervalSince1970: 100),
                                 maker: kind.rawValue, model: "M", lens: "L", exposureBias: -1, orientation: 6)
        }
        func decode(_ url: URL, _ request: DecodeRequest) throws -> DecodedPhoto { throw PhotoDecodingTests.Unreadable(what: "no") }
    }

    func file(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)-\(name)")
        try Data("some bytes".utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testTheSameDecoderAsDevelopingWould() throws {
        let decoders = PhotoDecoders(raw: [Reader(kind: .libRaw, fails: true), Reader(kind: .coreImage)], image: [Reader(kind: .imageIO)])
        XCTAssertEqual(try PhotoDecoding.identify(file("a.CR3"), with: decoders).decoder, .coreImage)
        XCTAssertEqual(try PhotoDecoding.identify(file("a.jpg"), with: decoders).decoder, .imageIO)
        let (info, identity) = try PhotoInfo.read(file("a.NEF"), with: decoders)
        XCTAssertEqual(identity?.decoder, .coreImage)
        XCTAssertEqual(info.maker, "Core Image")
        XCTAssertEqual(info.width, 30)
        XCTAssertEqual(info.height, 20)
        XCTAssertEqual(info.exposureBias, -1)
        XCTAssertEqual(info.orientation, 6)
        XCTAssertEqual(info.lens, "L")
        XCTAssertEqual(info.captureTime, Date(timeIntervalSince1970: 100))
    }

    /// A raw nothing reads is still a raw (import refuses it later); anything else isn't
    /// a photo.
    func testUnreadableFiles() throws {
        let none = PhotoDecoders(raw: [Reader(kind: .libRaw, fails: true)], image: [Reader(kind: .imageIO, fails: true)])
        let (info, identity) = try PhotoInfo.read(file("IMG_0001.CR2"), with: none)
        XCTAssertNil(identity)
        XCTAssertTrue(info.isRaw)
        XCTAssertNil(info.maker)
        XCTAssertThrowsError(try PhotoInfo.read(file("notes.txt"), with: none)) { error in
            XCTAssertTrue(error is PhotoInfo.NotAPhoto, "\(error)")
        }
    }

    func testCaptureTimesAsCamerasWriteThem() {
        let expected = Date(timeIntervalSince1970: 1_683_117_920)  // 2023-05-03 12:45:20, wall clock as UTC
        XCTAssertEqual(PhotoIdentity.captureTime(exif: "2023:05:03 12:45:20"), expected)
        XCTAssertEqual(PhotoIdentity.captureTime(exif: "2023-05-03T12:45:20"), expected, "Hasselblad's")
        XCTAssertEqual(PhotoIdentity.captureTime(exif: "2023:05:03 12:45:20\u{0}"), expected)
        XCTAssertNil(PhotoIdentity.captureTime(exif: "    :  :     :  :  "))
        XCTAssertNil(PhotoIdentity.captureTime(exif: ""))
    }
}

/// Cameras LibRaw decodes wrong go to Apple's decoder when the survey found it develops
/// them (#71); everything else still goes to LibRaw first.
final class FallbackRoutingTests: XCTestCase {
    /// A LibRaw stand-in that identifies every file as the given camera.
    struct Identifying: PhotoDecoder {
        let kind: DecoderKind
        var camera = RawIdentity(make: "Canon", model: "EOS R6 Mark III", decoder: "crxLoadRaw()", filters: 0x94949494, colors: 3)
        func identify(_ url: URL) throws -> PhotoIdentity { PhotoIdentity(fullWidth: 4, fullHeight: 4, raw: camera) }
        func decode(_ url: URL, _ request: DecodeRequest) throws -> DecodedPhoto {
            DecodedPhoto(image: ImageBuffer(width: 2, height: 2), context: RenderContext(), fullWidth: 4, fullHeight: 4)
        }
    }

    func file() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).CR3")
        try Data([0]).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    let fallback: [CameraSupport.Entry] = [.init("Canon", "EOS R6 Mark III", .worksWithFallback)]
    let cant: [CameraSupport.Entry] = [.init("Canon", "EOS R6 Mark III", .cantDevelop)]

    func testACameraLibRawGetsWrongGoesToTheFallback() throws {
        let decoders = PhotoDecoders(raw: [Identifying(kind: .libRaw), Identifying(kind: .coreImage)], image: [])
        let url = try file()
        XCTAssertEqual(try PhotoDecoding.decode(url, with: decoders, table: fallback).decoder, .coreImage)
        XCTAssertEqual(try PhotoDecoding.identify(url, with: decoders, table: fallback).decoder, .coreImage)
        XCTAssertEqual(try PhotoDecoding.decode(url, with: decoders, table: cant).decoder, .libRaw, "only cameras the survey found the fallback works for")
        XCTAssertEqual(try PhotoDecoding.decode(url, with: decoders, table: []).decoder, .libRaw)
        var other = Identifying(kind: .libRaw)
        other.camera = RawIdentity(make: "Canon", model: "EOS R50", decoder: "crxLoadRaw()", filters: 0x94949494, colors: 3)
        XCTAssertEqual(try PhotoDecoding.decode(url, with: PhotoDecoders(raw: [other, Identifying(kind: .coreImage)], image: []),
                                                table: fallback).decoder, .libRaw)
    }

    /// Without a fallback (Linux), LibRaw is still the decoder: the CLI and the survey see
    /// what LibRaw makes of it.
    func testWithoutAFallbackLibRawStays() throws {
        let decoders = PhotoDecoders(raw: [Identifying(kind: .libRaw)], image: [])
        XCTAssertEqual(try PhotoDecoding.decode(file(), with: decoders, table: fallback).decoder, .libRaw)
    }
}
