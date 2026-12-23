import LightmillTestSupport
import XCTest
@testable import LightmillCore
@testable import LightmillRaw
import CLibRaw

final class LibRawDecoderTests: XCTestCase {
    /// Four flat patches in camera (= linear sRGB) values.
    static let patches: [SIMD3<Double>] = [SIMD3(0.2, 0.2, 0.2), SIMD3(0.4, 0.2, 0.1), SIMD3(0.05, 0.3, 0.15), SIMD3(0.5, 0.5, 0.5)]

    func quadrantScene(_ w: Int, _ h: Int) -> (Int, Int) -> SIMD3<Double> {
        { x, y in Self.patches[(y < h / 2 ? 0 : 2) + (x < w / 2 ? 0 : 1)] }
    }

    func decode(_ dng: SyntheticDNG, halfSize: Bool = false) throws -> RawImage {
        try LibRawDecoder.decode(data: dng.data(), halfSize: halfSize)
    }

    func testVersion() {
        XCTAssertTrue(LibRawDecoder.version.hasPrefix("0.22"), LibRawDecoder.version)
    }

    func testDecodesToLinearRec2020WithWhiteAtOne() throws {
        var dng = SyntheticDNG()
        dng.scene = quadrantScene(dng.width, dng.height)
        let raw = try decode(dng)
        XCTAssertEqual(raw.image.width, 128)
        XCTAssertEqual(raw.image.height, 96)
        XCTAssertEqual(raw.fullWidth, 128)
        XCTAssertEqual(raw.make, "Lightmill")
        let toRec2020 = RGBSpace.sRGB.to(.rec2020)
        // Centre of each patch (away from demosaicing at the patch borders).
        let centres = [(32, 24), (96, 24), (32, 72), (96, 72)]
        for (patch, (x, y)) in zip(Self.patches, centres) {
            let expected = toRec2020 * SIMD3<Float>(Float(patch.x), Float(patch.y), Float(patch.z))
            XCTAssertClose(raw.image.rgb(x, y), expected, tolerance: 2e-3, "patch \(patch)")
        }
    }

    /// A dark patch averages to what the sensor recorded, however noisy: noise below black
    /// is kept, not cut to 0, which brightened dark areas and tinted them (#3). Whole and at
    /// half size, whether the black level is one number, one per channel or a 6 × 6 pattern.
    func testNoiseBelowBlackIsKept() throws {
        let levels: [(String, [UInt32])] = [
            ("one", [1008]), ("one per channel", [1008, 1000, 1004, 1012]),
            ("6 × 6", (0..<36).map { 1020 + UInt32($0 % 5) }),
        ]
        let patch = SIMD3(0.004, 0.01, 0.006)
        let expected = RGBSpace.sRGB.to(.rec2020) * SIMD3<Float>(patch)
        for (name, black) in levels {
            for halfSize in [false, true] {
                var dng = SyntheticDNG()
                dng.width = 384; dng.height = 256
                dng.blackLevel = black
                dng.scene = { _, _ in patch }
                // Gaussian (Box–Muller over SplitMix64), σ 300: wider than the patch is bright.
                var state: UInt64 = 7
                func uniform() -> Double {
                    state &+= 0x9E37_79B9_7F4A_7C15
                    var z = state
                    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                    return (Double((z ^ (z >> 31)) >> 11) + 0.5) / Double(1 << 53)
                }
                dng.noise = { _ in 300 * (-2 * log(uniform())).squareRoot() * cos(2 * .pi * uniform()) }
                let image = try decode(dng, halfSize: halfSize).image
                var sum = SIMD3<Double>(), negative = 0
                for y in 4..<(image.height - 4) { for x in 4..<(image.width - 4) {
                    let v = image.rgb(x, y)
                    sum += SIMD3<Double>(v)
                    if v.y < 0 { negative += 1 }
                } }
                let n = Double((image.width - 8) * (image.height - 8))
                let label = "black \(name)\(halfSize ? ", half size" : "")"
                XCTAssertClose(SIMD3<Float>(sum / n), expected, tolerance: 6e-4, label)
                XCTAssertGreaterThan(Double(negative) / n, 0.1, "\(label): noise below black was cut off")
            }
        }
    }

