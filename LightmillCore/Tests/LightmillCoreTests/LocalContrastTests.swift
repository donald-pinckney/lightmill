import XCTest
@testable import LightmillCore

final class LocalContrastTests: XCTestCase {
    /// Display-referred grey (after tone mapping, where local contrast sits) with fine
    /// texture of amplitude `texture` (in L*/100) and, optionally, a strong edge down the
    /// middle.
    func photo(width: Int = 256, height: Int = 160, texture: Float = 0.02, edge: Bool = false) -> ImageBuffer {
        var img = ImageBuffer(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                var l: Float = edge && x >= width / 2 ? 0.8 : (edge ? 0.25 : 0.5)
                l += texture * sinf(Float(x) * 1.3) * sinf(Float(y) * 1.1)
                img.setRGB(x, y, SIMD3(repeating: LocalContrastModule.luminance(l)) * SIMD3(1.1, 1.0, 0.85))
            }
        }
        return img
    }

    func lightness(_ img: ImageBuffer, _ x: Int, _ y: Int) -> Float {
        LocalContrastModule.lightness((img.rgb(x, y) * RGBSpace.rec2020.luminance).sum())
    }

    func spread(_ img: ImageBuffer, _ xs: Range<Int>, _ ys: Range<Int>) -> Float {
        var values: [Float] = []
        for y in ys { for x in xs { values.append(lightness(img, x, y)) } }
        let mean = values.reduce(0, +) / Float(values.count)
        return sqrtf(values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count))
    }

    func testBlobRoundTripAndNotes() throws {
        var m = LocalContrastModule()
        m.detail = 0.31
        XCTAssertEqual(try LocalContrastModule(darktable: m.darktableBlob(), version: 3), m)
        XCTAssertEqual(m.darktableBlob().count, 20, "darktable's bilat v3 is 20 bytes")
        XCTAssertEqual(m.unsupportedFeatures, [])
        m.mode = 0; m.shadows = 1
        XCTAssertEqual(m.unsupportedFeatures.count, 2)
    }

    /// The filter is shared, and a change to it for another tool mustn't change this one.
    func testItsPicturesStayTheSame() {
        var m = LocalContrastModule()
        m.detail = 0.6
        var img = photo(texture: 0.05, edge: true)
        m.process(&img, context: RenderContext())
        let want: [(x: Int, y: Int, green: Float)] = [
            (3, 5, 0.058477774), (60, 80, 0.04478548), (126, 40, 0.04277891), (127, 90, 0.024630291),
            (128, 91, 0.57443315), (131, 17, 0.5614685), (200, 100, 0.5627086), (255, 159, 0.70223135),
        ]
        for (x, y, green) in want { XCTAssertEqual(img.rgb(x, y).y, green, accuracy: 1e-5, "\(x), \(y)") }
    }

    func testNoDetailChangesNothing() {
        var m = LocalContrastModule()
        m.detail = 0
        var img = photo()
        let before = img
        m.process(&img, context: RenderContext())
        XCTAssertEqual(img, before)
    }

    func testFlatAreasStayPut() {
        var img = ImageBuffer(width: 64, height: 48, fill: SIMD4(0.3, 0.25, 0.2, 1))
        LocalContrastModule().process(&img, context: RenderContext())
        XCTAssertClose(img.rgb(30, 20), SIMD3(0.3, 0.25, 0.2), tolerance: 1e-4)
    }

    func testTextureIsAmplifiedAndColourKept() {
        var m = LocalContrastModule()
        m.detail = 0.5
        var img = photo()
        let before = spread(img, 40..<200, 30..<130)
        m.process(&img, context: RenderContext())
        let after = spread(img, 40..<200, 30..<130)
        // Small differences get (close to) the full gain: 1 + 1.7 × 0.5.
        XCTAssertEqual(after / before, 1 + LocalContrastModule.detailGain * 0.5, accuracy: 0.25)
        // Hue and saturation kept: the pixel's RGB is only scaled.
        let v = img.rgb(100, 77)
        XCTAssertClose(v / v.y, SIMD3(1.1, 1.0, 0.85), tolerance: 1e-4)
    }

    /// A strong edge isn't exaggerated into halos: away from texture, both sides stay at
    /// their lightness.
    func testNoHalosAtStrongEdges() {
        var img = photo(texture: 0, edge: true)
        var m = LocalContrastModule()
        m.detail = 1
        m.process(&img, context: RenderContext())
        for x in [20, 100, 124, 132, 160, 240] {
            let expected: Float = x >= 128 ? 0.8 : 0.25
            XCTAssertEqual(lightness(img, x, 80), expected, accuracy: 0.02, "x \(x)")
        }
    }

    /// A proxy-sized render looks like the full-size render, downscaled.
    func testProxyAndFullAgree() {
        var m = LocalContrastModule()
        m.detail = 0.5
        var full = photo(width: 1024, height: 640, texture: 0.0, edge: true)
        // Texture at a scale both sizes resolve (8 px at full, 4 at half).
        for y in 0..<full.height {
            for x in 0..<full.width {
                full.setRGB(x, y, full.rgb(x, y) * (1 + 0.1 * sinf(Float(x) * 0.2) * sinf(Float(y) * 0.2)))
            }
        }
        var half = full.resampled(maxEdge: 512)
        m.process(&full, context: RenderContext())
        m.process(&half, context: RenderContext())
        let shrunk = full.resampled(maxEdge: 512)
        var worst: Float = 0
        for y in stride(from: 10, to: 310, by: 7) {
            for x in stride(from: 10, to: 502, by: 7) { worst = max(worst, abs(lightness(shrunk, x, y) - lightness(half, x, y))) }
        }
        XCTAssertLessThan(worst, 0.03, "within 3 L* everywhere")
    }

    func testPyramidCollapseIsExact() {
        var data = [Float](repeating: 0, count: 37 * 23)
        for i in data.indices { data[i] = Float((i * 7919) % 101) / 100 }
        let plane = Plane(width: 37, height: 23, data: data)
        let back = Pyramid.collapse(Pyramid.laplacian(Pyramid.gaussian(plane, levels: 4)))
        for i in data.indices { XCTAssertEqual(back.data[i], data[i], accuracy: 1e-5) }
    }
}
