import XCTest
@testable import LightmillCore

final class DenoiseTests: XCTestCase {
    /// A repeatable standard normal sequence (xorshift + Box–Muller).
    struct Gaussian {
        var state: UInt64
        init(seed: UInt64) { state = seed | 1 }
        mutating func uniform() -> Float {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return (Float(state >> 40) + 0.5) / Float(1 << 24)
        }
        mutating func next() -> Float {
            sqrtf(-2 * logf(uniform())) * cosf(2 * .pi * uniform())
        }
    }

    /// A smooth gradient (dark to bright, left to right, gently coloured) with independent
    /// Poisson–Gaussian noise in each of R, G, B: σ² = a·x + b.
    static func noisy(width: Int = 384, height: Int = 256, a: Float = 2e-4, b: Float = 4e-6, seed: UInt64 = 7) -> (clean: ImageBuffer, noisy: ImageBuffer) {
        var g = Gaussian(seed: seed)
        var clean = ImageBuffer(width: width, height: height), noisy = clean
        for y in 0..<height {
            for x in 0..<width {
                let t = Float(x) / Float(width - 1)
                let base = 0.01 + 0.4 * t * t
                let c = SIMD3<Float>(base * 1.1, base, base * (0.8 + 0.2 * Float(y) / Float(height)))
                clean.setRGB(x, y, c)
                let n = SIMD3<Float>(g.next(), g.next(), g.next())
                let sigma = SIMD3<Float>(sqrtf(a * c.x + b), sqrtf(a * c.y + b), sqrtf(a * c.z + b))
                noisy.setRGB(x, y, c + n * sigma)
            }
        }
        return (clean, noisy)
    }

    /// Mean squared difference from `reference` in Y and in the colour channels.
    func error(_ img: ImageBuffer, _ reference: ImageBuffer, margin: Int = 8) -> (luma: Float, chroma: Float) {
        var luma: Double = 0, chroma: Double = 0, n = 0
        for y in margin..<(img.height - margin) {
            for x in margin..<(img.width - margin) {
                let d = img.rgb(x, y) - reference.rgb(x, y)
                let yv = (d.x + d.y + d.z) / 3
                luma += Double(yv * yv)
                chroma += Double((d.x - d.z) * (d.x - d.z) / 4 + ((d.x + d.z) / 2 - d.y) * ((d.x + d.z) / 2 - d.y))
                n += 1
            }
        }
        return (Float(luma / Double(n)), Float(chroma / Double(n)))
    }