    /// A black level changes nothing about what's above it: patches and white stay put.
    func testBlackLevelIsSubtracted() throws {
        for black in [[1008], [1008, 1000, 1004, 1012], (0..<36).map { 1020 + UInt32($0 % 5) }] as [[UInt32]] {
            var dng = SyntheticDNG()
            dng.blackLevel = black
            dng.scene = quadrantScene(dng.width, dng.height)
            let raw = try decode(dng)
            for (patch, (x, y)) in zip(Self.patches, [(32, 24), (96, 24), (32, 72), (96, 72)]) {
                let expected = RGBSpace.sRGB.to(.rec2020) * SIMD3<Float>(patch)
                XCTAssertClose(raw.image.rgb(x, y), expected, tolerance: 2e-3, "patch \(patch), black \(black.count) values")
            }
            dng.scene = { _, _ in SIMD3(repeating: 1) }
            XCTAssertClose(try decode(dng).image.rgb(64, 48), SIMD3(repeating: 1), tolerance: 5e-3, "white")
        }
    }

    /// A sensor without color filters develops as the gray it recorded (#18): exactly
    /// neutral, white at 1, at both sizes, black subtracted however the file states it.
    func testMonochromeRawsAreGray() throws {
        for black in [[0], [1008], [1008, 1000, 1004, 1012]] as [[UInt32]] {
            var dng = SyntheticDNG()
            dng.width = 129; dng.height = 97   // odd: half size rounds up, as for a mosaic
            dng.monochrome = true
            dng.blackLevel = black
            let levels: [Double] = [0.02, 0.18, 0.6, 1]
            dng.scene = { x, y in SIMD3(repeating: levels[(y < 48 ? 0 : 2) + (x < 64 ? 0 : 1)]) }
            for halfSize in [false, true] {
                let raw = try decode(dng, halfSize: halfSize)
                let k = halfSize ? 2 : 1, label = "black \(black)\(halfSize ? ", half size" : "")"
                XCTAssertEqual(raw.image.width, halfSize ? 65 : 129, label)
                XCTAssertEqual(raw.image.height, halfSize ? 49 : 97, label)
                XCTAssertEqual(raw.fullWidth, 129, label)
                XCTAssertNil(raw.context.asShotIlluminant, "gray has no white balance")
                XCTAssertTrue(raw.context.isGray, label)
                for (level, (x, y)) in zip(levels, [(32, 24), (96, 24), (32, 72), (96, 72)]) {
                    let v = raw.image.rgb(x / k, y / k)
                    XCTAssertClose(v, SIMD3(repeating: Float(level)), tolerance: 1e-3, "\(level), \(label)")
                }
                for y in 0..<raw.image.height { for x in 0..<raw.image.width {
                    let v = raw.image.rgb(x, y)
                    XCTAssertLessThan(v.max() - v.min(), 1e-6, "(\(x), \(y)) \(label)")
                } }
            }
        }
    }

    /// Its noise below black is kept too, and a DNG's baseline exposure applies.
    func testMonochromeNoiseAndBaselineExposure() throws {
        var dng = SyntheticDNG()
        dng.width = 256; dng.height = 256
        dng.monochrome = true
        dng.blackLevel = [1008]
        dng.scene = { _, _ in SIMD3(repeating: 0.005) }
        dng.noise = { $0 % 2 == 0 ? 300 : -300 }
        let image = try decode(dng).image
        XCTAssertClose((image.rgb(100, 100) + image.rgb(101, 100)) / 2, SIMD3(repeating: 0.005), tolerance: 2e-4)
        XCTAssertLessThan(image.rgb(101, 100).y, 0, "noise below black was cut off")
        dng.noise = nil
        dng.baselineExposure = 1
        XCTAssertClose(try decode(dng).image.rgb(100, 100), SIMD3(repeating: 0.01), tolerance: 2e-4)
    }

