import XCTest
@testable import LightmillCore

/// Behaviour of the CPU reference implementations. These are what the GPU kernels are
/// checked against, so they test meaning, not just "doesn't crash".
final class ModuleTests: XCTestCase {
    func flat(_ v: SIMD3<Float>, _ w: Int = 8, _ h: Int = 8) -> ImageBuffer {
        ImageBuffer(width: w, height: h, fill: SIMD4(v.x, v.y, v.z, 1))
    }

    // MARK: Exposure

    func testExposureIsAPowerOfTwoMultiplier() {
        var m = ExposureModule(); m.exposure = 1
        var img = flat(SIMD3(0.1, 0.2, 0.4))
        m.process(&img, context: RenderContext())
        XCTAssertClose(img.rgb(3, 3), SIMD3(0.2, 0.4, 0.8))
    }

    func testExposureCanUndoCameraCompensation() {
        var m = ExposureModule(); m.compensateExposureBias = true
        var img = flat(SIMD3(repeating: 0.1))
        m.process(&img, context: RenderContext(exposureBias: -1))  // shot at −1 EV
        XCTAssertClose(img.rgb(0, 0), SIMD3(repeating: 0.2))
    }

    /// A Canon shot with Auto Lighting Optimizer on Standard is held back about 0.5 EV;
    /// exposure gives it back when "compensate highlight preservation" is on (darktable's
    /// default for the first instance), not otherwise.
    func testExposureCompensatesHighlightPreservation() {
        var context = RenderContext()
        context.highlightPreservation = 0.5
        var m = ExposureModule()
        var img = flat(SIMD3(repeating: 0.1))
        m.process(&img, context: context)
        XCTAssertClose(img.rgb(0, 0), SIMD3(repeating: 0.1 * powf(2, 0.5)))
        m.compensateHighlightPreservation = false
        img = flat(SIMD3(repeating: 0.1))
        m.process(&img, context: context)
        XCTAssertClose(img.rgb(0, 0), SIMD3(repeating: 0.1))
    }

    func testRawLevels() {
        // Half the values two stops below saturation, half four, each channel against its
        // own saturation level.
        let clip = SIMD3<Float>(0.5, 0.4, 1.0)
        var px: [Float] = []
        for i in 0..<2000 {
            let ev: Float = i % 2 == 0 ? -2 : -4
            px += [clip.x * powf(2, ev), clip.y * powf(2, ev), clip.z * powf(2, ev), 1]
        }
        let levels = RawLevels.measure(px, clip: clip)
        XCTAssertEqual(levels.level(atPercentile: 25), -4, accuracy: 0.02)
        XCTAssertEqual(levels.level(atPercentile: 75), -2, accuracy: 0.02)
        XCTAssertEqual(levels.level(atPercentile: 0), -4, accuracy: 0.02)
        XCTAssertEqual(levels.level(atPercentile: 100), -2, accuracy: 0.02)
        let ramp = RawLevels(percentiles: (0...100).map { Float($0) / 10 })
        XCTAssertEqual(ramp.level(atPercentile: 50.46), 5.046, accuracy: 1e-4, "interpolated")
    }

    /// Automatic (deflicker): the raw's median two and a half stops below saturation goes
    /// to the target level; the manual exposure and the camera's compensation don't apply.
    func testExposureAutomaticMode() {
        var m = ExposureModule()
        m.mode = 1; m.exposure = 0.7; m.compensateExposureBias = true
        m.deflickerPercentile = 50; m.deflickerTargetLevel = -2.5
        var context = RenderContext(exposureBias: 1)
        context.rawLevels = RawLevels(percentiles: [Float](repeating: -5, count: 101))
        XCTAssertEqual(m.effectiveExposure(context), 2.5, accuracy: 1e-5)
        context.highlightPreservation = 0.5
        m.compensateHighlightPreservation = true
        XCTAssertEqual(m.effectiveExposure(context), 3, accuracy: 1e-5)
        // Without the raw's levels (a JPEG): the manual exposure.
        context.rawLevels = nil
        XCTAssertEqual(m.effectiveExposure(context), 0.7 - 1 + 0.5, accuracy: 1e-5)
    }

    func testBlackLevelShiftsZero() {
        var m = ExposureModule(); m.black = 0.01
        var img = flat(SIMD3(repeating: 0.01))
        m.process(&img, context: RenderContext())
        XCTAssertClose(img.rgb(0, 0), .zero)
    }

    // MARK: Sigmoid

