import XCTest
@testable import LightmillCore

final class ProxyTests: XCTestCase {
    let meta = ProxyMetadata(fullWidth: 6000, fullHeight: 4000, exposureBias: -0.7, fileOrientation: 6,
                             asShotIlluminant: Chromaticity.planckian(kelvin: 3200))

    func testRoundTripKeepsNegativesZerosAndHighlights() throws {
        var img = ImageBuffer(width: 37, height: 23)
        var values: [Float] = [0, -0.05, -1e-4, 1e-6, 0.001, 0.1845, 1, 7.5, 180]
        for i in 0..<(37 * 23) { values.append(0.1845 * exp2f(Float(i % 140) / 10 - 9) * (i % 7 == 0 ? -0.1 : 1)) }
        for i in 0..<(37 * 23) {
            img.setRGB(i % 37, i / 37, SIMD3(values[i % values.count], values[(i * 7) % values.count], values[(i * 13) % values.count]))
        }
        let back = try ProxyCodec.decode(ProxyCodec.encode(Proxy(image: img, metadata: meta)))
        XCTAssertEqual(back.metadata, meta)
        XCTAssertEqual(back.image.width, 37)
        for i in 0..<img.pixels.count where i % 4 != 3 {
            let a = img.pixels[i], b = back.image.pixels[i]
            // Relative precision above the linear segment, absolute below it.
            let tolerance = max(abs(a) * ProxyCodec.relativePrecision * 2.2, ProxyCodec.absolutePrecision * 1.1)
            XCTAssert(abs(a - b) <= tolerance, "\(a) came back as \(b)")
        }
    }

    func testASmallProxyIsSmall() throws {
        let full = TestScene.make(width: 1536, height: 1024)
        let proxy = Proxy(from: full, metadata: meta)
        XCTAssertEqual(proxy.image.width, 512)
        XCTAssertEqual(proxy.image.height, 341)
        let bytes = try ProxyCodec.encode(proxy).count
        print("proxy: \(proxy.image.width)×\(proxy.image.height), \(bytes / 1024) KB")
        XCTAssertLessThan(bytes, 600 * 1024)
    }

    func testDamageIsDetected() throws {
        var data = try ProxyCodec.encode(Proxy(from: sampleImage(), metadata: meta))
        XCTAssertThrowsError(try ProxyCodec.decode(Data("nope".utf8)))
        var future = data; future[4] = 9
        XCTAssertThrowsError(try ProxyCodec.decode(future))
        data[data.count - 20] ^= 0xFF  // inside the compressed stream (zlib's checksum catches it)
        XCTAssertThrowsError(try ProxyCodec.decode(data))
        XCTAssertThrowsError(try ProxyCodec.decode(Data(data.prefix(40))))
    }

    func testResamplingAveragesLight() {
        let flat = ImageBuffer(width: 1000, height: 700, fill: SIMD4(0.3, 0.2, 0.1, 1))
        let small = flat.resampled(maxEdge: 333)
        XCTAssertEqual(small.width, 333)
        XCTAssertEqual(small.height, 233)
        XCTAssertClose(small.rgb(100, 100), SIMD3(0.3, 0.2, 0.1), tolerance: 1e-5)
        // Total light is preserved (up to edge rounding).
        let img = sampleImage(width: 640, height: 480)
        let mean = { (b: ImageBuffer) -> Double in
            stride(from: 0, to: b.pixels.count, by: 4).reduce(0.0) { $0 + Double(b.pixels[$1]) } / Double(b.pixelCount)
        }
        XCTAssertEqual(mean(img.resampled(maxEdge: 200)), mean(img), accuracy: mean(img) * 0.002)
    }

    func testRenderContextScalesToTheOriginal() {
        let proxy = Proxy(image: ImageBuffer(width: 512, height: 341), metadata: meta)
        let ctx = proxy.renderContext
        XCTAssertEqual(ctx.scale, 512.0 / 6000, accuracy: 1e-6)
        XCTAssertEqual(ctx.exposureBias, -0.7)
        XCTAssertEqual(ctx.fileOrientation, 6)
        XCTAssertNotNil(ctx.asShotIlluminant)
    }