    /// Developed with the default look (its noise reduction included), it's still gray.
    func testMonochromeStaysGrayThroughThePipeline() throws {
        var dng = SyntheticDNG()
        dng.width = 256; dng.height = 192
        dng.monochrome = true
        dng.blackLevel = [1008]
        dng.scene = { x, _ in SIMD3(repeating: pow(2, Double(x) / 255 * 10 - 9)) }   // to 1 EV past white
        dng.noise = { Double(($0 &* 7919) % 201) - 100 }
        let raw = try decode(dng)
        XCTAssertGreaterThan(try XCTUnwrap(raw.highlights).clippedFraction, 0.05)
        var denoised = raw.image
        DenoiseModule().process(&denoised, context: raw.context)   // brightness too, which the defaults leave
        for (name, image) in [("defaults", raw.image), ("with Denoise", denoised)] {
            let out = Pipeline.render(image, history: .sceneReferredDefaults(), context: raw.context).image
            var worst: Float = 0
            for y in 0..<out.height { for x in 0..<out.width {
                let v = out.rgb(x, y)
                worst = max(worst, v.max() - v.min())
            } }
            XCTAssertLessThan(worst, 1e-3, name)
        }
    }

    /// A gray photo from the file to the output, whatever white balance is set, until Color
    /// Grading tints it. The same from its proxy (#134).
    func testMonochromeRawsAreGrayInTheGraph() throws {
        var dng = SyntheticDNG()
        dng.width = 256; dng.height = 192
        XCTAssertFalse(try decode(dng).context.isGray)
        dng.monochrome = true
        dng.scene = { x, _ in SIMD3(repeating: pow(2, Double(x) / 255 * 10 - 9)) }
        dng.noise = { Double(($0 &* 7919) % 201) - 100 }
        let raw = try decode(dng)
        let metadata = ProxyMetadata(fullWidth: raw.fullWidth, fullHeight: raw.fullHeight, context: raw.context)
        let proxy = try ProxyCodec.decode(ProxyCodec.encode(Proxy(from: raw.image, metadata: metadata, maxEdge: 128)))
        for (image, context) in [(raw.image, raw.context), (proxy.image, proxy.renderContext)] {
            func render(_ change: (inout EditHistory) -> Void) -> ImageBuffer {
                var history = EditHistory.sceneReferredDefaults()
                change(&history)
                return Pipeline.render(image, graph: EditGraph(darktable: history, isRaw: true), context: context).image
            }
            func colored(_ image: ImageBuffer) -> Int {
                let bytes = OutputEncoder.rgba8(image)
                return stride(from: 0, to: bytes.count, by: 4).filter { abs(Int(bytes[$0]) - Int(bytes[$0 + 2])) > 1 }.count
            }
            let start = render { _ in }
            XCTAssertEqual(colored(start), 0)
            var mixer = ColorEqualizerModule()
            mixer.brightness = [Float](repeating: 2, count: 8)
            XCTAssertEqual(render { $0.update(ColorCalibrationModule.whiteBalance(kelvin: 3000)); $0.update(mixer) }, start)
            var grading = ColorBalanceRGBModule()
            (grading.shadows.chroma, grading.shadows.hue) = (0.4, 250)
            XCTAssertGreaterThan(colored(render { $0.update(grading) }), start.pixelCount / 4)
        }
    }

    /// The raw's levels for automatic exposure: each channel against its own saturation,
    /// so a grey at 18% shows up as 18% × each channel's sensitivity.
    func testRawLevels() throws {
        var dng = SyntheticDNG()
        dng.sensitivity = SIMD3(0.55, 1.0, 0.7)
        let levels = try XCTUnwrap(try decode(dng).context.rawLevels)
        XCTAssertEqual(levels.level(atPercentile: 1), log2f(0.18 * 0.55), accuracy: 0.05, "red")
        XCTAssertEqual(levels.level(atPercentile: 50), log2f(0.18 * 0.7), accuracy: 0.05, "blue")
        XCTAssertEqual(levels.level(atPercentile: 99), log2f(0.18), accuracy: 0.05, "green")
    }

    func testCameraReferenceWhiteBalanceKeepsNeutralsNeutral() throws {
        // Whatever the camera's as-shot setting, Lightmill's raw stage balances for D65;
        // the as-shot light comes through separately for color calibration.
        var dng = SyntheticDNG()
        dng.asShotNeutral = SIMD3(1.6, 1, 0.55)
        let raw = try decode(dng)
        let grey = raw.image.rgb(64, 48)
        XCTAssertClose(grey.x, grey.y, tolerance: 1e-3)
        XCTAssertClose(grey.y, grey.z, tolerance: 1e-3)
        XCTAssertClose(grey.y, 0.18, tolerance: 2e-3)
    }