    func testSigmoidKeepsMiddleGreyAndIsBoundedAndMonotonic() {
        for contrast: Float in [1, 1.5, 2.5] {
            for skew: Float in [-0.5, 0, 0.5] {
                let c = SigmoidModule.Curve(contrast: contrast, skew: skew, whiteTarget: 100, blackTarget: 0)
                XCTAssertClose(c(0.1845), 0.1845, tolerance: 1e-3, "contrast \(contrast) skew \(skew)")
                var last: Float = -1
                for ev in stride(from: Float(-16), through: 16, by: 0.25) {
                    let y = c(0.1845 * exp2f(ev))
                    // Strictly increasing over a photo's useful range; far above white,
                    // Float precision legitimately saturates at 1.
                    if ev > -10 && ev < 6 { XCTAssertGreaterThan(y, last, "at \(ev) EV") } else { XCTAssertGreaterThanOrEqual(y, last) }
                    XCTAssertLessThanOrEqual(y, 1)
                    last = y
                }
            }
        }
    }

    /// darktable 5.6's own sigmoid, measured: grey ramps rendered by darktable-cli with
    /// only sigmoid on (linear output, EV relative to 18.45% grey). Lightmill's settings must
    /// mean the same, so a darktable edit looks the same: within 1.5 levels in 8-bit sRGB.
    func testSigmoidMatchesDarktable() {
        let measured: [(contrast: Float, skew: Float, white: Float, black: Float, points: [(Float, Float)])] = [
            (contrast: 1.5, skew: 0.0, white: 100, black: 0.0152, points: [(-7.9922, 0.000279857), (-5.001, 0.00169878), (-3.0068, 0.0105428), (-1.5015, 0.0460568), (0.0039, 0.18511), (1.5093, 0.520056), (2.9951, 0.835782), (5.0088, 0.976481)]),
            (contrast: 1.0, skew: -1.0, white: 100, black: 0.0152, points: [(-7.9922, 0.000305329), (-5.001, 0.00264535), (-3.0068, 0.0192536), (-1.5015, 0.0701198), (0.0039, 0.184887), (1.5093, 0.357582), (2.9951, 0.541557), (5.0088, 0.743534)]),
            (contrast: 2.5, skew: 1.0, white: 100, black: 0.0152, points: [(-7.9922, 0.000193805), (-5.001, 0.000626941), (-3.0068, 0.00400907), (-1.5015, 0.0250456), (0.0039, 0.185483), (1.5093, 0.973253), (2.9951, 0.999999), (5.0088, 1)]),
            (contrast: 3.0, skew: 0.5, white: 100, black: 0.0152, points: [(-7.9922, 0.00017674), (-5.001, 0.000415687), (-3.0068, 0.00233698), (-1.5015, 0.0174586), (0.0039, 0.185665), (1.5093, 0.941469), (2.9951, 0.999794), (5.0088, 1)]),
            (contrast: 1.5, skew: 0.0, white: 200, black: 0.0152, points: [(-7.9922, 0.00034175), (-5.001, 0.00231035), (-3.0068, 0.0128109), (-1.5015, 0.0494981), (0.0039, 0.185108), (1.5093, 0.584582), (2.9951, 1.24573), (5.0088, 1.83987)]),
            (contrast: 1.5, skew: 0.0, white: 100, black: 1.0, points: [(-7.9922, 0.010406), (-5.001, 0.0133647), (-3.0068, 0.0250109), (-1.5015, 0.0607568), (0.0039, 0.185036), (1.5093, 0.489725), (2.9951, 0.811659), (5.0088, 0.971819)]),
            (contrast: 1.5, skew: 0.0, white: 100, black: 0.0, points: [(-7.9922, 5.42836e-05), (-5.001, 0.00122734), (-3.0068, 0.00973747), (-1.5015, 0.0451298), (0.0039, 0.185114), (1.5093, 0.521957), (2.9951, 0.837188), (5.0088, 0.976741)]),
            (contrast: 2.5, skew: -0.5, white: 100, black: 0.0152, points: [(-7.9922, 0.000170987), (-5.001, 0.00035367), (-3.0068, 0.0019967), (-1.5015, 0.0187424), (0.0039, 0.185408), (1.5093, 0.649611), (2.9951, 0.919917), (5.0088, 0.992148)]),
        ]
        func srgb8(_ v: Float) -> Float { Transfer.srgbEncode(min(max(v, 0), 1)) * 255 }
        for t in measured {
            let c = SigmoidModule.Curve(contrast: t.contrast, skew: t.skew, whiteTarget: t.white, blackTarget: t.black)
            for (ev, expected) in t.points {
                let y = c(0.1845 * exp2f(ev))
                let label = "contrast \(t.contrast) skew \(t.skew) white \(t.white) black \(t.black) at \(ev) EV: \(y) vs darktable \(expected)"
                if expected > 1 {
                    // Above SDR white (a raised white target): within 1.5%. How darktable
                    // moves the exponent with the white target is only approximated (~1%).
                    XCTAssertLessThanOrEqual(abs(y / expected - 1), 0.015, label)
                } else {
                    XCTAssertLessThanOrEqual(abs(srgb8(y) - srgb8(expected)), 1.5, label)
                }
            }
        }
    }

