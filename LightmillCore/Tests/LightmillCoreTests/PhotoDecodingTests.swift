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
