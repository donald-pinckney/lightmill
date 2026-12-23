import XCTest
@testable import LightmillCore

/// The editor's full-resolution original, held as half floats.
final class CompactImageTests: XCTestCase {
    func testHalfConversionIsExactWhereItCanBe() {
        for v: Float in [0, 1, -1, 0.5, 2, 0.1845 * 0 + 0.25, 1024, -0.0, 65504] {
            XCTAssertEqual(Half.toFloat(Half.from(v)), v, "\(v)")
        }
        XCTAssertEqual(Half.from(1), 0x3C00)
        XCTAssertEqual(Half.from(-2), 0xC000)
        XCTAssertEqual(Half.from(65504), 0x7BFF)
        XCTAssertEqual(Half.toFloat(Half.from(1e6)), .infinity, "too big for a half")
        XCTAssertTrue(Half.toFloat(Half.from(.nan)).isNaN)
    }

    /// Scene-referred values, highlights and out-of-gamut negatives included, come back
    /// within half precision (2⁻¹¹ relative; absolute for the tiniest).
    func testRoundTripPrecision() {
        var worst: Float = 0
        var v: Float = 1e-7
        while v < 60_000 {
            for x in [v, -v, v * 1.37, v * 1.999] where abs(x) <= 65504 {   // the largest half
                let back = Half.toFloat(Half.from(x))
                let err = abs(back - x) / max(abs(x), 6.1e-5)   // below 2⁻¹⁴, halves are subnormal
                worst = max(worst, err)
            }
            v *= 1.7
        }
        XCTAssertLessThanOrEqual(worst, 1.0 / 2048 + 1e-7)
    }

    /// The software conversion (used on Intel Macs) gives the same bits as the hardware's
    /// for every half, and for floats across the whole range, rounding cases included.
    func testSoftwareMatchesHardware() {
        #if !(os(macOS) && arch(x86_64))
        for bits in 0...UInt16.max {
            let hardware = Float(Float16(bitPattern: bits)), software = Half.softwareToFloat(bits)
            if hardware.isNaN { XCTAssertTrue(software.isNaN); continue }
            XCTAssertEqual(software.bitPattern, hardware.bitPattern, "half \(bits)")
        }
        var mismatches = 0
        var x: UInt32 = 0
        while x < 0xFFFF_FFFF - 4093 {
            let f = Float(bitPattern: x)
            if !f.isNaN && Half.software(f) != Float16(f).bitPattern { mismatches += 1 }
            x &+= 4093   // a prime stride through every exponent and sign
        }
        XCTAssertEqual(mismatches, 0)
        #endif
    }

    /// Rounding is to nearest, ties to even, as in hardware.
    func testRoundsToNearestEven() {
        // Halfway between 1 and the next half (1 + 2⁻¹⁰): ties to even, down to 1.
        XCTAssertEqual(Half.software(1 + 0x1p-11), 0x3C00)
        // Halfway between 1 + 2⁻¹⁰ and 1 + 2·2⁻¹⁰: up to the even one.
        XCTAssertEqual(Half.software(1 + 3 * 0x1p-11), 0x3C02)
        XCTAssertEqual(Half.software(1 + 0x1p-11 + 0x1p-20), 0x3C01, "just above halfway rounds up")
        // Subnormals: the smallest half is 2⁻²⁴.
        XCTAssertEqual(Half.software(0x1p-24), 0x0001)
        XCTAssertEqual(Half.softwareToFloat(0x0001), 0x1p-24)
        XCTAssertEqual(Half.software(0x1p-26), 0, "too small: zero")
    }

    func testCompactImageKeepsThePhoto() {
        var img = ImageBuffer(width: 9, height: 7)
        for y in 0..<7 {
            for x in 0..<9 {
                img.setRGB(x, y, SIMD3(Float(x) * 0.37 - 0.2, Float(y) * 1.9, 0.18 * Float(x + y)))
            }
        }
        let compact = CompactImage(img)
        XCTAssertEqual(compact.byteCount, 9 * 7 * 6)
        let back = compact.expanded()
        for y in 0..<7 {
            for x in 0..<9 {
                let a = img.rgb(x, y), b = back.rgb(x, y)
                for c in 0..<3 { XCTAssertEqual(b[c], a[c], accuracy: max(abs(a[c]), 6.1e-5) / 2048 + 1e-7) }
            }
        }
        // A rectangle comes out the same as cutting it from the whole.
        XCTAssertEqual(compact.cropped(x: 2, y: 3, width: 4, height: 2).pixels, back.cropped(x: 2, y: 3, width: 4, height: 2).pixels)
    }
}

extension RegionRenderTests {
    /// True zoom from the compactly held original looks the same as from floats.
    func testRegionFromCompactSourceMatches() throws {
        let src = Self.source()
        let history = edit(orientation: 6, crop: (0.1, 0.1, 0.9, 0.9))
        let region = NormalizedRect(x: 0.3, y: 0.25, width: 0.4, height: 0.35)
        let layout = try XCTUnwrap(RegionRender.layout(sourceWidth: src.width, sourceHeight: src.height, history: history,
                                                       context: RenderContext(), region: region, scale: 1))
        let fromFloats = RegionRender.prepare(cutOut: RegionRender.cutOut(src, layout), layout: layout, history: history,
                                              context: RenderContext())
        let fromHalves = RegionRender.prepare(cutOut: RegionRender.cutOut(CompactImage(src), layout), layout: layout,
                                              history: history, context: RenderContext())
        let a = Pipeline.render(fromFloats.image, warp: fromFloats.warp, history: fromFloats.history, context: fromFloats.context).image
        let b = Pipeline.render(fromHalves.image, warp: fromHalves.warp, history: fromHalves.history, context: fromHalves.context).image
        XCTAssertEqual(a.width, b.width)
        var worst: Float = 0
        for i in 0..<a.pixels.count where i % 4 != 3 { worst = max(worst, abs(a.pixels[i] - b.pixels[i])) }
        // After tone mapping to the display: far below one 8-bit step (1/255 ≈ 0.004).
        XCTAssertLessThan(worst, 1e-3)
    }
}