    func testSigmoidStartsAtBlackAndKeepsGrey() {
        for black: Float in [0, 0.0152, 1] {
            let c = SigmoidModule.Curve(contrast: 1.5, skew: 0, whiteTarget: 100, blackTarget: black)
            XCTAssertClose(c(0), black / 100, tolerance: 1e-6)
            XCTAssertClose(c(0.1845), 0.1845, tolerance: 1e-5)
        }
        // Extreme settings stay finite and ordered.
        let steep = SigmoidModule.Curve(contrast: 10, skew: 1, whiteTarget: 100, blackTarget: 0.0152)
        XCTAssertTrue(steep(0).isFinite && steep(1e6).isFinite)
        XCTAssertLessThan(steep(0.1), steep(0.3))
    }

    /// The primaries section against darktable 5.6: colour patches (linear Rec.709 in,
    /// linear Rec.709 out) rendered by darktable-cli with only sigmoid on. Reports the
    /// largest difference per case in 8-bit sRGB levels, so the limits below are visible.
    func testSigmoidPrimariesMatchDarktable() {
        typealias Patch = (input: SIMD3<Float>, darktable: SIMD3<Float>)
        func module(_ insets: [Float], _ rotationsDegrees: [Float], purity: Float, skew: Float) -> SigmoidModule {
            var m = SigmoidModule()
            m.contrast = 1.5; m.skew = skew; m.huePreservation = 0; m.purity = purity
            m.colorProcessing = SigmoidModule.ColorProcessing.perChannel.rawValue
            m.basePrimaries = SigmoidModule.BasePrimaries.rec2020.rawValue
            m.redInset = insets[0]; m.greenInset = insets[1]; m.blueInset = insets[2]
            m.redRotation = rotationsDegrees[0] * .pi / 180; m.greenRotation = rotationsDegrees[1] * .pi / 180
            m.blueRotation = rotationsDegrees[2] * .pi / 180
            return m
        }
        let cases: [(name: String, module: SigmoidModule, limit: Float, patches: [Patch])] = [
            // Rotation is only approximately darktable's: up to ~10 levels on the brightest
            // saturated patches (ΔE ≤ 4.6), ΔE 0.5 on average over all 120 patches.
            ("smooth", .smooth, 10.5, [
                (SIMD3(0, 0, 1.2777), SIMD3(0.0591996, 0.0853422, 0.800082)),
                (SIMD3(0.161593, 0.0646371, 0.161593), SIMD3(0.149973, 0.0494594, 0.15121)),
                (SIMD3(0.0829484, 0.331793, 0.0829484), SIMD3(0.0782153, 0.332213, 0.0741182)),
                (SIMD3(0.449178, 0.898357, 0), SIMD3(0.472, 0.680087, 0.0494503)),
                (SIMD3(0.294893, 0.88468, 0.589787), SIMD3(0.404818, 0.667503, 0.545846)),
                (SIMD3(0, 2.77836, 1.38918), SIMD3(0.616544, 0.911131, 0.795059)),
            ]),
            ("red attenuated 0.3", module([0.3, 0, 0], [0, 0, 0], purity: 0, skew: 0), 1.5, [
                (SIMD3(0.433913, 0, 0), SIMD3(0.452047, 0.0113855, 0.0171007)),
                (SIMD3(0.135962, 0.0679808, 0.203943), SIMD3(0.12107, 0.054767, 0.194147)),
                (SIMD3(0.272737, 0.272737, 0.109095), SIMD3(0.288201, 0.287717, 0.117407)),
                (SIMD3(0.79543, 0.79543, 0), SIMD3(0.683834, 0.669094, 0.108147)),
                (SIMD3(0.294893, 0.88468, 0.589787), SIMD3(0.400337, 0.691339, 0.558629)),
                (SIMD3(0, 2.65098, 2.65098), SIMD3(0.623235, 0.928886, 0.918155)),
            ]),
            ("all attenuated 0.2, purity 50%", module([0.2, 0.2, 0.2], [0, 0, 0], purity: 0.5, skew: 0), 1.5, [
                (SIMD3(0, 0, 1.2777), SIMD3(0.0676202, 0.0399574, 0.874319)),
                (SIMD3(0.0758261, 0.0758261, 0.303304), SIMD3(0.0641703, 0.0649913, 0.305864)),
                (SIMD3(0.272737, 0.272737, 0.109095), SIMD3(0.282659, 0.282241, 0.108016)),
                (SIMD3(0.522751, 0.17425, 0.348501), SIMD3(0.527714, 0.195273, 0.367392)),
                (SIMD3(0.558456, 0.837684, 0.279228), SIMD3(0.559613, 0.681228, 0.356077)),
                (SIMD3(1.27047, 2.54094, 0), SIMD3(0.857907, 0.933735, 0.401197)),
            ]),
        ]
        let into = RGBSpace.sRGB.to(.rec2020), outOf = RGBSpace.rec2020.to(.sRGB)
        func srgb8(_ v: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(Transfer.srgbEncode(min(max(v.x, 0), 1)), Transfer.srgbEncode(min(max(v.y, 0), 1)),
                  Transfer.srgbEncode(min(max(v.z, 0), 1))) * 255
        }
        for c in cases {
            var worst: Float = 0
            for p in c.patches {
                var img = flat(into * p.input)
                c.module.process(&img, context: RenderContext())
                let out = outOf * img.rgb(0, 0)
                let d = srgb8(out) - srgb8(p.darktable)
                worst = max(worst, abs(d.x), abs(d.y), abs(d.z))
            }
            XCTAssertLessThanOrEqual(worst, c.limit, "\(c.name): largest difference \(worst) levels")
            print("sigmoid primaries, \(c.name): largest difference from darktable \(worst) levels (8-bit sRGB)")
        }
        // Without primaries, the old path is untouched.
        XCTAssertNil(SigmoidModule().primaries)
    }