    func testAsShotIlluminantIsRecovered() throws {
        for (name, xy) in [("A (tungsten)", SIMD2(0.44757, 0.40745)), ("D50", Chromaticity.daylight(kelvin: 5003)),
                           ("D65", RGBSpace.d65)] {
            // The neutral a camera with sRGB sensitivities records under this light.
            let white = RGBSpace.sRGB.fromXYZ * Chromaticity.xyToXYZ(xy)
            var dng = SyntheticDNG()
            dng.asShotNeutral = SIMD3(Double(white.x / white.y), 1, Double(white.z / white.y))
            let got = try XCTUnwrap(decode(dng).context.asShotIlluminant, name)
            XCTAssertEqual(got.x, xy.x, accuracy: 2e-3, name)
            XCTAssertEqual(got.y, xy.y, accuracy: 2e-3, name)
        }
    }

    func testAsShotWhiteIsDaylightOverTheCamerasMultipliers() {
        // From the daylight multipliers as the file was read, for every kind of raw: the
        // Sony RX1R III's small raw (camera-balanced pixels) came out x 0.30, y 0.53 and
        // developed magenta when the multipliers were read after processing had changed
        // them (#2).
        let daylight: [Float] = [2.3, 1, 1.5, 0]
        let camMul: [Float] = [2447 / 1024, 1, 1781 / 1024, 0]   // that RX1R III raw's
        var out = [Float](repeating: -1, count: 4)
        lightmill_libraw_as_shot_camera(daylight, camMul, 3, &out)
        for k in 0..<3 { XCTAssertEqual(out[k], daylight[k] / camMul[k], accuracy: 1e-6) }
        XCTAssertEqual(out[3], 0, "a three-colour sensor has no fourth")
        // A CMYG sensor has four colours, and the fourth counts.
        let cmyg: [Float] = [1.2, 1, 1.4, 1.1], cmygMul: [Float] = [1.5, 1, 1.9, 1.3]
        lightmill_libraw_as_shot_camera(cmyg, cmygMul, 4, &out)
        for k in 0..<4 { XCTAssertEqual(out[k], cmyg[k] / cmygMul[k], accuracy: 1e-6) }
    }

    func testDNGBaselineExposureBrightens() throws {
        // A DNG stored darker than it's meant to be says so in BaselineExposure; Samsung's
        // Galaxy Ultra DNGs (+3 EV) developed nearly black without it (#16).
        var dng = SyntheticDNG()
        dng.scene = { _, _ in SIMD3(repeating: 0.05) }
        let plain = try decode(dng).image.rgb(64, 48)
        dng.baselineExposure = 2
        let brighter = try decode(dng).image.rgb(64, 48)
        for c in 0..<3 { XCTAssertEqual(brighter[c] / plain[c], 4, accuracy: 0.02) }
        dng.baselineExposure = 0
        XCTAssertEqual(try decode(dng).image.rgb(64, 48), plain)
    }

    func testAsShotWhiteBalanceEndToEnd() throws {
        // A grey card shot under tungsten, developed with "as shot" white balance, comes
        // out grey.
        let a = SIMD2(0.44757, 0.40745)
        let white = RGBSpace.sRGB.fromXYZ * Chromaticity.xyToXYZ(a)
        var dng = SyntheticDNG()
        let card = SIMD3<Double>(Double(white.x), Double(white.y), Double(white.z)) / Double(white.max()) * 0.4
        dng.scene = { _, _ in card }
        dng.asShotNeutral = SIMD3(Double(white.x / white.y), 1, Double(white.z / white.y))
        let raw = try decode(dng)
        var calibration = ColorCalibrationModule()
        calibration.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
        var img = raw.image
        calibration.process(&img, context: raw.context)
        let out = img.rgb(64, 48)
        XCTAssertClose(out.x, out.y, tolerance: 2e-3)
        XCTAssertClose(out.y, out.z, tolerance: 2e-3)
    }