    func testSettingsRoundTripThroughDarktablesFormat() throws {
        let m = DenoiseModule()
        let blob = m.darktableBlob()
        XCTAssertEqual(blob.count, 416, "dt_iop_denoiseprofile_params_t v12")
        XCTAssertEqual(try DenoiseModule(darktable: blob, version: 12), m)
        // darktable's defaults read as the middle of both.
        XCTAssertEqual(m.luminance, 0.5); XCTAssertEqual(m.color, 0.5)

        // A shaped curve from darktable survives untouched; one Lightmill changes goes flat.
        var shaped = m
        shaped.darktable.y[DenoiseModule.channelY0] = [0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
        let read = try DenoiseModule(darktable: shaped.darktableBlob(), version: 12)
        XCTAssertEqual(read.luminance, 0.5, accuracy: 1e-6)
        XCTAssertEqual(read.darktable.y[DenoiseModule.channelY0], [0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8])
        XCTAssertEqual(read.unsupportedFeatures, ["denoise's per-frequency curves (averaged)"])
        var changed = read
        changed.luminance = 0.25
        let again = try DenoiseModule(darktable: changed.darktableBlob(), version: 12)
        XCTAssertEqual(again.darktable.y[DenoiseModule.channelY0], Array(repeating: 0.25, count: 7))
        XCTAssertEqual(again.darktable.y[DenoiseModule.channelU0V0], Array(repeating: 0.5, count: 7))

        // Non-local means is shown as Lightmill's wavelets.
        var nlm = m; nlm.darktable.mode = 0
        XCTAssertEqual(try DenoiseModule(darktable: nlm.darktableBlob(), version: 12).unsupportedFeatures.count, 1)
        XCTAssertThrowsError(try DenoiseModule(darktable: blob, version: 11))
    }

    /// The noise measured is the noise put in: at the finest level, Y's variance is the
    /// RGB variance / 3 times the B3 detail filter's gain, 1 − 2·(6/16)² + (70/256)².
    func testMeasuresTheNoiseItWasGiven() {
        let a: Float = 2e-4, b: Float = 4e-6
        let img = Self.noisy(width: 1024, height: 768, a: a, b: b).noisy
        let p = DenoiseModule.estimate(img)
        // In steps, with types spelled out: as one expression, Swift on a slow Linux
        // machine couldn't type-check it in time (CI, 2026-12-10).
        let centre: Float = 36.0 / 256, tap: Float = 70.0 / 256
        let gain: Float = 1 - 2 * centre + tap * tap
        // Y = mean of RGB, whose own mean is ≈ 0.97 × the green channel used for μ here.
        let meanOfChannels: Float = (1.1 + 1 + 0.9) / 3
        for mu: Float in [0.02, 0.1, 0.3] {
            let variance: Float = a * mu * meanOfChannels + b
            let expected: Float = gain * variance / 3
            let got = p.variance(level: 0, channel: 0, mu: mu)
            XCTAssertEqual(got / expected, 1, accuracy: 0.2, "Y at μ = \(mu): \(got) vs \(expected)")
        }
        // Coarser levels hold less of white noise.
        XCTAssertLessThan(p.variance(level: 2, channel: 0, mu: 0.1), p.variance(level: 0, channel: 0, mu: 0.1) / 4)
    }

    func testRemovesNoiseNotTheImage() {
        let (clean, noisy) = Self.noisy()
        let before = error(noisy, clean)
        var img = noisy
        DenoiseModule().process(&img, context: RenderContext())
        // The default (darktable's) is gentle with grain and firm with colour speckle.
        let after = error(img, clean)
        XCTAssertLessThan(after.luma, before.luma, "some luminance noise goes")
        XCTAssertGreaterThan(after.luma, before.luma / 2, "most grain stays")
        XCTAssertLessThan(after.chroma, before.chroma / 3, "colour noise down at least 3×")

        // At full strength, much more goes.
        var strong = noisy
        var m = DenoiseModule(); m.luminance = 1; m.color = 1
        m.process(&strong, context: RenderContext())
        let most = error(strong, clean)
        XCTAssertLessThan(most.luma, before.luma / 3)
        XCTAssertLessThan(most.chroma, before.chroma / 10)

        // Off does nothing.
        var off = noisy
        var none = DenoiseModule(); none.luminance = 0; none.color = 0
        none.process(&off, context: RenderContext())
        XCTAssertEqual(off, noisy)
    }

    /// A hard edge with a little noise keeps its contrast: the garrote leaves coefficients
    /// much bigger than the noise nearly alone.
    func testKeepsEdges() {
        var g = Gaussian(seed: 3)
        var img = ImageBuffer(width: 200, height: 64)
        for y in 0..<64 { for x in 0..<200 {
            let v: Float = x < 100 ? 0.05 : 0.4
            img.setRGB(x, y, SIMD3(repeating: v) + SIMD3(g.next(), g.next(), g.next()) * sqrtf(1e-4 * v + 1e-6))
        } }
        var m = DenoiseModule(); m.luminance = 1; m.color = 1
        m.process(&img, context: RenderContext())
        var left: Float = 0, right: Float = 0
        for y in 8..<56 { left += img.rgb(98, y).y; right += img.rgb(101, y).y }
        XCTAssertLessThan(left / 48, 0.056)
        XCTAssertGreaterThan(right / 48, 0.39)
    }

    /// A region of the photo is measured alike, so zooming in doesn't change the denoising.
    func testRegionMeasuresLikeTheWhole() {
        let img = Self.noisy(width: 1024, height: 768).noisy
        var part = ImageBuffer(width: 400, height: 300)
        for y in 0..<300 { for x in 0..<400 { part.setRGB(x, y, img.rgb(500 + x, 300 + y)) } }
        let whole = DenoiseModule.estimate(img), region = DenoiseModule.estimate(part)
        for level in 0..<3 {
            for ch in 0..<3 {
                let w = whole.variance(level: level, channel: ch, mu: 0.15), r = region.variance(level: level, channel: ch, mu: 0.15)
                XCTAssertEqual(r / w, 1, accuracy: 0.3, "level \(level) channel \(ch)")
            }
        }
    }

    /// As in darktable's order: on the photo as decoded, so nothing that moves its pixels or
    /// changes its light makes it run again.
    func testPipelineRunsItBeforeTheGeometry() {
        var h = EditHistory.sceneReferredDefaults()
        h.update(DenoiseModule())
        var turned = RotatePerspectiveModule()
        turned.rotation = 2
        h.update(turned)
        let plan = Pipeline.plan(h)
        XCTAssertFalse(plan.notes.contains { $0.instance.operation == DenoiseModule.operation })
        XCTAssertEqual(plan.steps.prefix(3).map(\.instance.operation),
                       [DenoiseModule.operation, RotatePerspectiveModule.operation, FlipModule.operation])
        XCTAssertEqual(plan.leading, 1)
        h.setEnabled(false, for: ModuleInstanceID(operation: DenoiseModule.operation))
        XCTAssertEqual(Pipeline.plan(h).leading, 0)
    }

    /// Shrinking a photo averages its noise: the profile measured at full size, carried to
    /// ½ and ¼ size, is what measuring there finds (on noise alone, where measuring small
    /// copies is reliable).
    func testProfileFollowsTheRenderScale() {
        let img = Self.noisy(width: 1600, height: 1200).noisy
        let full = DenoiseModule.estimate(img)
        for factor in [2, 4] {
            let small = img.resampled(maxEdge: 1600 / factor)
            let scale = 1 / Float(factor)
            let measured = DenoiseModule.estimate(small, scale: scale)
            let predicted = full.at(scale: scale)
            XCTAssertEqual(predicted.scale, scale)
            for level in 0..<2 {
                for ch in 0..<3 {
                    let m = measured.variance(level: level, channel: ch, mu: 0.15), p = predicted.variance(level: level, channel: ch, mu: 0.15)
                    XCTAssertEqual(p / m, 1, accuracy: 0.35, "1/\(factor), level \(level), channel \(ch)")
                }
            }
        }
        // In between, in between; bigger renders keep the measurement.
        let between = full.at(scale: 0.7).variance(level: 0, channel: 0, mu: 0.15)
        XCTAssertLessThan(between, full.variance(level: 0, channel: 0, mu: 0.15))
        XCTAssertGreaterThan(between, full.at(scale: 0.5).variance(level: 0, channel: 0, mu: 0.15))
        XCTAssertEqual(full.at(scale: 1), full)
    }

    /// A preview from a small copy denoises like the full-size photo does, given the
    /// photo's own measurement (what the decoder records and proxies carry).
    func testPreviewMatchesTheExport() {
        let (_, noisy) = Self.noisy(width: 1200, height: 800)
        var context = RenderContext()
        context.noise = DenoiseModule.estimate(noisy)
        var m = DenoiseModule(); m.luminance = 0.7; m.color = 0.7
        var full = noisy
        m.process(&full, context: context)
        let small = noisy.resampled(maxEdge: 300)
        var preview = small
        m.process(&preview, context: context.with { $0.scale = 0.25 })
        let shrunk = full.resampled(maxEdge: 300)
        // The preview's noise is already tiny; it should be left about as the full-size
        // result shrinks to, not smoothed further.
        let e = error(preview, shrunk, margin: 4), before = error(small, shrunk, margin: 4)
        XCTAssertLessThan(e.luma, before.luma * 1.5 + 1e-9)
    }

    /// New raws get colour noise reduction, and no luminance smoothing.
    func testNewRawsReduceColourNoiseOnly() throws {
        let d = try XCTUnwrap(EditHistory.sceneReferredDefaults().settings(DenoiseModule.self))
        XCTAssertEqual(d.luminance, 0)
        XCTAssertEqual(d.color, 0.5)
        XCTAssertTrue(EditHistory.sceneReferredDefaults().pipe.contains { $0.operation == DenoiseModule.operation && $0.enabled })
        // Luminance at 0 leaves brightness detail exactly as it was.
        let (_, noisy) = Self.noisy(width: 128, height: 96)
        var img = noisy
        d.process(&img, context: RenderContext())
        var y0: Float = 0, y1: Float = 0
        for y in 0..<96 { for x in 0..<128 { y0 += noisy.rgb(x, y).sum(); y1 += img.rgb(x, y).sum() } }
        XCTAssertEqual(y1 / y0, 1, accuracy: 1e-5)
        XCTAssertEqual(img.rgb(60, 40).sum(), noisy.rgb(60, 40).sum(), accuracy: 1e-5)
    }

    /// A night scene: lit, textured warm windows on a dark, noisy sky. The windows' detail
    /// isn't noise, and must not be measured as it: when coarse levels took it for noise,
    /// colour denoise smeared the lights' colour into red outlines and a yellow cast
    /// (IMG_4056, 2026-12-10). Colour denoise must leave colour at least as accurate as it
    /// found it, near the lights and overall.
    func testBrightTexturedLightsAreNotNoise() {
        let w = 768, h = 512
        var g = Gaussian(seed: 11)
        var clean = ImageBuffer(width: w, height: h), noisy = clean
        let warm = SIMD3<Float>(3, 1.8, 0.6)
        for y in 0..<h {
            for x in 0..<w {
                var c = SIMD3<Float>(0.004, 0.005, 0.009)
                // Six buildings of lit windows: stripes of light and shadow, 6 px apart.
                let bx = x % 128, by = y - 200
                if bx > 24, bx < 104, by > 0, by < 160 {
                    c = warm * (((bx / 6) + (by / 6)) % 2 == 0 ? 1 : 0.35)
                }
                clean.setRGB(x, y, c)
                let n = SIMD3<Float>(g.next(), g.next(), g.next())
                let a: Float = 2e-4, b: Float = 4e-6
                noisy.setRGB(x, y, c + n * SIMD3(sqrtf(a * c.x + b), sqrtf(a * c.y + b), sqrtf(a * c.z + b)))
            }
        }
        let profile = DenoiseModule.estimate(noisy)
        for j in 1..<DenoiseModule.levels {
            for ch in 0..<3 {
                XCTAssertLessThanOrEqual(profile.variance(level: j, channel: ch, mu: 1),
                                         1.25 * profile.variance(level: 0, channel: ch, mu: 1) + 1e-12,
                                         "level \(j) channel \(ch) holds no more noise than the finest")
            }
        }
        var img = noisy
        var m = DenoiseModule(); m.luminance = 0; m.color = 0.5
        m.process(&img, context: RenderContext())
        let before = error(noisy, clean), after = error(img, clean)
        XCTAssertLessThan(after.chroma, before.chroma, "colour closer to the scene than before denoising")
    }

    /// A dim, noisy forest with sunlit leaves: colour denoise must leave the shade's colour
    /// where it was, and the leaves their colour. Smoothing U and V themselves (not over the
    /// brightness) gave the dark shade the leaves' colour at full strength, a strong yellow for
    /// a pixel that dark (Canon R50 at ISO 6400, b* +12; #20): 0.11 of the shade's
    /// brightness here.
    func testShadeKeepsItsColourBesideBrightLeaves() {
        let w = 512, h = 384
        let a: Float = 3e-3, b: Float = 1e-6   // about ISO 6400: the shade's σ near its level
        func noisy(_ c: SIMD3<Float>, _ g: inout Gaussian) -> SIMD3<Float> {
            c + SIMD3(g.next(), g.next(), g.next()) * SIMD3(sqrtf(a * c.x + b), sqrtf(a * c.y + b), sqrtf(a * c.z + b))
        }
        var g = Gaussian(seed: 5)
        let shade = SIMD3<Float>(0.005, 0.0055, 0.005), leaf = SIMD3<Float>(0.5, 0.45, 0.08)
        // 6 px leaves on about a seventh of the picture, scattered.
        func isLeaf(_ x: Int, _ y: Int) -> Bool { ((x / 6 &* 73_856_093) ^ (y / 6 &* 19_349_663)) % 7 == 0 }
        var img = ImageBuffer(width: w, height: h)
        for y in 0..<h { for x in 0..<w { img.setRGB(x, y, noisy(isLeaf(x, y) ? leaf : shade, &g)) } }
        // The photo's noise as the decoder measures it: on the whole raw, where texture
        // like this is a small part.
        var ramp = ImageBuffer(width: w, height: h)
        for y in 0..<h { for x in 0..<w { ramp.setRGB(x, y, noisy(SIMD3(repeating: 0.002 + 0.5 * Float(x) / Float(w)), &g)) } }
        let context = RenderContext().with { $0.noise = DenoiseModule.estimate(ramp) }
        var out = img
        var m = DenoiseModule(); m.luminance = 0; m.color = 0.5
        m.process(&out, context: context)

        func uv(_ c: SIMD3<Float>) -> SIMD2<Float> { SIMD2((c.x - c.z) / 2, (c.x + c.z) / 2 - c.y) }
        func length(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }
        var shadeShift = SIMD2<Float>(), shadeCount = 0, leafChroma: Float = 0, leafCount = 0
        for y in 8..<(h - 8) {
            for x in 8..<(w - 8) {
                if isLeaf(x, y) {
                    leafChroma += length(uv(out.rgb(x, y))); leafCount += 1
                } else if !(-2...2).contains(where: { dy in (-2...2).contains { dx in isLeaf(x + dx, y + dy) } }) {
                    shadeShift += uv(out.rgb(x, y)) - uv(shade); shadeCount += 1
                }
            }
        }
        let shift = length(shadeShift / Float(shadeCount)) / (shade.sum() / 3)
        XCTAssertLessThan(shift, 0.03, "the shade's colour moved by \(shift) of its brightness")
        let kept = leafChroma / Float(leafCount) / length(uv(leaf))
        XCTAssertGreaterThan(kept, 0.9, "the leaves kept \(kept) of their colour")
    }

    /// Fine detail well above the noise is denoised against its own brightness, so it doesn't
    /// take its neighbours' colour; near black, against a brightness without the noise.
    func testColourIsRelativeToABrightnessThatIsntNoise() {
        let w = 128, h = 96
        let a: Float = 1e-4, b: Float = 1e-6   // σ 0.001 at black
        var g = Gaussian(seed: 3)
        var ramp = ImageBuffer(width: 384, height: 256)
        for y in 0..<256 { for x in 0..<384 {
            let v = 0.001 + 0.5 * Float(x) / 384
            ramp.setRGB(x, y, SIMD3(repeating: v) + SIMD3(g.next(), g.next(), g.next()) * sqrtf(a * v + b))
        } }
        let noise = DenoiseModule.estimate(ramp).at(scale: 1)
        func brightness(_ scene: (Int, Int) -> SIMD3<Float>) -> (own: [Float], used: [Float]) {
            var img = ImageBuffer(width: w, height: h)
            for y in 0..<h { for x in 0..<w { img.setRGB(x, y, scene(x, y)) } }
            let o = DenoiseModule.opponent(img.pixels)
            return ((0..<(w * h)).map { o[4 * $0] }, DenoiseModule.brightness(o, width: w, height: h, noise: noise))
        }
        let clean = brightness { x, y in SIMD3(repeating: 0.1 + 0.004 * Float((x + y) % 2)) }
        for (own, used) in zip(clean.own, clean.used) { XCTAssertClose(used, own, tolerance: 1e-5) }
        // The sensor's noise around a brightness below its σ.
        let dark = brightness { _, _ in SIMD3(repeating: 0.0005) + SIMD3(g.next(), g.next(), g.next()) * sqrtf(b) }
        func spread(_ v: [Float]) -> Float {
            let mean = v.reduce(0, +) / Float(v.count)
            return (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(v.count)).squareRoot()
        }
        XCTAssertLessThan(dark.own.min()!, 0)
        XCTAssertGreaterThanOrEqual(dark.used.min()!, DenoiseModule.brightnessFloor(noise))
        XCTAssertLessThan(spread(dark.used), 0.6 * spread(dark.own))
    }

    /// A neutral patch about as dark as its own noise stays neutral on average, with noise
    /// as raws have it: from the sensor, then mixed by a camera matrix (so brightness and
    /// colour noise are correlated). Dividing colour by each pixel's own noisy brightness
    /// moved this patch's colour by 0.16 of its brightness (#47), and by 0.21 with the noise
    /// below black kept, as the decoder keeps it. Both kinds: photos decoded by Apple's
    /// decoder, and files whose camera cut it off, still have none below black.
    func testNearBlackStaysNeutral() {
        let w = 384, h = 256
        let a: Float = 3e-3, b: Float = 1e-6
        let camera = Mat3(rows: [[1.7, -0.55, -0.15], [-0.25, 1.55, -0.30], [0.05, -0.45, 1.40]])
        for clipped in [false, true] {
            var g = Gaussian(seed: 9)
            func sensor(_ v: Float) -> SIMD3<Float> {
                let n = SIMD3<Float>(g.next(), g.next(), g.next()) * sqrtf(a * v + b)
                let s = SIMD3(repeating: v) + n
                return camera * (clipped ? pointwiseMax(s, .zero) : s)
            }
            var img = ImageBuffer(width: w, height: h), ramp = img
            for y in 0..<h { for x in 0..<w {
                img.setRGB(x, y, sensor(0.01))
                ramp.setRGB(x, y, sensor(0.001 + 0.5 * Float(x) / Float(w)))
            } }
            var out = img
            var m = DenoiseModule(); m.luminance = 0; m.color = 0.5
            m.process(&out, context: RenderContext().with { $0.noise = DenoiseModule.estimate(ramp) })
            var before = SIMD3<Float>(), after = SIMD3<Float>()
            var noiseBefore: Float = 0, noiseAfter: Float = 0   // R − B of a neutral patch
            for y in 16..<(h - 16) { for x in 16..<(w - 16) {
                let i = img.rgb(x, y), o = out.rgb(x, y)
                before += i; after += o
                noiseBefore += (i.x - i.z) * (i.x - i.z); noiseAfter += (o.x - o.z) * (o.x - o.z)
            } }
            // No colour speckle left against the dark, either.
            XCTAssertLessThan((noiseAfter / noiseBefore).squareRoot(), 0.25, "colour noise left")
            let d = (after - before) / before.sum() * 3   // as a share of the brightness
            let tint = ((d.x - d.z) * (d.x - d.z) / 4 + ((d.x + d.z) / 2 - d.y) * ((d.x + d.z) / 2 - d.y)).squareRoot()
            XCTAssertLessThan(tint, 0.08, "near-black tinted by \(tint) of its brightness, noise below black \(clipped ? "cut off" : "kept")")
        }
    }
}
