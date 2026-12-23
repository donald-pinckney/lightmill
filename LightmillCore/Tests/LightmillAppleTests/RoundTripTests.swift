#if canImport(CoreImage) && canImport(ImageIO)
import CoreGraphics
import Foundation
import ImageIO
import LightmillApple
import LightmillCore
import UniformTypeIdentifiers
import XCTest
#if canImport(Metal)
import LightmillGPU
#endif

/// The property every non-raw photo must have: opened in Lightmill and left alone (its
/// default edit), it looks exactly as it does everywhere else. Checked on every path a
/// photo takes to the screen or a file: the CPU render, the GPU render, a downscaled
/// decode (thumbnails and the editor's live preview), a proxy, and each export format.
///
/// The reference is the file as ImageIO decodes it into Display P3 (TestPhotos). A
/// colour cast shows up as a per-channel bias, so that's held to under half a level
/// even where lossy formats allow single pixels to differ more.
final class RoundTripTests: XCTestCase {
    typealias Bytes = TestPhotos.Bytes

    // MARK: The paths under test

    /// Decode, default edit, CPU render, 8-bit Display P3: what an export holds before
    /// it's written, and the reference for everything else.
    static func lightmillCPU(_ url: URL, maxEdge: Int? = nil) throws -> Bytes {
        let decoded = try PhotoDecoding.decode(url, DecodeRequest(maxEdge: maxEdge), with: .apple)
        return cpu(decoded, filename: url.lastPathComponent)
    }

    static func cpu(_ decoded: DecodedPhoto, filename: String) -> Bytes {
        let graph = EditGraph.defaults(isRaw: PhotoInfo.isRaw(filename: filename))
        let image = Pipeline.render(decoded.image, graph: graph, context: decoded.context).image
        return Bytes(width: image.width, height: image.height, rgba: OutputEncoder.rgba8(image, space: .displayP3))
    }

    func assertMatches(_ actual: Bytes, _ reference: Bytes, maximum: Int, meanAbsolute: Double = 0.6,
                       bias: Double = 0.5, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        guard actual.width == reference.width, actual.height == reference.height else {
            XCTFail("\(label): \(actual.width)×\(actual.height), expected \(reference.width)×\(reference.height)",
                    file: file, line: line)
            return
        }
        let d = TestPhotos.difference(actual, reference)
        let ok = d.maximum <= maximum && d.meanAbsolute <= meanAbsolute && abs(d.bias.x) <= bias
            && abs(d.bias.y) <= bias && abs(d.bias.z) <= bias
        XCTAssertTrue(ok, "\(label): \(d) (allowed: max \(maximum), mean \(meanAbsolute), bias \(bias))",
                      file: file, line: line)
    }

    /// Every combination a phone or camera produces: container, bit depth, colour space.
    struct Case: CustomStringConvertible {
        var container: TestPhotos.Container
        var bits: Int
        var p3: Bool
        var space: CFString { p3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB }
        var description: String { "\(container) \(bits)-bit \(p3 ? "Display P3" : "sRGB")" }
        var filename: String {
            let ext: String = switch container { case .jpeg: "jpg"; case .heic: "heic"; case .png: "png"; case .tiff: "tif" }
            return "\(container)-\(bits)-\(p3 ? "p3" : "srgb").\(ext)"
        }
    }

    static let cases: [Case] = [
        Case(container: .heic, bits: 8, p3: true),    // an iPhone photo
        Case(container: .heic, bits: 8, p3: false),
        Case(container: .jpeg, bits: 8, p3: false),   // most cameras
        Case(container: .jpeg, bits: 8, p3: true),
        Case(container: .png, bits: 8, p3: false),
        Case(container: .png, bits: 16, p3: true),
        Case(container: .tiff, bits: 8, p3: true),
        Case(container: .tiff, bits: 16, p3: false),
    ]

    func makeChart(_ c: Case, orientation: Int = 1) throws -> URL {
        let url = TestPhotos.temporaryFile("o\(orientation)-" + c.filename)
        try TestPhotos.write(TestPhotos.chart(), width: 192, height: 128, space: c.space, bits: c.bits,
                             as: c.container, orientation: orientation, to: url)
        return url
    }

    // MARK: Tests

    /// The core property, on the CPU reference pipeline. This is the test that would
    /// have caught HEIC coming out warm (Core Image's raw filter applied to non-raws).
    func testUntouchedPhotoMatchesTheFile() throws {
        for c in Self.cases {
            let url = try makeChart(c)
            // Lossy files are compared with their own decode, so compression isn't
            // counted; a little room is left for two decoders' rounding.
            assertMatches(try Self.lightmillCPU(url), try TestPhotos.reference(url),
                          maximum: c.container.lossy ? 3 : 2, "\(c)")
        }
    }