    func testOrientationIsReportedNotApplied() throws {
        for (tiff, bits) in [(1, Int32(0)), (3, 3), (6, 5), (8, 6)] {
            var dng = SyntheticDNG()
            dng.orientation = UInt16(tiff)
            let raw = try decode(dng)
            XCTAssertEqual(raw.image.width, 128, "stored orientation kept (tag \(tiff))")
            XCTAssertEqual(raw.context.fileOrientation, bits, "tag \(tiff)")
            XCTAssertEqual(raw.context.fileOrientation, FlipModule.orientation(exif: tiff))
        }
    }

    func testHalfSizeIsHalfAndAgrees() throws {
        var dng = SyntheticDNG()
        dng.scene = quadrantScene(dng.width, dng.height)
        let full = try decode(dng), half = try decode(dng, halfSize: true)
        XCTAssertEqual(half.image.width, 64)
        XCTAssertEqual(half.image.height, 48)
        XCTAssertEqual(half.fullWidth, 128)
        XCTAssertEqual(half.context.scale, 0.5, accuracy: 1e-6)
        XCTAssertClose(half.image.rgb(16, 12), full.image.rgb(32, 24), tolerance: 2e-3)
        XCTAssertClose(half.image.rgb(48, 36), full.image.rgb(96, 72), tolerance: 2e-3)
    }

    func testHighlightsClipAtWhite() throws {
        var dng = SyntheticDNG()
        dng.scene = { _, _ in SIMD3(1.5, 1.5, 1.5) }  // overexposed: the sensor clips
        let v = try decode(dng).image.rgb(64, 48)
        XCTAssertClose(v, SIMD3(repeating: 1), tolerance: 2e-3)
    }

    /// A warm light brightening past where the sensor saturates, on a sensor whose green
    /// saturates first: the blown part keeps the light's colour and keeps getting
    /// brighter, instead of flattening to a white that turns magenta or blue.
    func testBlownHighlightsKeepTheirColour() throws {
        var dng = SyntheticDNG()
        dng.sensitivity = SIMD3(0.55, 1.0, 0.7)
        let light = SIMD3<Double>(1.0, 0.8, 0.55)
        dng.scene = { x, _ in light * (Double(x) / 127 * 2.5) }
        let raw = try decode(dng)
        let toRec2020 = RGBSpace.sRGB.to(.rec2020)
        let hue = toRec2020 * SIMD3<Float>(light)
        // Where green has clipped but red and blue haven't (camera green ≈ 1 at x ≈ 64),
        // and further where everything has: still the light's colour.
        for x in [70, 90, 120] {
            let v = raw.image.rgb(x, 48)
            XCTAssertClose(v / v.y, hue / hue.y, tolerance: 0.04, "x \(x): \(v)")
        }
        XCTAssertGreaterThan(raw.image.rgb(90, 48).y, 1.05, "brighter than white where red and blue still see it")
        XCTAssertGreaterThan(try XCTUnwrap(raw.highlights).clippedFraction, 0.3)
        var last: Float = 0
        for x in 2..<126 {
            let y = raw.image.rgb(x, 48).y
            XCTAssertGreaterThan(y, last - 0.01, "x \(x)")
            last = y
        }
        // Clipped instead: flat at white, and no longer the light's colour.
        let clipped = try LibRawDecoder.decode(data: dng.data(), reconstructHighlights: false).image.rgb(120, 48)
        XCTAssertClose(clipped, SIMD3(repeating: 1), tolerance: 2e-3)
    }

    /// White is the file's white level, never the brightest value in this photo:
    /// otherwise the same scene comes out brighter or darker depending on what else is in
    /// the frame, and a proxy wouldn't match its original. (LibRaw's default stretches a
    /// photo whose brightest value is above 75% of white up to white.)
    func testWhiteComesFromTheFileNotThePhoto() throws {
        for level in [0.5, 0.8, 0.95] {
            var dng = SyntheticDNG()
            dng.scene = { _, _ in SIMD3(repeating: level) }
            let v = try decode(dng).image.rgb(64, 48)
            XCTAssertClose(v, SIMD3(repeating: Float(level)), tolerance: 2e-3, "flat \(level) of white")
        }
    }

