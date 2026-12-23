#if canImport(CoreImage) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import LightmillApple
import LightmillCore
import LightmillTestSupport
import UniformTypeIdentifiers
import XCTest

/// Every decoder Apple platforms use reads what it reports from the file itself: the same
/// file gives the same exposure compensation, orientation and size from each, and the route
/// gives LibRaw's for a raw LibRaw reads (#65).
final class AppleDecodersTests: XCTestCase {
    func write(_ data: Data, _ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func dng() -> SyntheticDNG {
        var dng = SyntheticDNG()
        dng.width = 1024; dng.height = 768
        dng.orientation = 6
        dng.exposureBias = (-1, 2)
        return dng
    }

    func testEveryRawDecoderReadsTheFileItself() throws {
        let url = try write(dng().data(), "IMG_0001.dng")
        XCTAssertEqual(PhotoDecoders.apple.raw.map(\.kind), [.libRaw, .coreImage])
        for decoder in PhotoDecoders.apple.raw {
            let name = decoder.kind.rawValue
            let photo = try decoder.decode(url, DecodeRequest(maxEdge: 300))
            XCTAssertEqual(photo.context.exposureBias, -0.5, name)
            XCTAssertEqual(photo.context.fileOrientation, FlipModule.orientation(exif: 6), name)
            XCTAssertEqual(photo.fullWidth, 1024, name)
            XCTAssertEqual(photo.fullHeight, 768, name)
            XCTAssertLessThanOrEqual(max(photo.image.width, photo.image.height), 300, name)
            let id = try decoder.identify(url)
            XCTAssertEqual(id.fullWidth, 1024, name)
            XCTAssertEqual(id.fullHeight, 768, name)
        }
    }

    func testTheRouteUsesLibRawForARawItReads() throws {
        let photo = try PhotoDecoding.decode(write(dng().data(), "IMG_0001.dng"), DecodeRequest(maxEdge: 300), with: .apple)
        XCTAssertEqual(photo.decoder, .libRaw)
        XCTAssertEqual(photo.context.exposureBias, -0.5)
    }

    /// Import reads a raw through LibRaw on a Mac too: the exposure compensation is the
    /// file's +2/3 EV, where ImageIO says +1/2 for real raws (#73).
    func testImportReadsARawThroughLibRaw() throws {
        var dng = dng()
        dng.exposureBias = (2, 3)
        dng.dateTimeOriginal = "2025:01:12 15:04:05"
        let url = try write(dng.data(), "IMG_0001.dng")
        let (info, identity) = try PhotoInfo.read(url, with: .apple)
        XCTAssertEqual(identity?.decoder, .libRaw)
        XCTAssertEqual(try XCTUnwrap(info.exposureBias), 2.0 / 3, accuracy: 1e-6)
        XCTAssertEqual(info.orientation, FlipModule.orientation(exif: 6))
        XCTAssertEqual(info.width, 1024)
        XCTAssertEqual(info.captureTime, PhotoIdentity.captureTime(exif: "2025:01:12 15:04:05"))
        XCTAssertEqual(RawSupport.check(url, identity: identity), RawSupport.check(url))
    }

    func testImageIOReadsItsPhotosMetadata() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)-photo.jpg")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(gray: 0.5, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [kCGImagePropertyOrientation: 6,
                                      kCGImagePropertyExifDictionary: [kCGImagePropertyExifExposureBiasValue: -0.5]]
        CGImageDestinationAddImage(dest, try XCTUnwrap(ctx.makeImage()), props as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))

        let photo = try PhotoDecoding.decode(url, with: .apple)
        XCTAssertEqual(photo.decoder, .imageIO)
        XCTAssertEqual(photo.context.exposureBias, -0.5)
        XCTAssertEqual(photo.context.fileOrientation, FlipModule.orientation(exif: 6))
        XCTAssertFalse(photo.context.sceneReferred)
        XCTAssertEqual(try ImageIODecoder().identify(url).fullWidth, 64)
        let (info, identity) = try PhotoInfo.read(url, with: .apple)
        XCTAssertEqual(identity?.decoder, .imageIO)
        XCTAssertEqual(info.exposureBias, -0.5)
        XCTAssertEqual(info.orientation, FlipModule.orientation(exif: 6))
        XCTAssertEqual(info.width, 64)
        XCTAssertFalse(info.isRaw)
        // One channel is still a color photo: White Balance tones it as it always has.
        let gray = try XCTUnwrap(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage())
        let one = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(one, gray, nil)
        XCTAssertTrue(CGImageDestinationFinalize(one))
        XCTAssertFalse(try PhotoDecoding.decode(url, with: .apple).context.isGray)
        // Not a photo at all.
        let text = try write(Data("not a photo".utf8), "notes.txt")
        XCTAssertThrowsError(try PhotoInfo.read(text, with: .apple)) { XCTAssertTrue($0 is PhotoInfo.NotAPhoto, "\($0)") }
    }
}
#endif