    /// A JPEG or HEIC with darktable's kind of edit (orientation, no tone mapping) looks
    /// like the file, decoded directly and through a proxy: no tone mapping is added.
    func testDarktableEditsOfJPEGsLookLikeTheFile() throws {
        var darktableEdit = EditHistory()
        darktableEdit.update(FlipModule())
        for c in [Case(container: .heic, bits: 8, p3: true), Case(container: .jpeg, bits: 8, p3: false)] {
            let url = try makeChart(c, orientation: 6)
            let decoded = try PhotoDecoding.decode(url, with: .apple)
            XCTAssertFalse(decoded.context.sceneReferred)
            let rendered = Pipeline.render(decoded.image, graph: EditGraph(darktable: darktableEdit, isRaw: false), context: decoded.context)
            XCTAssertTrue(rendered.notes.isEmpty, "\(rendered.notes)")
            assertMatches(Bytes(width: rendered.image.width, height: rendered.image.height,
                                rgba: OutputEncoder.rgba8(rendered.image, space: .displayP3)),
                          try TestPhotos.reference(url), maximum: 3, "darktable edit of \(c)")
            let meta = ProxyMetadata(fullWidth: decoded.fullWidth, fullHeight: decoded.fullHeight,
                                     context: decoded.context)
            XCTAssertFalse(Proxy(from: decoded.image, metadata: meta).renderContext.sceneReferred, "the proxy knows too")
        }
    }

    func testAMissingFileSaysSo() {
        let url = TestPhotos.temporaryFile("not-here.CR3")
        try? FileManager.default.removeItem(at: url)
        XCTAssertThrowsError(try PhotoDecoding.decode(url, with: .apple)) {
            XCTAssertEqual(($0 as? LocalizedError)?.errorDescription, "not-here.CR3 isn't where Lightmill last saw it.")
        }
    }