    func testGarbageIsAnErrorNotACrash() {
        XCTAssertThrowsError(try LibRawDecoder.decode(data: Data("definitely not a raw".utf8)))
        var truncated = SyntheticDNG().data()
        truncated = truncated.prefix(300)
        XCTAssertThrowsError(try LibRawDecoder.decode(data: truncated))
        XCTAssertThrowsError(try LibRawDecoder.decode(file: URL(fileURLWithPath: "/nonexistent.RAF")))
    }

    func writeTemporary(_ dng: SyntheticDNG) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).dng")
        try dng.data().write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// LibRaw's own development, for the camera check: upright, sRGB, and the patches'
    /// colours in the right order (red patch reddest, green patch greenest).
    func testReferenceIsUprightSRGB() throws {
        var dng = SyntheticDNG()
        dng.scene = quadrantScene(dng.width, dng.height)
        dng.orientation = 6
        let ref = try LibRawDecoder.developReference(file: writeTemporary(dng))
        XCTAssertEqual(ref.width, 96, "rotated upright")
        XCTAssertEqual(ref.height, 128)
        XCTAssertEqual(ref.rgb.count, 96 * 128 * 3)
        XCTAssertTrue(ref.isDNG)
        XCTAssertFalse(ref.noColourMatrix, "a DNG brings its own matrix")
        XCTAssertEqual(ref.make, "Lightmill")
        func pixel(_ x: Int, _ y: Int) -> SIMD3<Int> {
            let i = (y * ref.width + x) * 3
            return SIMD3(Int(ref.rgb[i]), Int(ref.rgb[i + 1]), Int(ref.rgb[i + 2]))
        }
        // Rotated 90° clockwise: the stored top-left (grey) patch is now top-right, the
        // stored top-right (red) bottom-right, the stored bottom-left (green) top-left.
        let grey = pixel(72, 32), red = pixel(72, 96), green = pixel(24, 32)
        XCTAssertLessThan(abs(grey.x - grey.y) + abs(grey.y - grey.z), 12, "grey stays grey: \(grey)")
        XCTAssertGreaterThan(red.x, red.y + 40, "\(red)")
        XCTAssertGreaterThan(green.y, green.x + 40, "\(green)")
        let half = try LibRawDecoder.developReference(file: writeTemporary(dng), halfSize: true)
        XCTAssertEqual(half.width, 48)
    }

    func testReferenceFailsCleanly() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).raf")
        try Data("definitely not a raw".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try LibRawDecoder.developReference(file: url))
    }

    /// What import asks of every raw: the camera and how it decodes, without decoding it.
    func testIdentifyReadsTheHeadersOnly() throws {
        let id = try LibRawDecoder.identify(file: writeTemporary(SyntheticDNG()))
        XCTAssertEqual(id.make, "Lightmill")
        XCTAssertEqual(id.model, "Test Camera")
        XCTAssertEqual(id.camera, "Lightmill Test Camera")
        XCTAssertFalse(id.decoder.isEmpty)
        XCTAssertEqual(id.layout, "mosaic")
        XCTAssertEqual(id.colors, 3)
        var mono = SyntheticDNG()
        mono.monochrome = true
        XCTAssertEqual(try LibRawDecoder.identify(file: writeTemporary(mono)).layout, "mono")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-\(UUID().uuidString).nef")
        try Data("definitely not a raw".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try LibRawDecoder.identify(file: url))
        XCTAssertThrowsError(try LibRawDecoder.identify(file: URL(fileURLWithPath: "/nonexistent.CR3")))
    }

    func testCameraList() {
        let list = LibRawDecoder.cameraList
        XCTAssertGreaterThan(list.count, 1000)
        XCTAssertTrue(list.contains("Canon EOS R5"), "\(list.prefix(5))")
    }

    func testDecodedPhotoRendersThroughThePipeline() throws {
        var dng = SyntheticDNG()
        dng.scene = quadrantScene(dng.width, dng.height)
        dng.orientation = 6
        let raw = try decode(dng)
        let result = Pipeline.render(raw.image, history: .sceneReferredDefaults(), context: raw.context)
        XCTAssertEqual(result.image.width, 96, "rotated by the orientation module")
        XCTAssertEqual(result.image.height, 128)
        XCTAssertTrue(result.notes.isEmpty, "\(result.notes)")
    }
}
