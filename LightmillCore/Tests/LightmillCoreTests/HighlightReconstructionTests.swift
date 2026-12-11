import XCTest
@testable import LightmillCore

final class HighlightReconstructionTests: XCTestCase {
    /// Saturation levels like a real sensor's under camera-reference balance: green
    /// first, then red, blue last.
    let clip = SIMD3<Float>(0.55, 0.42, 1.0)

    /// A warm light ramping from dark to four times brighter than green can record,
    /// across the image; returns the true values and what the sensor recorded.
    func ramp(width: Int = 400, height: Int = 20, colour: SIMD3<Float> = SIMD3(1.25, 1.0, 0.75)) -> (truth: ImageBuffer, recorded: ImageBuffer) {
        var truth = ImageBuffer(width: width, height: height)
        var recorded = truth
        for y in 0..<height {
            for x in 0..<width {
                let level = Float(x) / Float(width - 1) * 1.6
                let v = colour / (colour.sum() / 3) * level
                truth.setRGB(x, y, v)
                recorded.setRGB(x, y, v.replacing(with: clip, where: v .> clip))
            }
        }
        return (truth, recorded)
    }

    func testNothingClippedChangesNothing() {
        var (_, image) = ramp()
        image.mapRGB { $0 * 0.3 }
        let before = image
        let result = HighlightReconstruction.reconstruct(&image, clip: clip)
        XCTAssertEqual(image, before)
        XCTAssertEqual(result.clippedFraction, 0)
    }

    func testClippedChannelsComeBackFromTheOthers() {
        var (truth, image) = ramp()
        let result = HighlightReconstruction.reconstruct(&image, clip: clip)
        XCTAssertGreaterThan(result.clippedFraction, 0.5)
        // The light's colour is measured around the clipped area.
        XCTAssertClose(result.ratio, SIMD3(1.25, 1.0, 0.75), tolerance: 0.02)
        for x in stride(from: 0, to: truth.width, by: 3) {
            let t = truth.rgb(x, 10), v = image.rgb(x, 10)
            if all(t .< clip * HighlightReconstruction.threshold) {
                XCTAssertEqual(v, t, "unclipped pixels untouched (x \(x))")
            } else if any(t .< clip * HighlightReconstruction.threshold) {
                // Something survived: the clipped channels come back to the truth.
                XCTAssertClose(v, t, tolerance: 0.03 * t.max(), "x \(x)")
            } else {
                // All three blown: the light's colour, at least as bright as every channel
                // recorded, never a white tinted by uneven saturation levels.
                XCTAssertClose(v / v.y, SIMD3(1.25, 1.0, 0.75), tolerance: 0.03, "x \(x)")
                XCTAssertTrue(all(v .>= clip * HighlightReconstruction.threshold))
            }
        }
    }

    func testBrightnessNeverFallsAcrossTheClip() {
        var (_, image) = ramp()
        HighlightReconstruction.reconstruct(&image, clip: clip)
        var last: Float = -1
        for x in 0..<image.width {
            let luminance = image.rgb(x, 10).sum()
            XCTAssertGreaterThanOrEqual(luminance, last - 1e-4, "x \(x)")
            last = luminance
        }
    }

    func testProxyAndFullAgreeOnTheLight() {
        var (_, full) = ramp(width: 800, height: 40)
        var (_, half) = ramp(width: 400, height: 20)
        let a = HighlightReconstruction.reconstruct(&full, clip: clip)
        let b = HighlightReconstruction.reconstruct(&half, clip: clip)
        XCTAssertClose(a.ratio, b.ratio, tolerance: 0.01)
        XCTAssertClose(full.rgb(799, 20), half.rgb(399, 10), tolerance: 1e-3)
    }

    func testDilationReachesTheRadius() {
        var mask = [UInt8](repeating: 0, count: 15 * 15)
        mask[7 * 15 + 7] = 1
        let out = HighlightReconstruction.dilate(mask, width: 15, height: 15, radius: 2)
        for y in 0..<15 {
            for x in 0..<15 {
                XCTAssertEqual(out[y * 15 + x], abs(x - 7) <= 2 && abs(y - 7) <= 2 ? 1 : 0, "(\(x), \(y))")
            }
        }
    }
}
