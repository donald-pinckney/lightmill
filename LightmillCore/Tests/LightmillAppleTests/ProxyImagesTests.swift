#if canImport(CoreImage) && canImport(ImageIO)
import CoreGraphics
import Foundation
import LightmillApple
import LightmillCore
import XCTest

/// Compact proxies (a JPEG or HEIC inside the .scpx) for photos developed elsewhere: much
/// smaller than linear ones, and an edit made from one looks the same.
final class ProxyImagesTests: XCTestCase {
    typealias Bytes = TestPhotos.Bytes

    override func setUp() { ProxyCodec.images = ImageIOProxyImages() }
    override func tearDown() { ProxyCodec.images = nil }

    /// A photo with detail everywhere (fine stripes, texture, colour), so compression has
    /// something to lose: a fair test of size and fidelity.
    func detailedPhoto(_ container: TestPhotos.Container) throws -> URL {
        let w = 2048, h = 1536
        let chart = TestPhotos.chart(width: 192, height: 128)
        var generator = SystemRandomNumberGenerator()
        var px = [SIMD3<Float>](repeating: .zero, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let base = chart[(y * 128 / h) * 192 + x * 192 / w]
                let stripes = 0.08 * sinf(Float(x) * 0.9 + Float(y) * 0.13)
                let grain = Float.random(in: -0.03...0.03, using: &generator)
                px[y * w + x] = (base + SIMD3(repeating: stripes + grain)).clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1))
            }
        }
        let url = TestPhotos.temporaryFile("detailed.\(container == .heic ? "heic" : "jpg")")
        try TestPhotos.write(px, width: w, height: h, space: CGColorSpace.displayP3, bits: 8, as: container, to: url)
        return url
    }

    func proxies(_ url: URL, as forced: ProxyEncoding? = nil) throws -> (linear: Data, compact: Data, encoding: ProxyEncoding) {
        let decoded = try PhotoDecoding.decode(url, DecodeRequest(maxEdge: Proxy.defaultMaxEdge * 2), with: .apple)
        let meta = ProxyMetadata(fullWidth: decoded.fullWidth, fullHeight: decoded.fullHeight,
                                 context: decoded.context)
        let proxy = Proxy(from: decoded.image, metadata: meta)
        let encoding = forced ?? ProxyCodec.encoding(sceneReferred: decoded.context.sceneReferred, filename: url.lastPathComponent)
        return (try ProxyCodec.encode(proxy), try ProxyCodec.encode(proxy, as: encoding), encoding)
    }

    func rendered(_ data: Data, filename: String) throws -> Bytes {
        RoundTripTests.cpu(DecodedPhoto(proxy: try ProxyCodec.decode(data)), filename: filename)
    }

    func testCompactProxiesAreSmallAndLookTheSame() throws {
        for container in [TestPhotos.Container.heic, .jpeg] {
            let url = try detailedPhoto(container)
            let (linear, compact, encoding) = try proxies(url)
            XCTAssertEqual(encoding, .jpeg)
            XCTAssertLessThan(compact.count * 4, linear.count, "\(container): \(compact.count) against \(linear.count) bytes")
            let a = try rendered(linear, filename: url.lastPathComponent), b = try rendered(compact, filename: url.lastPathComponent)
            let d = TestPhotos.difference(b, a)
            // A harsh image (grain and fine stripes on saturated patches): a couple of
            // levels on average, and no visible cast.
            XCTAssertLessThanOrEqual(d.meanAbsolute, 2.5, "\(container): \(d)")
            for k in 0..<3 { XCTAssertLessThanOrEqual(abs(d.bias[k]), 0.6, "\(container) colour cast: \(d)") }
            XCTAssertEqual(try ProxyCodec.metadata(compact), try ProxyCodec.metadata(linear))
            XCTAssertEqual(try ProxyCodec.decode(compact).metadata.sceneReferred, false)
        }
    }

    /// HEIC proxies (not used today, but the format holds them) work too.
    func testHEICProxies() throws {
        let url = try detailedPhoto(.heic)
        let (linear, compact, _) = try proxies(url, as: .heic)
        let d = TestPhotos.difference(try rendered(compact, filename: url.lastPathComponent), try rendered(linear, filename: url.lastPathComponent))
        XCTAssertLessThanOrEqual(d.meanAbsolute, 2.5, "\(d)")
        XCTAssertLessThan(compact.count * 4, linear.count)
    }

    /// Measures real photos' proxies (not committed):
    ///
    ///     LIGHTMILL_PHOTO_SAMPLES=~/photos swift test --filter testRealPhotoProxySizes
    func testRealPhotoProxySizes() throws {
        guard let samples = ProcessInfo.processInfo.environment["LIGHTMILL_PHOTO_SAMPLES"] else { throw XCTSkip("set LIGHTMILL_PHOTO_SAMPLES") }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: (samples as NSString).expandingTildeInPath),
                                                                includingPropertiesForKeys: nil)
            .filter { ["jpg", "jpeg", "heic"].contains($0.pathExtension.lowercased()) }
        for url in files {
            let (linear, compact, encoding) = try proxies(url)
            let d = TestPhotos.difference(try rendered(compact, filename: url.lastPathComponent), try rendered(linear, filename: url.lastPathComponent))
            print(String(format: "%@: %@ %d KB, linear %d KB; %@", url.lastPathComponent, encoding.name, compact.count / 1024, linear.count / 1024, d.description))
            XCTAssertLessThanOrEqual(d.meanAbsolute, 2, url.lastPathComponent)
            for k in 0..<3 { XCTAssertLessThanOrEqual(abs(d.bias[k]), 0.6, "\(url.lastPathComponent) colour cast") }
        }
    }
}
#endif
