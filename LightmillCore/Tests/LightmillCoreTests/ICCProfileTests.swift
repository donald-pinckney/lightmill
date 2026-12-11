import Foundation
import XCTest
@testable import LightmillCore

/// The Display P3 profile Lightmill embeds in its PNGs: well-formed, and describing Display
/// P3. (LightmillAppleTests also checks ColorSync converts with it exactly as with Apple's.)
final class ICCProfileTests: XCTestCase {
    let profile = ICCProfile.displayP3

    func u32(_ at: Int) -> Int {
        profile[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
    }

    func s15f16(_ at: Int) -> Double { Double(Int32(truncatingIfNeeded: u32(at))) / 65536 }

    func text(_ at: Int, _ n: Int = 4) -> String { String(decoding: profile[at..<(at + n)], as: UTF8.self) }

    /// Tag signature → (offset, size).
    func tags() -> [String: (Int, Int)] {
        var out: [String: (Int, Int)] = [:]
        for i in 0..<u32(128) {
            let entry = 132 + 12 * i
            out[text(entry)] = (u32(entry + 4), u32(entry + 8))
        }
        return out
    }

    func xyz(_ tag: String) -> SIMD3<Double> {
        let (offset, _) = tags()[tag]!
        XCTAssertEqual(text(offset), "XYZ ")
        return SIMD3(s15f16(offset + 8), s15f16(offset + 12), s15f16(offset + 16))
    }

    func testHeaderAndTagTableAreWellFormed() {
        XCTAssertEqual(u32(0), profile.count, "size field")
        XCTAssertEqual(text(36), "acsp")
        XCTAssertEqual(u32(8), 0x0430_0000, "version 4.3")
        XCTAssertEqual(text(12), "mntr")
        XCTAssertEqual(text(16), "RGB ")
        XCTAssertEqual(text(20), "XYZ ")
        let t = tags()
        XCTAssertEqual(Set(t.keys), ["desc", "cprt", "wtpt", "chad", "rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC"])
        for (name, (offset, size)) in t {
            XCTAssertEqual(offset % 4, 0, "\(name) aligned")
            XCTAssertGreaterThanOrEqual(offset, 128 + 4 + 12 * t.count, "\(name) after the table")
            XCTAssertLessThanOrEqual(offset + size, profile.count, "\(name) inside the profile")
        }
        XCTAssertEqual(ICCProfile.displayP3, ICCProfile.make(
            description: "Display P3", red: SIMD2(0.680, 0.320), green: SIMD2(0.265, 0.690),
            blue: SIMD2(0.150, 0.060), white: SIMD2(0.3127, 0.3290)), "the same bytes every time")
    }

    /// The D50-adapted primaries of Display P3 as published (e.g. in Apple's own profile),
    /// and white (RGB 1, 1, 1) landing on the PCS white, as a matrix profile must.
    func testPrimariesAreDisplayP3() {
        let r = xyz("rXYZ"), g = xyz("gXYZ"), b = xyz("bXYZ")
        let expected: [(SIMD3<Double>, SIMD3<Double>)] = [
            (r, SIMD3(0.51512, 0.24120, -0.00105)),
            (g, SIMD3(0.29198, 0.69225, 0.04189)),
            (b, SIMD3(0.15710, 0.06657, 0.78407)),
        ]
        for (got, want) in expected {
            for k in 0..<3 { XCTAssertEqual(got[k], want[k], accuracy: 2e-4) }
        }
        let white = r + g + b
        for k in 0..<3 { XCTAssertEqual(white[k], ICCProfile.pcsWhite[k], accuracy: 3.0 / 65536) }
        XCTAssertEqual(xyz("wtpt"), SIMD3(s15(0.9642), s15(1.0), s15(0.8249)))
    }

    func s15(_ v: Double) -> Double { (v * 65536).rounded() / 65536 }

    /// The curves are sRGB's, as parametric function type 3.
    func testCurvesAreTheSRGBCurve() {
        let t = tags()
        XCTAssertEqual(t["rTRC"]!.0, t["gTRC"]!.0, "shared")
        XCTAssertEqual(t["rTRC"]!.0, t["bTRC"]!.0, "shared")
        let (offset, size) = t["rTRC"]!
        XCTAssertEqual(text(offset), "para")
        XCTAssertEqual(size, 32)
        XCTAssertEqual(u32(offset + 8) >> 16, 3, "function type 3")
        let params = (0..<5).map { s15f16(offset + 12 + 4 * $0) }
        let (g, a, b, c, d) = (params[0], params[1], params[2], params[3], params[4])
        for x in stride(from: 0.0, through: 1.0, by: 1.0 / 64) {
            let y = x >= d ? pow(a * x + b, g) : c * x
            XCTAssertEqual(Float(y), Transfer.srgbDecode(Float(x)), accuracy: 2e-5, "at \(x)")
        }
    }
}
