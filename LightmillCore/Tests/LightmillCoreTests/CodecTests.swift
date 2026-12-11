import XCTest
@testable import LightmillCore

/// Parameter blobs must match darktable's C structs byte for byte.
final class CodecTests: XCTestCase {
    /// sizeof() of each darktable params struct (all fields are 4 bytes).
    let expectedSizes: [String: Int] = [
        "exposure": 7 * 4,
        "flip": 4,
        "crop": 6 * 4,
        "sigmoid": 15 * 4,
        "toneequal": 18 * 4,
        "colorbalancergb": 33 * 4,
        "channelmixerrgb": (6 * 4 + 6 + 4 + 2 + 3 + 1 + 1 + 8) * 4,
        "bilat": 5 * 4,
        // 14 fields, 50 saved lines of 4 floats, their count, and an 8-float quad.
        "ashift": (14 + 200 + 1 + 8) * 4,
        // 9 fields, camera and lens names (128 bytes each), then 16 more fields.
        "lens": 9 * 4 + 256 + 16 * 4,
        "sharpen": 3 * 4,
        // 8 fields, a[3], b[3], mode, two 6×7 curves, then 5 flags and modes.
        "denoiseprofile": (8 + 6 + 1 + 84 + 5) * 4,
        // 6 floats, a flag, 3 × 8 node values, node placement.
        "colorequal": (6 + 1 + 24 + 1) * 4,
    ]

    func testDefaultsRoundTripAndMatchDarktableStructSizes() throws {
        for type in ModuleRegistry.all {
            let module = type.init()
            let blob = module.darktableBlob()
            XCTAssertEqual(blob.count, expectedSizes[type.operation], "\(type.operation) blob size")
            let decoded = try type.init(darktable: blob, version: type.version)
            XCTAssertEqual(decoded.darktableBlob(), blob, "\(type.operation) round trip")
        }
    }

    /// sizeof() of the older darktable structs Lightmill reads: the current release's
    /// versions (darktable 5.6 writes sigmoid and channelmixerrgb v3) and older ones still
    /// common in real libraries.
    let olderSizes: [String: (version: Int32, size: Int)] = [
        "sigmoid": (3, 14 * 4),
        "channelmixerrgb": (3, (6 * 4 + 6 + 4 + 2 + 3 + 1) * 4),
        "exposure": (6, 6 * 4),
        "crop": (2, 7 * 4),
    ]

    func testCurrentReleaseVersionsDecode() throws {
        // sigmoid v3: v4 without "follow output peak", which reads as on (how Lightmill's
        // HDR preview treats every edit).
        var sigmoid = SigmoidModule()
        sigmoid.contrast = 2.1; sigmoid.skew = -0.3; sigmoid.displayWhiteTarget = 120
        sigmoid.colorProcessing = SigmoidModule.ColorProcessing.rgbRatio.rawValue
        sigmoid.purity = 0.4; sigmoid.basePrimaries = 1; sigmoid.whiteTargetFromOutput = false
        let sigmoidV3 = try XCTUnwrap(sigmoid.darktableBlob(version: 3))
        XCTAssertEqual(sigmoidV3.count, olderSizes["sigmoid"]!.size)
        XCTAssertEqual(sigmoidV3, sigmoid.darktableBlob().prefix(sigmoidV3.count), "v3 is the start of v4")
        var expected = sigmoid
        expected.whiteTargetFromOutput = true
        XCTAssertEqual(try SigmoidModule(darktable: sigmoidV3, version: 3), expected)

        // channelmixerrgb v3: v4 without the colour checker's on-screen box.
        var cal = ColorCalibrationModule()
        cal.temperature = 3200; cal.illuminant = 3; cal.red = [0.9, 0.1, 0, 0]; cal.gamut = 0.5
        cal.checkerBoxSet = true; cal.checkerBox = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
        let calV3 = try XCTUnwrap(cal.darktableBlob(version: 3))
        XCTAssertEqual(calV3.count, olderSizes["channelmixerrgb"]!.size)
        XCTAssertEqual(calV3, cal.darktableBlob().prefix(calV3.count), "v3 is the start of v4")
        var calExpected = cal
        calExpected.checkerBoxSet = false; calExpected.checkerBox = Array(repeating: 0, count: 8)
        XCTAssertEqual(try ColorCalibrationModule(darktable: calV3, version: 3), calExpected)
    }