    /// Orientation is applied once, the right way: all eight EXIF orientations.
    func testEveryOrientation() throws {
        for c in [Case(container: .tiff, bits: 8, p3: false),
                  Case(container: .jpeg, bits: 8, p3: true)] {
            for orientation in 1...8 {
                let url = try makeChart(c, orientation: orientation)
                let props = CGImageSourceCreateWithURL(url as CFURL, nil)
                    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                XCTAssertEqual((props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue, orientation,
                               "the test file must carry the orientation, or this test checks nothing")
                assertMatches(try Self.lightmillCPU(url), try TestPhotos.reference(url),
                              maximum: c.container.lossy ? 3 : 2, "\(c), orientation \(orientation)")
            }
        }
    }

    /// Smaller decodes (the grid's thumbnails, the editor's live preview) keep the colour.
    /// Flat colours, because resampling a chart legitimately changes it.
    func testDownscaledDecodeKeepsTheColour() throws {
        let colours: [SIMD3<Float>] = [[0.5, 0.5, 0.5], [0.87, 0.67, 0.55], [0.36, 0.55, 0.85], [0.9, 0.2, 0.1]]
        for colour in colours {
            for c in [Case(container: .heic, bits: 8, p3: true),
                      Case(container: .jpeg, bits: 8, p3: false)] {
                let url = TestPhotos.temporaryFile("flat-\(colour.x)-\(colour.y)-" + c.filename)
                try TestPhotos.write(TestPhotos.flat(colour), width: 64, height: 48, space: c.space, bits: 8,
                                     as: c.container, to: url)
                let small = try Self.lightmillCPU(url, maxEdge: 16)
                XCTAssertEqual(max(small.width, small.height), 16, "\(c)")
                let expected = TestPhotos.mean(try TestPhotos.reference(url)), got = TestPhotos.mean(small)
                for k in 0..<3 {
                    XCTAssertEqual(got[k], expected[k], accuracy: 1, "\(c) \(colour), channel \(k)")
                }
            }
        }
    }

    /// A proxy (what a device without the original edits and culls from) keeps the colour
    /// through the proxy file format.
    func testProxyKeepsTheColour() throws {
        let c = Case(container: .heic, bits: 8, p3: true)
        let colour: SIMD3<Float> = [0.87, 0.67, 0.55]
        let url = TestPhotos.temporaryFile("proxy-" + c.filename)
        try TestPhotos.write(TestPhotos.flat(colour, width: 640, height: 480), width: 640, height: 480,
                             space: c.space, bits: 8, as: c.container, to: url)
        let decoded = try PhotoDecoding.decode(url, DecodeRequest(maxEdge: Proxy.defaultMaxEdge * 2), with: .apple)
        let meta = ProxyMetadata(fullWidth: decoded.fullWidth, fullHeight: decoded.fullHeight,
                                 context: decoded.context)
        let proxy = try ProxyCodec.decode(try ProxyCodec.encode(Proxy(from: decoded.image, metadata: meta)))
        let rendered = Self.cpu(DecodedPhoto(proxy: proxy), filename: url.lastPathComponent)
        let expected = TestPhotos.mean(try TestPhotos.reference(url)), got = TestPhotos.mean(rendered)
        for k in 0..<3 { XCTAssertEqual(got[k], expected[k], accuracy: 1, "channel \(k)") }
    }

    /// Exports: written, then read back as any app would.
    ///
    /// Lossless formats are compared with the original file directly. A lossy export is
    /// compared with the same encoder given the reference pixels, so compression doesn't
    /// count but anything Lightmill does to the colour on the way does.
    func testExportMatchesTheOriginal() throws {
        let source = try makeChart(Case(container: .png, bits: 16, p3: true))
        let reference = try TestPhotos.reference(source)
        let decoded = try PhotoDecoding.decode(source, with: .apple)
        let image = Pipeline.render(decoded.image, graph: .defaults(isRaw: false), context: decoded.context).image
        for format in PhotoWriter.Format.allCases {
            let ext = format.type.preferredFilenameExtension ?? "img"
            let url = TestPhotos.temporaryFile("export.\(ext)")
            try? FileManager.default.removeItem(at: url)
            try PhotoWriter.write(image, format: format, space: .displayP3, to: url)
            let exported = try TestPhotos.reference(url)
            if format == .png16 {
                assertMatches(exported, reference, maximum: 2, "export \(format.rawValue)")
            } else {
                let control = TestPhotos.temporaryFile("control.\(ext)")
                try? FileManager.default.removeItem(at: control)
                try TestPhotos.write(reference, as: format.type, quality: 0.92, to: control)
                assertMatches(exported, try TestPhotos.reference(control), maximum: 8, "export \(format.rawValue)")
            }
        }
    }

    #if canImport(Metal)
    /// The GPU renders (the editor and the grid) give what the CPU gives.
    func testGPUMatchesTheFile() throws {
        guard let backend = try? MetalBackend() else { throw XCTSkip("no Metal device") }
        let renderer = GPURenderer(backend: backend)
        for c in Self.cases {
            let url = try makeChart(c, orientation: 6)
            let decoded = try PhotoDecoding.decode(url, with: .apple)
            let graph = EditGraph.defaults(isRaw: false)
            let display = try renderer.renderDisplay(decoded.image, graph: graph, context: decoded.context,
                                                     space: .displayP3)
            assertMatches(Bytes(width: display.width, height: display.height, rgba: display.rgba),
                          try TestPhotos.reference(url), maximum: c.container.lossy ? 3 : 2, "GPU display, \(c)")
            let full = try renderer.render(decoded.image, graph: graph, context: decoded.context).image
            assertMatches(Bytes(width: full.width, height: full.height, rgba: OutputEncoder.rgba8(full, space: .displayP3)),
                          try TestPhotos.reference(url), maximum: c.container.lossy ? 3 : 2, "GPU export render, \(c)")
        }
    }
    #endif

    /// Real photos: the same property on files from actual phones and cameras. From
    /// Fixtures/ (see its README), and from the folder in `LIGHTMILL_PHOTO_SAMPLES`, for
    /// photos that shouldn't be committed:
    ///
    ///     LIGHTMILL_PHOTO_SAMPLES=~/photos swift test --filter testRealPhotos
    func testRealPhotos() throws {
        guard let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil) else {
            XCTFail("Fixtures folder missing from the test bundle")
            return
        }
        var folders = [fixtures]
        if let samples = ProcessInfo.processInfo.environment["LIGHTMILL_PHOTO_SAMPLES"] {
            folders.append(URL(fileURLWithPath: (samples as NSString).expandingTildeInPath))
        }
        let files = try folders.flatMap {
            try FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)
        }.filter { ["jpg", "jpeg", "heic", "heif", "png", "tif", "tiff"].contains($0.pathExtension.lowercased()) }
        guard !files.isEmpty else { throw XCTSkip("no photos in Fixtures/ or LIGHTMILL_PHOTO_SAMPLES") }
        for url in files {
            assertMatches(try Self.lightmillCPU(url), try TestPhotos.reference(url), maximum: 4, url.lastPathComponent)
            // Downscaled too (the editor's first view, proxies), band by band in the decoder:
            // compared with ImageIO's full decode averaged in linear light by Lightmill.
            let small = try Self.lightmillCPU(url, maxEdge: 1024)
            let full = try ImageIODecoder().decode(url, DecodeRequest()).image.resampled(maxEdge: 1024)
            let expected = Self.cpu(DecodedPhoto(image: full, context: try PhotoDecoding.decode(url, DecodeRequest(maxEdge: 1024), with: .apple).context,
                                                 fullWidth: 0, fullHeight: 0), filename: url.lastPathComponent)
            assertMatches(small, expected, maximum: 0, meanAbsolute: 0, bias: 0, "\(url.lastPathComponent) at 1024 px")
        }
    }

    /// Decoding a band of rows at a time (so big photos never exist in float all at once)
    /// gives exactly what decoding all of it and then downscaling gives.
    func testBandedDecodeIsExact() throws {
        let w = 300, h = 1100   // several 256-row bands, and bands that split output rows
        var pixels = [SIMD3<Float>](repeating: .zero, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                pixels[y * w + x] = SIMD3(Float(x) / Float(w), Float((x * 7 + y * 3) % 97) / 96, Float(y) / Float(h))
            }
        }
        for c in [Case(container: .png, bits: 16, p3: true), Case(container: .jpeg, bits: 8, p3: false)] {
            let url = TestPhotos.temporaryFile("tall-" + c.filename)
            try TestPhotos.write(pixels, width: w, height: h, space: c.space, bits: c.bits, as: c.container, to: url)
            for edge in [257, 300, 1000] {
                let banded = try ImageIODecoder().decode(url, DecodeRequest(maxEdge: edge)).image
                let whole = try ImageIODecoder().decode(url, DecodeRequest()).image.resampled(maxEdge: edge)
                XCTAssertEqual(banded.width, whole.width)
                XCTAssertEqual(banded.height, whole.height)
                XCTAssertTrue(banded.pixels == whole.pixels, "\(c) at \(edge) px")
            }
        }
    }

    /// Lightmill's own Display P3 profile (embedded in its PNGs) converts colours exactly as
    /// Apple's Display P3 does, through ColorSync, including the shadows where a plain
    /// gamma curve would be wrong.
    func testEmbeddedProfileIsDisplayP3() throws {
        guard let ours = CGColorSpace(iccData: ICCProfile.displayP3 as CFData) else {
            XCTFail("ColorSync refuses Lightmill's profile")
            return
        }
        let apple = CGColorSpace(name: CGColorSpace.displayP3)!
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)!
        var worst: CGFloat = 0
        for r in stride(from: 0.0, through: 1.0, by: 0.125) {
            for g in [0.0, 0.002, 0.01, 0.04, 0.3, 1.0] {
                for b in [0.0, 0.02, 0.5, 1.0] {
                    let components: [CGFloat] = [r, g, b, 1]
                    let a = CGColor(colorSpace: ours, components: components)!.converted(to: linear, intent: .relativeColorimetric, options: nil)!
                    let e = CGColor(colorSpace: apple, components: components)!.converted(to: linear, intent: .relativeColorimetric, options: nil)!
                    for k in 0..<3 { worst = max(worst, abs(a.components![k] - e.components![k])) }
                }
            }
        }
        XCTAssertLessThan(worst, 2e-4, "largest difference in linear Rec.2020")
    }

    /// PNGs from `PNGWriter` (the CLI, 16-bit exports) read back as they were rendered, in
    /// both spaces and depths.
    func testPNGWriterIsReadBackExactly() throws {
        let source = try makeChart(Case(container: .png, bits: 16, p3: true))
        let decoded = try PhotoDecoding.decode(source, with: .apple)
        let image = Pipeline.render(decoded.image, graph: .defaults(isRaw: false), context: decoded.context).image
        for space in OutputEncoder.Space.allCases {
            for sixteen in [false, true] {
                let url = TestPhotos.temporaryFile("pngwriter-\(space)-\(sixteen ? 16 : 8).png")
                try PNGWriter.encode(image, space: space, sixteenBit: sixteen).write(to: url)
                let expected = Bytes(width: image.width, height: image.height, rgba: OutputEncoder.rgba8(image, space: .displayP3))
                // sRGB can't hold every P3 colour on the chart; compare only within its gamut there.
                if space == .displayP3 {
                    assertMatches(try TestPhotos.reference(url), expected, maximum: 1, meanAbsolute: 0.1, bias: 0.1,
                                  "PNGWriter \(space) \(sixteen ? 16 : 8)-bit")
                } else {
                    let srgb = Bytes(width: image.width, height: image.height, rgba: OutputEncoder.rgba8(image, space: .sRGB))
                    let written = try TestPhotos.reference(url, space: CGColorSpace.sRGB)
                    assertMatches(written, srgb, maximum: 1, meanAbsolute: 0.1, bias: 0.1, "PNGWriter \(space) \(sixteen ? 16 : 8)-bit")
                }
            }
        }
    }
}
#endif