    func testSigmoidPerChannelPreservesHueOfSaturatedColours() {
        var m = SigmoidModule(); m.huePreservation = 100
        let orange = SIMD3<Float>(4, 1.2, 0.2)
        var img = flat(orange)
        m.process(&img, context: RenderContext())
        let o = img.rgb(0, 0)
        // Middle channel keeps its relative position between min and max.
        let before = (orange.y - orange.z) / (orange.x - orange.z)
        let after = (o.y - o.z) / (o.x - o.z)
        XCTAssertClose(before, after, tolerance: 1e-4)
    }

    func testSigmoidNeutralsStayNeutral() {
        var img = flat(SIMD3(repeating: 3))
        SigmoidModule().process(&img, context: RenderContext())
        let o = img.rgb(0, 0)
        XCTAssertClose(o.x, o.y); XCTAssertClose(o.y, o.z)
    }

    /// The default sigmoid keeps a bright, saturated colour's chroma; the "smooth" preset's
    /// attenuated primaries give a third of it away before the curve even runs. This was
    /// enough to develop some phone DNGs and a Canon EOS 1200D paler than LibRaw does (#17).
    func testSigmoidDefaultsPreserveChroma() {
        let blue = SIMD3<Float>(0.05, 0.3, 2.0)
        func chroma(_ module: SigmoidModule) -> Float {
            var img = flat(blue)
            module.process(&img, context: RenderContext())
            let o = img.rgb(0, 0)
            return (o.max() - o.min()) / max(o.max(), 1e-6)
        }
        let plain = chroma(SigmoidModule()), smooth = chroma(SigmoidModule.smooth)
        XCTAssertGreaterThan(plain, smooth * 1.1, "plain: \(plain), smooth: \(smooth)")
    }

    // MARK: Color calibration

    // darktable's color calibration works in the pipeline's D50 frame (ICC convention):
    // illuminants in its settings are what a light reads as after the D65 → D50 shift of
    // its input conversion. Measured against darktable 5.6 on real raws: its D50 setting
    // leaves an image unchanged, while Lightmill adapting to D65 in a D65 frame came out ~35%
    // bluer on a typical daylight edit.

    func testColorCalibrationMakesTheIlluminantNeutral() {
        for kelvin: Double in [2800, 3200, 4500, 6504, 9000] {
            let space = RGBSpace.rec2020
            let xy = kelvin < 4000 ? Chromaticity.planckian(kelvin: kelvin) : Chromaticity.daylight(kelvin: kelvin)
            // A white surface under this light, as camera-reference data sees it.
            let white = space.fromXYZ * Chromaticity.xyToXYZ(xy) * 0.5
            var m = ColorCalibrationModule()
            m.illuminant = ColorCalibrationModule.Illuminant.custom.rawValue
            // As darktable would store it: in its frame.
            let stored = ColorCalibrationModule.darktableFrame(xy)
            m.x = Float(stored.x); m.y = Float(stored.y)
            var img = flat(white)
            m.process(&img, context: RenderContext())
            let o = img.rgb(0, 0)
            XCTAssertClose(o.x, o.y, tolerance: 1e-3, "\(kelvin) K")
            XCTAssertClose(o.y, o.z, tolerance: 1e-3, "\(kelvin) K")
        }
    }

