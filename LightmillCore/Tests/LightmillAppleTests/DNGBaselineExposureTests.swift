#if canImport(CoreImage)
import Foundation
import LightmillApple
import LightmillCore
import LightmillTestSupport
import XCTest

/// A DNG stored darker than it's meant to be says so in BaselineExposure; Samsung's Galaxy
/// Ultra DNGs (+3 EV) developed nearly black without it (#16). Both decoders apply it:
/// LibRaw, and Apple's, which takes the DNGs LibRaw can't read.
final class DNGBaselineExposureTests: XCTestCase {
    func brightness(_ dng: SyntheticDNG, apple: Bool) throws -> Float {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).dng")
        try dng.data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let photo = apple
            ? try CoreImageRawDecoder(lensCorrection: false, noiseReduction: false).decode(url, DecodeRequest())
            : try PhotoDecoding.decode(url, with: .apple)
        if !apple { XCTAssertEqual(photo.decoder, .libRaw) }
        let im = photo.image
        var sum: Float = 0
        for y in (im.height / 4)..<(3 * im.height / 4) { for x in (im.width / 4)..<(3 * im.width / 4) { sum += im.rgb(x, y).sum() } }
        return sum
    }

    func testBothDecodersApplyIt() throws {
        var dng = SyntheticDNG()
        dng.width = 1024; dng.height = 768
        dng.scene = { _, _ in SIMD3(repeating: 0.05) }
        for apple in [false, true] {
            let plain = try brightness(dng, apple: apple)
            var brighter = dng
            brighter.baselineExposure = 2
            XCTAssertEqual(try brightness(brighter, apple: apple) / plain, 4, accuracy: 0.1, apple ? "Apple's decoder" : "LibRaw")
        }
    }
}
#endif