    /// The point of proxies: an edit made on one must look the same on the original.
    /// Renders the full image and shrinks the result, renders the proxy, and compares
    /// them in 8-bit sRGB.
    func testEditsLookTheSameOnTheProxyAndTheOriginal() throws {
        let full = TestScene.make(width: 2048, height: 1366, illuminantKelvin: 3200)
        // The photo's noise as the decoder measures it; the proxy carries it.
        let noise = DenoiseModule.estimate(full)
        let ctxFull = RenderContext(scale: 1, asShotIlluminant: Chromaticity.planckian(kelvin: 3200)).with { $0.noise = noise }
        var h = EditGraph.defaults(isRaw: true)
        var teq = ToneEqualizerModule(); teq.gains = [0.6, 0.8, 1.0, 0.9, 0.5, 0, -0.6, -1.4, -1.8]
        h.update(teq)
        var cb = ColorBalanceRGBModule(); cb.vibrance = 0.2; cb.contrast = 0.1
        cb.highlights = .init(luminance: 0, chroma: 0.06, hue: 60)
        h.update(cb)
        var crop = CropModule(); crop.left = 0.1; crop.right = 0.9; crop.top = 0.05
        h.update(crop)

        var meta = ProxyMetadata(fullWidth: full.width, fullHeight: full.height, asShotIlluminant: Chromaticity.planckian(kelvin: 3200))
        meta.noise = noise
        let proxy = try ProxyCodec.decode(ProxyCodec.encode(Proxy(from: full, metadata: meta)))
        XCTAssertEqual(proxy.metadata.noise, noise, "the noise travels with the proxy")
        let fromProxy = Pipeline.render(proxy.image, graph: h, context: proxy.renderContext).image
        let fromFull = Pipeline.render(full, graph: h, context: ctxFull).image
            .resampled(maxEdge: max(fromProxy.width, fromProxy.height))
        XCTAssertEqual(fromFull.width, fromProxy.width)
        XCTAssertEqual(fromFull.height, fromProxy.height)

        let a = OutputEncoder.rgba8(fromFull), b = OutputEncoder.rgba8(fromProxy)
        var diffs: [Int] = []
        for i in 0..<a.count where i % 4 != 3 { diffs.append(abs(Int(a[i]) - Int(b[i]))) }
        diffs.sort()
        let mean = Double(diffs.reduce(0, +)) / Double(diffs.count)
        let p99 = diffs[diffs.count * 99 / 100]
        print(String(format: "proxy vs original: mean %.2f, p99 %d, max %d (8-bit levels)", mean, p99, diffs.last!))
        // Small differences are expected where edges meet the non-linear tone curve
        // (averaging then curving isn't the same as curving then averaging).
        XCTAssertLessThan(mean, 1.5)
        XCTAssertLessThanOrEqual(p99, 8)
    }