    func testAsShotUsesTheCameraIlluminant() {
        // The decoder measures the as-shot light physically; it's shifted into darktable's
        // frame, so a white surface under it comes out neutral (matched darktable's
        // "as shot in camera" on three real raws).
        var m = ColorCalibrationModule()
        m.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
        for xy in [Chromaticity.planckian(kelvin: 3000), RGBSpace.d65, Chromaticity.daylight(kelvin: 8000)] {
            let white = RGBSpace.rec2020.fromXYZ * Chromaticity.xyToXYZ(xy)
            var img = flat(white)
            m.process(&img, context: RenderContext(asShotIlluminant: xy))
            let o = img.rgb(0, 0)
            XCTAssertClose(o.x, o.y, tolerance: 1e-3)
            XCTAssertClose(o.x, o.z, tolerance: 1e-3)
        }
        // Shot under D65, camera-reference data is neutral already: nothing changes.
        let mat = m.matrix(context: RenderContext(asShotIlluminant: RGBSpace.d65))
        let v = SIMD3<Float>(0.3, 0.5, 0.1)
        XCTAssertClose(mat * v, v, tolerance: 2e-3)
        // A raw whose camera balance can't be read develops as daylight, its decode's own
        // reference, not as the new edit's placeholder (equal energy, which turned a
        // PowerShot G5's grey sky beige; #20).
        XCTAssertClose(m.matrix(context: RenderContext()) * v, v, tolerance: 2e-3)
    }

    func testD50IsIdentityAsInDarktable() {
        // darktable: "same as pipeline (D50)". Its daylight D50 setting renders the same.
        var m = ColorCalibrationModule.whiteBalance(kelvin: 5003)
        m.adaptation = ColorCalibrationModule.Adaptation.cat16.rawValue
        let v = SIMD3<Float>(0.3, 0.5, 0.1)
        XCTAssertClose(m.matrix(context: RenderContext()) * v, v, tolerance: 3e-3)
        // D65 in this frame is a cooler light than the pipeline's, so it warms the image.
        let d65 = ColorCalibrationModule.whiteBalance(kelvin: 6504).matrix(context: RenderContext()) * SIMD3(repeating: 1)
        XCTAssertGreaterThan(d65.x, 1.05)
        XCTAssertLessThan(d65.z, 0.95)
    }

    func testDaylightBelow4000KFollowsTheBlackBody() {
        // Measured: darktable's D 2800 renders exactly as its black body 2800.
        for kelvin: Float in [2500, 3200, 3900] {
            var daylight = ColorCalibrationModule()
            daylight.illuminant = ColorCalibrationModule.Illuminant.daylight.rawValue
            daylight.temperature = kelvin
            var blackBody = daylight
            blackBody.illuminant = ColorCalibrationModule.Illuminant.blackBody.rawValue
            XCTAssertEqual(daylight.matrix(context: RenderContext()), blackBody.matrix(context: RenderContext()), "\(kelvin) K")
        }
    }

    func testGreyWeightsMakeMonochrome() {
        var m = ColorCalibrationModule()
        m.illuminant = ColorCalibrationModule.Illuminant.pipeline.rawValue
        m.grey = [0.2, 0.7, 0.1, 0]
        var img = flat(SIMD3(1, 0, 0))
        m.process(&img, context: RenderContext())
        XCTAssertClose(img.rgb(0, 0), SIMD3(repeating: 0.2))
    }

    // MARK: Tone equalizer

    func testToneEqualizerCurvePassesThroughEveryGain() {
        var m = ToneEqualizerModule()
        m.gains = [0.5, -0.3, 1, 0, -1, 0.25, 0.8, -1.5, 2]
        let w = m.curveWeights()
        for (i, g) in m.gains.enumerated() {
            XCTAssertClose(ToneEqualizerModule.curve(at: Float(i) - 8, weights: w, sigma: m.smoothing), g, tolerance: 1e-3)
        }
    }

    func testToneEqualizerNeutralIsANoOp() {
        var img = sampleImage()
        let before = img
        ToneEqualizerModule().process(&img, context: RenderContext())
        XCTAssertEqual(img, before)
    }

    func testToneEqualizerOnAFlatImageAppliesItsZoneGain() {
        var m = ToneEqualizerModule()
        m.gains = Array(repeating: 0, count: 9)
        m.gains[6] = 1  // −2 EV zone
        let w = m.curveWeights()
        // The default estimator is the Euclidean norm, as darktable's: a grey of 0.25
        // reads √3 × 0.25, about −1.21 EV.
        let v: Float = 0.25
        let expected = exp2f(ToneEqualizerModule.curve(at: log2f(v * Float(3).squareRoot()), weights: w, sigma: m.smoothing))
        var img = flat(SIMD3(repeating: v), 32, 32)
        m.process(&img, context: RenderContext())
        XCTAssertClose(img.rgb(16, 16).x, v * expected, tolerance: 1e-3)
    }

