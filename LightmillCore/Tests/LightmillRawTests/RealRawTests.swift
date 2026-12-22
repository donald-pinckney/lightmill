import Foundation
import LightmillCore
import LightmillRaw
import XCTest

/// Decodes every raw in $LIGHTMILL_RAW_SAMPLES (e.g. samples from raw.pixls.us, which are
/// CC0) and checks the results are sane. Plain import: this is also how the apps call
/// LibRawDecoder (through LibRawPhotoDecoder).
final class RealRawTests: XCTestCase {
    func testDecodesRealCameraFiles() throws {
        guard let dir = ProcessInfo.processInfo.environment["LIGHTMILL_RAW_SAMPLES"] else { throw XCTSkip("set LIGHTMILL_RAW_SAMPLES") }
        // Raws only: the samples folder also holds where they came from (SOURCE.txt).
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { PhotoInfo.isRaw(filename: $0.lastPathComponent) }
        XCTAssertFalse(files.isEmpty)
        for file in files {
            let raw = try LibRawDecoder.decode(file: file, halfSize: true)
            let name = "\(file.lastPathComponent) (\(raw.make) \(raw.model))"
            XCTAssertGreaterThan(raw.fullWidth, 1000, name)
            // Half size halves a mosaic; full-color raws (Sony's and Nikon's small raws)
            // have no mosaic to halve, so they decode whole.
            XCTAssert(abs(raw.image.width - (raw.fullWidth + 1) / 2) <= 1 || raw.image.width == raw.fullWidth,
                      "\(name): \(raw.image.width) of \(raw.fullWidth)")
            XCTAssertEqual(raw.context.scale, Float(raw.image.width) / Float(raw.fullWidth), accuracy: 1e-6)
            var sum = SIMD3<Double>(repeating: 0)
            for y in stride(from: 0, to: raw.image.height, by: 7) {
                for x in stride(from: 0, to: raw.image.width, by: 7) {
                    let v = raw.image.rgb(x, y)
                    XCTAssertFalse(v.x.isNaN || v.y.isNaN || v.z.isNaN, name)
                    sum += SIMD3(Double(v.x), Double(v.y), Double(v.z))
                }
            }
            let mean = sum.sum() / 3
            XCTAssertGreaterThan(mean, 0, "\(name) is black")
            if let xy = raw.context.asShotIlluminant {
                // Somewhere between candlelight and shade.
                XCTAssert((0.27...0.52).contains(xy.x) && (0.28...0.45).contains(xy.y), "\(name) as-shot \(xy)")
            }
            let developed = Pipeline.render(raw.image.resampled(maxEdge: 256), history: .sceneReferredDefaults(), context: raw.context)
            XCTAssertTrue(developed.notes.isEmpty, "\(name): \(developed.notes)")
            XCTAssertEqual(try LibRawDecoder.headers(file: file).lens ?? "", raw.context.camera?.lens,
                           "\(name): the library and Lens Correction name the same lens")
            _ = (raw.iso, raw.exposureTime, raw.aperture, raw.focalLength, raw.captureTime, LibRawDecoder.version)
        }
    }
}
