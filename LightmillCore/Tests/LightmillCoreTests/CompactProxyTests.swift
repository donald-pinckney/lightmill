import XCTest
@testable import LightmillCore

/// The version-2 container, with a stand-in for the platform's JPEG/HEIC codec.
final class CompactProxyTests: XCTestCase {
    /// Stores pixels as raw floats, so the container is all that's tested.
    struct FakeImages: ProxyImageCodec {
        func encode(_ image: ImageBuffer, as encoding: ProxyEncoding) throws -> Data {
            var d = Data([encoding.rawValue])
            withUnsafeBytes(of: UInt32(image.width)) { d.append(contentsOf: $0) }
            image.pixels.withUnsafeBytes { d.append(contentsOf: $0) }
            return d
        }
        func decode(_ data: Data, as encoding: ProxyEncoding) throws -> ImageBuffer {
            XCTAssertEqual(data.first, encoding.rawValue)
            let w = Int(data.subdata(in: 1..<5).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
            let px = data.subdata(in: 5..<data.count).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            return ImageBuffer(width: w, height: px.count / 4 / w, pixels: px)
        }
    }

    override func tearDown() { ProxyCodec.images = nil }

    func proxy(sceneReferred: Bool) -> Proxy {
        var meta = ProxyMetadata(fullWidth: 4000, fullHeight: 3000, exposureBias: -0.3, fileOrientation: 5)
        meta.sceneReferred = sceneReferred
        meta.decoderRevision = Proxy.decoderRevision
        var image = ImageBuffer(width: 8, height: 6)
        image.mapRGB { _ in SIMD3(0.2, 0.4, 0.6) }
        return Proxy(image: image, metadata: meta)
    }

    func testRoundTrip() throws {
        ProxyCodec.images = FakeImages()
        let p = proxy(sceneReferred: false)
        for encoding in [ProxyEncoding.jpeg, .heic] {
            let data = try ProxyCodec.encode(p, as: encoding)
            XCTAssertEqual(data[4], 2, "version 2")
            XCTAssertEqual(try ProxyCodec.decode(data), p)
            XCTAssertEqual(try ProxyCodec.metadata(data), p.metadata)
        }
        XCTAssertEqual(Proxy.format(for: .heic), "scpx2-heic")
        XCTAssertEqual(Proxy.format(for: .linear), Proxy.format)
    }

    func testWhichEncoding() {
        XCTAssertEqual(ProxyCodec.encoding(sceneReferred: false, filename: "IMG_1.HEIC"), .linear, "no codec here: linear")
        ProxyCodec.images = FakeImages()
        XCTAssertEqual(ProxyCodec.encoding(sceneReferred: false, filename: "IMG_1.HEIC"), .jpeg, "JPEG: every platform reads it")
        XCTAssertEqual(ProxyCodec.encoding(sceneReferred: false, filename: "IMG_1.JPG"), .jpeg)
        XCTAssertEqual(ProxyCodec.encoding(sceneReferred: false, filename: "scan.tiff"), .jpeg)
        XCTAssertEqual(ProxyCodec.encoding(sceneReferred: true, filename: "IMG_1.CR3"), .linear)
    }

    func testRawsKeepLinearAndMissingCodecsSaySo() throws {
        ProxyCodec.images = FakeImages()
        XCTAssertThrowsError(try ProxyCodec.encode(proxy(sceneReferred: true), as: .jpeg), "a raw's highlights need linear")
        let data = try ProxyCodec.encode(proxy(sceneReferred: false), as: .heic)
        ProxyCodec.images = nil
        XCTAssertThrowsError(try ProxyCodec.decode(data)) { XCTAssertTrue("\($0)".contains("heic"), "\($0)") }
        XCTAssertNoThrow(try ProxyCodec.metadata(data), "metadata needs no codec")
        var damaged = data
        damaged[damaged.count - (data.count - 17 - (try JSONEncoder().encode(proxy(sceneReferred: false).metadata)).count)] = 9
        ProxyCodec.images = FakeImages()
        XCTAssertThrowsError(try ProxyCodec.decode(damaged), "unknown encoding")
    }
}
