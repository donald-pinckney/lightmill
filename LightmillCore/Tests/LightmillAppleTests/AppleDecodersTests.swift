#if canImport(CoreImage) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import LightmillApple
@testable import LightmillCore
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

    /// Under a greenish or magenta light too, As Shot is the light the camera recorded, and
    /// something gray comes out gray, whichever decoder developed the raw (#104).
    func testAsShotIsTheRecordedLightWithEveryDecoder() throws {
        for (name, light) in [("daylight", RGBSpace.d65), ("tungsten", Chromaticity.planckian(kelvin: 3000)),
                              ("a green light", SIMD2(0.38, 0.42)), ("a magenta light", SIMD2(0.36, 0.32))] {
            // The synthetic camera sees linear sRGB.
            let gray = RGBSpace.sRGB.fromXYZ * Chromaticity.xyToXYZ(light), neutral = SIMD3<Double>(gray / gray.y)
            var dng = dng()
            dng.asShotNeutral = neutral
            dng.scene = { _, _ in neutral * 0.18 }
            let url = try write(dng.data(), "IMG_0001.dng")
            for decoder in PhotoDecoders.apple.raw {
                let photo = try decoder.decode(url, DecodeRequest(maxEdge: 300)), what = "\(name), \(decoder.kind.rawValue)"
                let recorded = try XCTUnwrap(photo.context.asShotIlluminant, what)
                XCTAssertEqual(recorded.x, light.x, accuracy: 0.002, what)
                XCTAssertEqual(recorded.y, light.y, accuracy: 0.002, what)
                var graph = EditGraph(), asShot = ColorCalibrationModule()
                asShot.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
                graph.update(asShot)
                let result = Pipeline.render(photo.image, graph: graph, context: photo.context).image
                let rgb = result.rgb(result.width / 2, result.height / 2)
                XCTAssertEqual(rgb.x / rgb.y, 1, accuracy: 0.002, what)
                XCTAssertEqual(rgb.z / rgb.y, 1, accuracy: 0.002, what)
            }
        }
    }

    /// The decoders hand over the light as it was, down to black, with nothing taken off or
    /// added (#172).
    func testEveryRawDecoderIsLinearDownToBlack() throws {
        let levels: [Float] = [0, 0.001, 0.003, 0.01, 0.03, 0.1, 0.18, 0.5]
        var dng = dng()
        dng.blackLevel = [512]
        dng.scene = { x, _ in SIMD3(repeating: Double(levels[x / 128])) }
        let url = try write(dng.data(), "IMG_0001.dng")
        for decoder in PhotoDecoders.apple.raw {
            let image = try decoder.decode(url, DecodeRequest()).image
            for (i, level) in levels.enumerated() {
                let rgb = image.rgb(image.width * (2 * i + 1) / 16, image.height / 2)
                for c in 0..<3 { XCTAssertEqual(rgb[c], level, accuracy: 0.0005, "\(level), \(decoder.kind.rawValue)") }
            }
        }
    }

    /// The proxies from before #104 and #172 are remade for the raws Apple's decoder developed, and for
    /// no others.
    func testOnlyAppleDecodersProxiesAreRemade() throws {
        let url = try write(dng().data(), "IMG_0001.dng")
        for decoder in PhotoDecoders.apple.raw {
            var proxy = ProxyMetadata(fullWidth: 1024, fullHeight: 768, context: try decoder.decode(url, DecodeRequest(maxEdge: 300)).context)
            XCTAssertFalse(proxy.isOutdated, decoder.kind.rawValue)
            proxy.decoderRevision = 9
            XCTAssertEqual(proxy.isOutdated, decoder.kind == .coreImage, decoder.kind.rawValue)
        }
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
        // Not a photo at all.
        let text = try write(Data("not a photo".utf8), "notes.txt")
        XCTAssertThrowsError(try PhotoInfo.read(text, with: .apple)) { XCTAssertTrue($0 is PhotoInfo.NotAPhoto, "\($0)") }
    }

    /// A file with one gray channel is a gray photo, whatever its format, depth and profile
    /// (#149), with exactly equal channels at any size and in its proxy. White Balance leaves
    /// it alone, from the file to the picture. One saved in color is a color photo, also when
    /// it's black and white.
    func testFilesWithOneChannelAreGray() throws {
        let images = ProxyCodec.images
        ProxyCodec.images = ImageIOProxyImages()
        defer { ProxyCodec.images = images }
        var edit = EditGraph.defaults(isRaw: false)
        let untouched = edit
        edit.update(ColorCalibrationModule.whiteBalance(kelvin: 3000))

        func image(_ space: CGColorSpace, bits: Int = 8, channels: Int = 1, alpha: Bool = false) throws -> CGImage {
            let width = 256, height = 32, samples = channels + (alpha ? 1 : 0)
            var data = Data()
            for _ in 0..<height { for x in 0..<width { for sample in 0..<samples {
                let v = sample == channels ? 255 : UInt8(x)
                data.append(contentsOf: [UInt8](repeating: v, count: bits / 8))
            } } }
            return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * samples,
                                         bytesPerRow: width * samples * bits / 8, space: space,
                                         bitmapInfo: CGBitmapInfo(rawValue: (alpha ? CGImageAlphaInfo.last : .none).rawValue),
                                         provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        }
        func check(_ image: CGImage, _ type: UTType, isGray: Bool, _ label: String) throws {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).\(type.preferredFilenameExtension!)")
            defer { try? FileManager.default.removeItem(at: url) }
            let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil), label)
            CGImageDestinationAddImage(dest, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest), label)
            let photo = try PhotoDecoding.decode(url, with: .apple)
            let proxy = Proxy(from: photo.image, metadata: ProxyMetadata(fullWidth: photo.fullWidth, fullHeight: photo.fullHeight, context: photo.context), maxEdge: 64)
            let photos = [photo, try PhotoDecoding.decode(url, DecodeRequest(maxEdge: 100), with: .apple),
                          DecodedPhoto(proxy: try ProxyCodec.decode(ProxyCodec.encode(proxy, as: .jpeg)))]
            for photo in photos {
                XCTAssertEqual(photo.context.isGray, isGray, label)
                XCTAssertTrue(photo.image.hasEqualChannels, label)
                let now = Pipeline.render(photo.image, graph: edit, context: photo.context).image
                XCTAssertEqual(now == Pipeline.render(photo.image, graph: untouched, context: photo.context).image, isGray, label)
            }
        }
        let spaces = [CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, CGColorSpace(name: CGColorSpace.linearGray)!,
                      CGColorSpace(calibratedGrayWhitePoint: [0.9642, 1, 0.8249], blackPoint: [0, 0, 0], gamma: 1.8)!]
        for (i, space) in spaces.enumerated() {
            for type in [UTType.jpeg, .png, .tiff, .heic] { try check(image(space), type, isGray: true, "\(type) \(i)") }
            for type in [UTType.png, .tiff] { try check(image(space, bits: 16), type, isGray: true, "\(type) \(i), 16 bits") }
        }
        try check(image(spaces[0], alpha: true), .png, isGray: true, "with alpha")
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        for type in [UTType.jpeg, .tiff] { try check(image(sRGB, channels: 3), type, isGray: false, "\(type) in color") }
        let palette = (0...255).flatMap { [UInt8](repeating: UInt8($0), count: 3) }
        try check(image(XCTUnwrap(CGColorSpace(indexedBaseSpace: sRGB, last: 255, colorTable: palette))), .png, isGray: false, "a palette of grays")
    }
}
#endif
