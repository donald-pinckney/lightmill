import Foundation
import XCTest
@testable import LightmillCore

func XCTAssertClose(_ a: Float, _ b: Float, tolerance: Float = 1e-4, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssert(abs(a - b) <= tolerance, "\(a) ≠ \(b) (±\(tolerance)) \(message)", file: file, line: line)
}

func XCTAssertClose(_ a: SIMD3<Float>, _ b: SIMD3<Float>, tolerance: Float = 1e-4, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    let diff = a - b
    let d = max(abs(diff.x), abs(diff.y), abs(diff.z))
    XCTAssert(d <= tolerance, "\(a) ≠ \(b) (max diff \(d), ±\(tolerance)) \(message)", file: file, line: line)
}

/// A temporary directory removed when the test ends.
func temporaryDirectory(_ test: XCTestCase) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    test.addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
}

/// A small image with varied content: gradients, saturated colours, very dark and very
/// bright pixels. Deterministic.
func sampleImage(width: Int = 64, height: Int = 48) -> ImageBuffer {
    var img = ImageBuffer(width: width, height: height)
    for y in 0..<height {
        for x in 0..<width {
            let fx = Float(x) / Float(width - 1), fy = Float(y) / Float(height - 1)
            let ev = fx * 14 - 9  // −9 … +5 EV around middle grey
            let base = 0.1845 * exp2f(ev)
            let hue = fy * 6.283
            let tint = SIMD3<Float>(1 + 0.6 * cosf(hue), 1 + 0.6 * cosf(hue - 2.09), 1 + 0.6 * cosf(hue + 2.09))
            img.setRGB(x, y, tint * base)
        }
    }
    return img
}