    /// Whether the original is a raw travels with the proxy, so a device editing from the
    /// proxy treats a JPEG as a JPEG. Proxies from before it was recorded read as raws.
    func testProxiesKnowWhetherTheOriginalIsARaw() throws {
        let image = ImageBuffer(width: 8, height: 6)
        for raw in [true, false] {
            let meta = ProxyMetadata(fullWidth: 80, fullHeight: 60, context: RenderContext().with { $0.sceneReferred = raw })
            let decoded = try ProxyCodec.decode(try ProxyCodec.encode(Proxy(from: image, metadata: meta)))
            XCTAssertEqual(decoded.metadata.sceneReferred, raw)
            XCTAssertEqual(decoded.renderContext.sceneReferred, raw)
        }
        let old = try JSONDecoder().decode(ProxyMetadata.self, from: Data(#"{"fullWidth":80,"fullHeight":60,"exposureBias":0,"fileOrientation":0}"#.utf8))
        XCTAssertNil(old.sceneReferred)
        XCTAssertEqual(old.madeWithDecoderRevision, 1, "from before revisions were recorded")
        XCTAssertTrue(Proxy(from: image, metadata: old).renderContext.sceneReferred)
    }

    /// Proxies record the decoder that made them, readable without decoding the pixels,
    /// so a device can find the ones to remake after a decoder change.
    func testProxiesCarryHighlightPreservation() throws {
        var context = RenderContext()
        context.highlightPreservation = 0.5
        let meta = ProxyMetadata(fullWidth: 400, fullHeight: 300, context: context)
        let proxy = try ProxyCodec.decode(ProxyCodec.encode(Proxy(image: ImageBuffer(width: 4, height: 3), metadata: meta)))
        XCTAssertEqual(proxy.renderContext.highlightPreservation, 0.5)
        var withLevels = RenderContext()
        withLevels.rawLevels = RawLevels(percentiles: (0...100).map { -Float($0) / 20 })
        let back = try ProxyCodec.decode(ProxyCodec.encode(Proxy(image: ImageBuffer(width: 4, height: 3),
                                                                   metadata: ProxyMetadata(fullWidth: 4, fullHeight: 3, context: withLevels))))
        XCTAssertEqual(back.renderContext.rawLevels, withLevels.rawLevels)
        XCTAssertEqual(Proxy(image: ImageBuffer(width: 4, height: 3), metadata: ProxyMetadata(fullWidth: 4, fullHeight: 3))
            .renderContext.highlightPreservation, 0, "older proxies: none")
    }

    /// A decoder change remakes only the proxies it would change: those without a lens (#74),
    /// or without a camera (#104).
    func testOnlyProxiesTheDecoderWouldChangeAreOutdated() {
        func outdated(_ revision: Int?, lens: String?, raw: Bool = true) -> Bool {
            var context = RenderContext()
            context.sceneReferred = raw
            context.camera = lens.map { CameraInfo(make: "Testco", model: "One", lens: $0, focalLength: 35, aperture: 8) }
            var meta = ProxyMetadata(fullWidth: 400, fullHeight: 300, context: context)
            meta.decoderRevision = revision
            return meta.isOutdated
        }
        XCTAssertTrue(outdated(nil, lens: "TM20-60mm F4 Zoom"))
        XCTAssertTrue(outdated(6, lens: "TM20-60mm F4 Zoom"))
        XCTAssertFalse(outdated(7, lens: "TM20-60mm F4 Zoom"))
        XCTAssertTrue(outdated(7, lens: ""))
        XCTAssertTrue(outdated(7, lens: nil))
        XCTAssertTrue(outdated(8, lens: nil, raw: false), "a JPEG: only its file says whether it has one gray channel")
        XCTAssertFalse(outdated(9, lens: nil, raw: false))
        XCTAssertFalse(outdated(8, lens: ""), "remade, and still nothing says which lens")
        XCTAssertTrue(outdated(9, lens: nil), "a raw Apple's decoder developed (#104)")
        XCTAssertFalse(outdated(10, lens: nil))
    }

    func testProxiesRecordTheDecoderRevision() throws {
        let image = ImageBuffer(width: 40, height: 30)
        let meta = ProxyMetadata(fullWidth: 400, fullHeight: 300, context: RenderContext())
        XCTAssertEqual(meta.madeWithDecoderRevision, Proxy.decoderRevision)
        let data = try ProxyCodec.encode(Proxy(from: image, metadata: meta))
        XCTAssertEqual(try ProxyCodec.metadata(data), meta)
        XCTAssertEqual(try ProxyCodec.metadata(data), try ProxyCodec.decode(data).metadata)
        XCTAssertThrowsError(try ProxyCodec.metadata(Data("nope".utf8)))
    }

    /// A decoder converts a large photo a band of rows at a time and averages each band
    /// into the output. Every way of cutting the bands must give exactly the whole-image
    /// result, including bands that split an output row's source rows.
    func testBandedResamplingMatchesWholeImage() {
        for (w, h, edge) in [(103, 71, 20), (64, 480, 37), (300, 200, 299), (9, 9, 2)] {
            var img = ImageBuffer(width: w, height: h)
            for i in 0..<(w * h) {
                img.pixels[4 * i] = Float(i % 17) * 0.3 - 1
                img.pixels[4 * i + 1] = Float((i * 7) % 23)
                img.pixels[4 * i + 2] = Float(i % 5) * 1e-3
                img.pixels[4 * i + 3] = 1
            }
            let whole = img.resampled(maxEdge: edge)
            let r = AreaResampler(sourceWidth: w, sourceHeight: h, maxEdge: edge)!
            XCTAssertEqual(r.width, whole.width)
            XCTAssertEqual(r.height, whole.height)
            for rowsPerBand in [1, 2, 3, 7, r.height] {
                var out = [Float](repeating: .nan, count: r.width * r.height * 4)
                var oy = 0
                while oy < r.height {
                    let rows = oy..<min(r.height, oy + rowsPerBand)
                    let src = r.sourceRows(for: rows)
                    // Only the rows the band needs, as a decoder would convert them.
                    let band = Array(img.pixels[(4 * src.lowerBound * w)..<(4 * src.upperBound * w)])
                    band.withUnsafeBufferPointer { b in
                        out.withUnsafeMutableBufferPointer { o in
                            r.resample(rows: rows, band: b.baseAddress!, bandStart: src.lowerBound, into: o.baseAddress!)
                        }
                    }
                    oy = rows.upperBound
                }
                XCTAssertEqual(out, whole.pixels, "\(w)×\(h) → \(edge), \(rowsPerBand) rows per band")
            }
        }
        XCTAssertNil(AreaResampler(sourceWidth: 100, sourceHeight: 50, maxEdge: 100), "already small enough")
    }
}