    func testGuidedFilterKeepsStrongEdges() {
        // Left half at −6 EV, right half at 0 EV (in log2 units).
        let w = 64, h = 8
        var p = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { p[y * w + x] = x < w / 2 ? -6 : 0 } }
        let q = GuidedFilter.selfGuided(p, width: w, height: h, radius: 8, epsilon: 0.05)
        XCTAssertClose(q[4 * w + 4], -6, tolerance: 0.05)
        XCTAssertClose(q[4 * w + 60], 0, tolerance: 0.05)
        // Right next to the edge it stays close to its own side.
        XCTAssertLessThan(q[4 * w + 30], -5)
        XCTAssertGreaterThan(q[4 * w + 34], -1)
    }

    func testBoxMeanMatchesBruteForce() {
        let w = 13, h = 9, r = 3
        let src = (0..<(w * h)).map { Float(($0 * 7919) % 101) }
        let fast = GuidedFilter.boxMean(src, width: w, height: h, radius: r)
        for y in 0..<h {
            for x in 0..<w {
                var s: Float = 0, n: Float = 0
                for yy in max(0, y - r)...min(h - 1, y + r) {
                    for xx in max(0, x - r)...min(w - 1, x + r) { s += src[yy * w + xx]; n += 1 }
                }
                XCTAssertClose(fast[y * w + x], s / n, tolerance: 1e-3)
            }
        }
    }

    // MARK: Color balance

    func testColorBalanceDefaultsAreANoOp() {
        var img = sampleImage()
        let before = img
        ColorBalanceRGBModule().process(&img, context: RenderContext())
        XCTAssertEqual(img, before)
    }

    func testChromaZeroMinusOneDesaturates() {
        var m = ColorBalanceRGBModule(); m.chroma.global = -1
        var img = flat(SIMD3(0.4, 0.1, 0.05))
        m.process(&img, context: RenderContext())
        let o = img.rgb(0, 0)
        XCTAssertClose(o.x, o.y, tolerance: 2e-3); XCTAssertClose(o.y, o.z, tolerance: 2e-3)
    }

    func testHueRotationKeepsLightnessAndChroma() {
        var m = ColorBalanceRGBModule(); m.hueAngle = 90
        let c = SIMD3<Float>(0.3, 0.12, 0.08)
        var img = flat(c)
        m.process(&img, context: RenderContext())
        let toXYZ = RGBSpace.rec2020.toXYZ
        let a = Oklab.fromXYZ(toXYZ * c), b = Oklab.fromXYZ(toXYZ * img.rgb(0, 0))
        XCTAssertClose(a.x, b.x, tolerance: 1e-3)
        XCTAssertClose(hypot(a.y, a.z), hypot(b.y, b.z), tolerance: 1e-3)
    }

    func testContrastPivotsOnGrey() {
        var m = ColorBalanceRGBModule(); m.contrast = 0.5
        var img = flat(SIMD3(repeating: 0.1845))
        m.process(&img, context: RenderContext())
        XCTAssertClose(img.rgb(0, 0), SIMD3(repeating: 0.1845), tolerance: 1e-4)
    }

    // MARK: Geometry

    func numbered(_ w: Int, _ h: Int) -> ImageBuffer {
        var img = ImageBuffer(width: w, height: h)
        for y in 0..<h { for x in 0..<w { img.setRGB(x, y, SIMD3(Float(x), Float(y), 0)) } }
        return img
    }

    func testRotateClockwise() {
        var img = numbered(3, 2)
        FlipModule(orientation: 5).process(&img, context: RenderContext())  // ORIENTATION_ROTATE_CW_90_DEG
        XCTAssertEqual(img.width, 2); XCTAssertEqual(img.height, 3)
        // Clockwise: the input's top-left ends up top-right, bottom-left ends up top-left.
        XCTAssertEqual(img.rgb(1, 0), SIMD3(0, 0, 0))
        XCTAssertEqual(img.rgb(0, 0), SIMD3(0, 1, 0))
        XCTAssertEqual(img.rgb(0, 2), SIMD3(2, 1, 0))
    }

    func testRotationHelpersFollowDarktable() {
        let f = FlipModule(orientation: 0)
        XCTAssertEqual(f.rotatedClockwise(fileOrientation: 0).orientation, 5)
        XCTAssertEqual(f.rotatedCounterClockwise(fileOrientation: 0).orientation, 6)
        XCTAssertEqual(f.rotatedClockwise(fileOrientation: 0).rotatedClockwise(fileOrientation: 0).orientation, 3)
        XCTAssertEqual(f.flippedHorizontally(fileOrientation: 0).orientation, 2)
        // Four clockwise turns get back to the start.
        var g = f
        for _ in 0..<4 { g = g.rotatedClockwise(fileOrientation: 0) }
        XCTAssertEqual(g.orientation, 0)
    }

    func testAutoOrientationUsesTheFile() {
        var img = numbered(4, 2)
        FlipModule().process(&img, context: RenderContext(fileOrientation: 6))
        XCTAssertEqual(img.width, 2)
    }

    func testCrop() {
        var m = CropModule()
        m.left = 0.25; m.top = 0.5; m.right = 0.75; m.bottom = 1
        var img = numbered(8, 4)
        m.process(&img, context: RenderContext())
        XCTAssertEqual(img.width, 4); XCTAssertEqual(img.height, 2)
        XCTAssertEqual(img.rgb(0, 0), SIMD3(2, 2, 0))
    }

    // MARK: Pipeline

    func testPipelineAddsToneMappingWhenMissingAndReportsIt() {
        var h = EditHistory()
        h.update(ExposureModule())
        let r = Pipeline.render(sampleImage(), history: h)
        XCTAssertTrue(r.notes.contains { $0.kind == .substituted })
        XCTAssertLessThanOrEqual(r.image.pixels.max()!, 1.0001)
    }

    /// darktable's edits of JPEGs and HEICs have no tone mapping, because those photos
    /// were developed already; darktable shows them as they are, and so must Lightmill.
    func testPhotosDevelopedElsewhereGetNoDefaultToneMapping() {
        var h = EditHistory()
        h.update(FlipModule())
        let image = sampleImage()
        let display = Pipeline.render(image, history: h, context: RenderContext().with { $0.sceneReferred = false })
        XCTAssertTrue(display.notes.isEmpty, "\(display.notes)")
        XCTAssertEqual(display.image.pixels, image.pixels, "left exactly as it was")
        XCTAssertFalse(Pipeline.plan(h, sceneReferred: false).steps.contains { $0.module is SigmoidModule })
        XCTAssertTrue(Pipeline.plan(h, sceneReferred: true).steps.contains { $0.module is SigmoidModule }, "raws still get it")
    }

    /// Modules darktable runs before Lightmill's pipeline starts are only silent when
    /// Lightmill's decoder really does the same: otherwise the user is told.
    func testRawStageModulesAreReportedUnlessTheDecoderMatches() {
        func notes(_ item: HistoryItem) -> [RenderNote] {
            var h = EditHistory.sceneReferredDefaults()
            h.record(item)
            return Pipeline.plan(h).notes.filter { $0.instance.operation == item.operation }
        }
        func blob(_ ints: [Int32], floats: [Float] = []) -> Data {
            var w = BlobWriter()
            for f in floats { w.f32(f) }
            for i in ints { w.i32(i) }
            return w.data
        }
        // White balance: camera reference (3, or 4 "late") is what the decoder delivers.
        let rgb: [Float] = [2.1, 1, 1.6, 1]
        for preset: Int32 in [3, 4] {
            XCTAssertEqual(notes(HistoryItem(operation: "temperature", moduleVersion: 4, params: blob([preset], floats: rgb))), [])
        }
        for preset: Int32 in [0, 1, 2, -1] {
            XCTAssertEqual(notes(HistoryItem(operation: "temperature", moduleVersion: 4, params: blob([preset], floats: rgb))).map(\.kind),
                           [.partial], "preset \(preset)")
        }
        XCTAssertEqual(notes(HistoryItem(operation: "temperature", moduleVersion: 3, params: blob([], floats: rgb))).map(\.kind),
                       [.partial], "v3 doesn't say; assume it balances")
        // Highlights: Lightmill's decoder does what "inpaint opposed" (5) does at the default
        // threshold; clipping (0) and the other methods differ.
        func highlights(_ mode: Int32, threshold: Float = 1) -> Data {
            var d = blob([mode]) + Data(count: 48)
            withUnsafeBytes(of: threshold.bitPattern.littleEndian) { d.replaceSubrange(16..<20, with: $0) }
            return d
        }
        XCTAssertEqual(notes(HistoryItem(operation: "highlights", moduleVersion: 4, params: highlights(5))), [])
        XCTAssertEqual(notes(HistoryItem(operation: "highlights", moduleVersion: 4, params: highlights(5, threshold: 0.9))).map(\.kind), [.partial])
        XCTAssertEqual(notes(HistoryItem(operation: "highlights", moduleVersion: 4, params: highlights(0))).map(\.kind), [.partial])
        XCTAssertEqual(notes(HistoryItem(operation: "highlights", moduleVersion: 4, params: highlights(4))).map(\.kind), [.substituted])
        // Not done by the decoder at all.
        for op in ["rawdenoise", "hotpixels", "cacorrect"] {
            XCTAssertEqual(notes(HistoryItem(operation: op, moduleVersion: 1, params: Data(count: 16))).map(\.kind),
                           [.moduleMissing], op)
        }
        // Disabled, it doesn't matter.
        XCTAssertEqual(notes(HistoryItem(operation: "hotpixels", moduleVersion: 1, enabled: false, params: Data(count: 16))), [])
    }

    func testPipelineReportsUnknownModulesAndKeepsGoing() {
        var h = EditHistory.sceneReferredDefaults()
        h.record(HistoryItem(operation: "diffuse", moduleVersion: 2, params: Data(count: 40)))
        h.record(HistoryItem(operation: "filmicrgb", moduleVersion: 6, params: Data(count: 40)))
        let r = Pipeline.render(sampleImage(), history: h)
        XCTAssertTrue(r.notes.contains { $0.instance.operation == "diffuse" && $0.kind == .moduleMissing })
        XCTAssertTrue(r.notes.contains { $0.instance.operation == "filmicrgb" && $0.kind == .substituted })
    }

    func testDisabledModulesDoNothing() {
        var h = EditHistory()
        var m = ExposureModule(); m.exposure = 3
        h.update(m, enabled: false)
        h.update(SigmoidModule())
        var reference = EditHistory(); reference.update(SigmoidModule())
        XCTAssertEqual(Pipeline.render(sampleImage(), history: h).image,
                       Pipeline.render(sampleImage(), history: reference).image)
    }

    func testUniformOpacityBlends() {
        var w = BlobWriter()
        w.u32(1); w.i32(0); w.u32(0x18); w.f32(0); w.f32(50)
        var m = ExposureModule(); m.exposure = 1
        var item = m.historyItem()
        item.blendParams = w.data
        var h = EditHistory(); h.record(item)
        var sig = SigmoidModule(); sig.huePreservation = 0
        h.update(sig)
        var direct = EditHistory()
        var half = ExposureModule(); half.exposure = log2(1.5)  // 50 % of ×2 is ×1.5
        direct.update(half); direct.update(sig)
        let a = Pipeline.render(sampleImage(), history: h).image
        let b = Pipeline.render(sampleImage(), history: direct).image
        for i in stride(from: 0, to: a.pixels.count, by: 37) { XCTAssertClose(a.pixels[i], b.pixels[i], tolerance: 1e-4) }
    }

    // MARK: Output

    func testOutputEncodingOfKnownValues() {
        let img = ImageBuffer(width: 3, height: 1, pixels: [0, 0, 0, 1, 1, 1, 1, 1, 0.1845, 0.1845, 0.1845, 1])
        let px = OutputEncoder.rgba8(img)
        XCTAssertEqual(Array(px[0..<3]), [0, 0, 0])
        XCTAssertEqual(Array(px[4..<7]), [255, 255, 255])
        XCTAssertEqual(px[8], 119)  // middle grey in sRGB (0.4667)
    }

    func testOutOfGamutColoursAreDesaturatedNotHueShifted() {
        let v = OutputEncoder.fitGamut(SIMD3(0.8, 0.3, -0.2), luminance: RGBSpace.sRGB.luminance)
        XCTAssertGreaterThanOrEqual(v.min(), 0)
        XCTAssertGreaterThan(v.x, v.y)
        XCTAssertGreaterThan(v.y, v.z)
    }

    func testPNGIsWellFormed() {
        let data = PNGWriter.encode(sampleImage(width: 10, height: 7))
        XCTAssertEqual(Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(Array(data.suffix(8).prefix(4)), Array("IEND".utf8))
    }

    func testPFMRoundTrip() throws {
        let img = sampleImage(width: 9, height: 5)
        let back = try PFM.read(PFM.write(img))
        XCTAssertEqual(back, img)
    }
}