    func testOlderVersionsInRealLibrariesDecode() throws {
        // exposure v6: v7 without highlight-preservation compensation, which didn't exist yet.
        var exposure = ExposureModule()
        exposure.exposure = 0.7; exposure.black = -0.002; exposure.compensateExposureBias = true
        let exposureV6 = exposure.darktableBlob().dropLast(4)
        XCTAssertEqual(exposureV6.count, olderSizes["exposure"]!.size)
        var exposureExpected = exposure
        exposureExpected.compensateHighlightPreservation = false
        XCTAssertEqual(try ExposureModule(darktable: exposureV6, version: 6), exposureExpected)

        // crop v2: v3 plus a trailing "aligned" flag, which doesn't change the rectangle.
        var crop = CropModule()
        crop.left = 0.1; crop.top = 0.05; crop.right = 0.9; crop.bottom = 0.8
        crop.ratioNumerator = 3; crop.ratioDenominator = 2
        for aligned: Int32 in [0, 1] {
            var w = BlobWriter(); w.i32(aligned)
            let cropV2 = crop.darktableBlob() + w.data
            XCTAssertEqual(cropV2.count, olderSizes["crop"]!.size)
            XCTAssertEqual(try CropModule(darktable: cropV2, version: 2), crop)
        }
    }

    func testVersionsLightmillCantReadSayWhy() {
        XCTAssertThrowsError(try SigmoidModule(darktable: SigmoidModule().darktableBlob(), version: 5)) {
            XCTAssertTrue("\($0)".contains("newer darktable"), "\($0)")
        }
        XCTAssertThrowsError(try ExposureModule(darktable: Data(count: 20), version: 5)) {
            XCTAssertTrue("\($0)".contains("older than Lightmill reads"), "\($0)")
        }
    }

    func testExposureFieldLayout() throws {
        var m = ExposureModule()
        m.exposure = 1.25
        m.black = -0.01
        m.compensateExposureBias = true
        let blob = m.darktableBlob()
        var r = BlobReader(blob)
        XCTAssertEqual(try r.i32(), 0)        // mode
        XCTAssertEqual(try r.f32(), -0.01)    // black
        XCTAssertEqual(try r.f32(), 1.25)     // exposure
        XCTAssertEqual(try r.f32(), 50)       // deflicker percentile
        XCTAssertEqual(try r.f32(), -4)       // deflicker target
        XCTAssertEqual(try r.i32(), 1)        // compensate bias
        XCTAssertEqual(try r.i32(), 1)        // compensate highlight preservation
        XCTAssertTrue(r.isAtEnd)
    }

    func testWrongVersionIsRejectedNotMisread() {
        XCTAssertThrowsError(try ExposureModule(darktable: ExposureModule().darktableBlob(), version: 5)) { error in
            XCTAssertEqual(error as? ModuleDecodeError,
                           .unsupportedVersion(operation: "exposure", found: 5, supported: 7))
        }
        // A v7 blob labelled v6 (a version Lightmill reads) is refused by its length, as
        // darktable refuses it, rather than read as v6 with its last field ignored.
        XCTAssertThrowsError(try ExposureModule(darktable: ExposureModule().darktableBlob(), version: 6)) { error in
            XCTAssertEqual(error as? BlobReader.Failure, .tooLong(op: "exposure", read: 24, have: 28))
        }
        for type in ModuleRegistry.all {
            let blob = type.init().darktableBlob() + Data(count: 4)
            XCTAssertThrowsError(try type.init(darktable: blob, version: type.version), "\(type.operation) with 4 extra bytes")
        }
    }

    func testTruncatedBlobThrows() {
        let blob = SigmoidModule().darktableBlob().prefix(20)
        XCTAssertThrowsError(try SigmoidModule(darktable: blob, version: 4))
    }

    func testColorBalanceReadsOlderAppendOnlyVersions() throws {
        var m = ColorBalanceRGBModule()
        m.global.chroma = 0.3
        m.hueAngle = 12
        m.vibrance = 0.5
        let full = m.darktableBlob()
        // v1 stopped after hue_angle (24 floats); the rest take defaults.
        let v1 = try ColorBalanceRGBModule(darktable: full.prefix(24 * 4), version: 1)
        XCTAssertEqual(v1.global.chroma, 0.3)
        XCTAssertEqual(v1.hueAngle, 12)
        XCTAssertEqual(v1.vibrance, 0)
        XCTAssertEqual(v1.greyFulcrum, 0.1845)
        XCTAssertEqual(v1.saturationFormula, 0)
        let v5 = try ColorBalanceRGBModule(darktable: full, version: 5)
        XCTAssertEqual(v5, m)
    }

    func testBlendSettingsUnderstandsUniformOpacityAndFlagsMasks() {
        var w = BlobWriter()
        w.u32(1); w.i32(0); w.u32(0x18); w.f32(0); w.f32(40)  // enabled, normal, 40 %
        w.append(Data(repeating: 0, count: 200))
        let uniform = BlendSettings(darktable: w.data)!.uniformOpacity()
        XCTAssertEqual(uniform.opacity, 0.4)
        XCTAssertNil(uniform.unsupported)

        var m = BlobWriter()
        m.u32(1 | 4); m.i32(0); m.u32(0x18); m.f32(0); m.f32(100)  // parametric mask
        let masked = BlendSettings(darktable: m.data)!.uniformOpacity()
        XCTAssertNil(masked.opacity)
        XCTAssertEqual(masked.unsupported, "masks")

        XCTAssertNil(BlendSettings(darktable: Data())) // no blend params at all
    }
}