final class ToneEqualizerScaleTests: XCTestCase {
    /// A half-size preview (or a proxy) must smooth the same fraction of the picture as the
    /// export. This is the check that catches a spatial module working in absolute pixels;
    /// whole-pipeline comparisons (ProxyTests) are too forgiving to notice it.
    func testRadiusIsRelativeToTheRenderedImage() {
        let m = ToneEqualizerModule()
        XCTAssertEqual(m.guidedFilterRadius(width: 6000, height: 4000), 150)
        XCTAssertEqual(m.guidedFilterRadius(width: 3000, height: 2000), 75)
    }
}

final class OrientationTests: XCTestCase {
    /// A 3×2 image tagged EXIF 6 is stored rotated: its top row is the left edge of the scene.
    func testExifSixDisplaysUpright() {
        var stored = ImageBuffer(width: 3, height: 2)
        // EXIF 6: stored rotated 90° counter-clockwise, so the stored top-left is the scene's top-right.
        stored.setRGB(0, 0, SIMD3(1, 0, 0))
        FlipModule().process(&stored, context: RenderContext(fileOrientation: FlipModule.orientation(exif: 6)))
        XCTAssertEqual(stored.width, 2)
        XCTAssertEqual(stored.height, 3)
        // After rotating 90° clockwise, the stored top-left lands at the top-right.
        XCTAssertEqual(stored.rgb(1, 0), SIMD3(1, 0, 0))
    }

    func testAllExifValuesAreDistinct() {
        XCTAssertEqual(Set((1...8).map(FlipModule.orientation(exif:))).count, 8)
    }
}
