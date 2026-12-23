@testable import LightmillCore
import XCTest

/// Every tool's settings in Lightmill's own format.
final class ToolFormatTests: XCTestCase {
    override func setUpWithError() throws {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
    }
    override func tearDown() { LensProfiles.shared.database = nil }

    let tools = ModuleRegistry.all

    /// Through JSON and the tool, and back the same.
    func assertRoundTrip<T: Tool>(_ type: T.Type, _ settings: ToolSettings, file: StaticString = #filePath, line: UInt = #line) throws {
        let stored = try JSONDecoder().decode(ToolSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(stored, settings, file: file, line: line)
        XCTAssertEqual(try T(settings: stored).settings, settings, file: file, line: line)
    }

    // MARK: Round trips

    func testDefaultsComeBack() throws {
        for type in tools { try assertRoundTrip(type, type.init().settings) }
        try assertRoundTrip(SigmoidModule.self, SigmoidModule.smooth.settings)
    }

    /// At both ends of every slider; and a slider's stored setting has its name and value.
    func testSlidersAreStoredByTheirNames() throws {
        // Temperature and Tint are worked out from the light's color.
        let workedOut = ["color_calibration.temperature", "color_calibration.tint"]
        let context = RenderContext(asShotIlluminant: Chromaticity.daylight(kelvin: 5500))
        for control in EditControls.all {
            let type = try XCTUnwrap(ModuleRegistry.type(for: control.operation))
            XCTAssertTrue(control.id.hasPrefix(type.tool.rawValue + "."), control.id)
            let name = String(control.id.dropFirst(type.tool.rawValue.count + 1))
            for end in [control.range.lowerBound, control.range.upperBound] {
                var history = EditHistory.sceneReferredDefaults()
                control.set(end, in: &history, context: context)
                let item = try XCTUnwrap(history.current(ModuleInstanceID(operation: control.operation)))
                let settings = try XCTUnwrap(ModuleRegistry.decode(item)).settings
                try assertRoundTrip(type, settings)
                if workedOut.contains(control.id) {
                    XCTAssertNil(settings.values[setting: name], control.id)
                } else {
                    XCTAssertEqual(settings.values[setting: name]?.float, end, control.id)
                }
            }
        }
    }

    func testAnyValuesComeBack() throws {
        var random = Numbers(state: 135)
        for type in tools { try assertAnyValuesComeBack(type, &random) }
    }

    func assertAnyValuesComeBack<T: Tool>(_ type: T.Type, _ random: inout Numbers) throws {
        for _ in 0..<1000 {
            var settings = T().settings
            for setting in T.format {
                let value: SettingValue
                switch settings.values[setting: setting.name] {
                case .bool: value = .bool(.random(using: &random))
                case .text where setting.name == "aspect_ratio":
                    value = .text(["free", "original", "\(Int32.random(in: 1...99, using: &random)):\(Int32.random(in: 1...99, using: &random))"]
                        .randomElement(using: &random)!)
                case .text:
                    value = .text(setting.choices.randomElement(using: &random)
                        ?? String((0..<8).map { _ in "aZ 9/\"\\é写\n".randomElement(using: &random)! }))
                case .number where setting.expected == "a whole number": value = .number(Double(Int32.random(in: .min ... .max, using: &random)))
                case .number: value = SettingValue(random.float())
                default: return XCTFail("\(T.tool) \(setting.name)")
                }
                settings.values[setting: setting.name] = value
            }
            try assertRoundTrip(type, settings)
        }
    }

    // MARK: What's stored doesn't change by accident

    /// If this fails, the stored format changed. Settings already stored must still be
    /// readable: add an upgrade to the tool's `upgrades`, and then replace the file.
    func testTheDefaultsJSONIsPinned() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let defaults = Dictionary(uniqueKeysWithValues: tools.map { ($0.tool.rawValue, $0.init().settings) })
        let now = String(decoding: try encoder.encode(defaults), as: UTF8.self) + "\n"
        let file = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil)).appendingPathComponent("tool-defaults.json")
        XCTAssertTrue(try now == String(contentsOf: file, encoding: .utf8), "tool-defaults.json would now be:\n\(now)")
    }

    // MARK: Nothing that matters is left out

    /// Every field of darktable's settings, changed one at a time: the picture from
    /// Lightmill's settings is the one from darktable's, to the bit.
    func testDarktablesSettingsGiveTheSamePicture() throws {
        for base in Self.edited {
            try assertSamePicture(base)
            let blob = base.darktableBlob(), type = Swift.type(of: base)
            let whole = Self.wholeNumbers[type.operation] ?? [:]
            for word in 0..<(blob.count / 4) where !(type.operation == "lens" && (9..<73).contains(word)) {
                func assertSamePicture(with value: UInt32) throws {
                    var changed = blob
                    withUnsafeBytes(of: value.littleEndian) { changed.replaceSubrange(4 * word..<4 * word + 4, with: $0) }
                    try self.assertSamePicture(type.init(darktable: changed, version: type.version), "word \(word)")
                }
                if let values = whole[word] {
                    for value in values { try assertSamePicture(with: UInt32(bitPattern: value)) }
                } else {
                    let now = Float(bitPattern: UInt32(littleEndian: blob.subdata(in: 4 * word..<4 * word + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }))
                    for value in [0, 0.3, -0.2, 1.5, now * 1.1] as [Float] { try assertSamePicture(with: value.bitPattern) }
                }
            }
        }
        var otherLens = try XCTUnwrap(Self.edited.compactMap { $0 as? LensModule }.first)
        otherLens.lens = "Testco 35mm F2"
        try assertSamePicture(otherLens)
    }

    static let image = sampleImage()
    static let photo = CameraInfo(make: "Testco", model: "Testco Mirrorless 1", lens: "Testco TM 20-60mm F4 Zoom", focalLength: 50, aperture: 8)
    static let context: RenderContext = {
        var c = RenderContext(exposureBias: 0.5, fileOrientation: 6, asShotIlluminant: Chromaticity.daylight(kelvin: 5500))
        c.highlightPreservation = 0.3
        c.rawLevels = RawLevels(percentiles: (0...100).map { Float($0) / 10 - 12 })
        c.camera = photo
        c.noise = DenoiseModule.estimate(image)
        return c
    }()

    func assertSamePicture<M: DarktableModule>(_ module: M, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) throws {
        func render(_ module: M) throws -> ImageBuffer {
            var image = Self.image
            // As `Pipeline.plan` does.
            if let lens = module as? LensModule, !lens.hasBeenSet {
                lens.forPhoto(Self.photo, database: try XCTUnwrap(LensProfiles.shared.database)).process(&image, context: Self.context)
            } else {
                module.process(&image, context: Self.context)
            }
            return image
        }
        let ours = try M(settings: module.settings)
        let a = try render(module), b = try render(ours)
        XCTAssertEqual([a.width, a.height], [b.width, b.height], "\(M.tool) \(what)", file: file, line: line)
        XCTAssertTrue(zip(a.pixels, b.pixels).allSatisfy { $0.bitPattern == $1.bitPattern }, "\(M.tool) \(what)", file: file, line: line)
        // What the apps read, besides the picture.
        if let m = module as? ColorCalibrationModule, let n = ours as? ColorCalibrationModule {
            let a = m.whiteBalance(context: Self.context), b = n.whiteBalance(context: Self.context)
            XCTAssertTrue("\(a)" == "\(b)", "\(M.tool) \(what)", file: file, line: line)
        }
        if let m = module as? RotatePerspectiveModule, let n = ours as? RotatePerspectiveModule {
            XCTAssertEqual(m.cropMode == 0, n.cropMode == 0, file: file, line: line)
        }
    }

    /// Settings that do something, so that changing any that matters shows.
    static let edited: [any DarktableModule] = {
        var exposure = ExposureModule()
        exposure.exposure = 0.7; exposure.black = -0.01; exposure.compensateExposureBias = true
        var automatic = exposure
        automatic.mode = 1
        var ratio = SigmoidModule.smooth
        ratio.colorProcessing = SigmoidModule.ColorProcessing.rgbRatio.rawValue
        var tone = SigmoidModule.smooth
        tone.huePreservation = 40; tone.purity = 0.4
        var zones = ToneEqualizerModule()
        zones.gains = [1, 0.5, -0.5, 1, 0.3, 0, -1, -0.5, 0.2]; zones.blending = 12
        var local = LocalContrastModule()
        local.detail = 0.8
        var daylight = ColorCalibrationModule()
        daylight.temperature = 6200; daylight.x = 0.36; daylight.y = 0.37
        daylight.red = [0.9, 0.2, 0.1, 0]; daylight.green = [0.1, 0.8, 0, 0]; daylight.blue = [0, 0.1, 1.1, 0]
        var custom = daylight
        custom.illuminant = ColorCalibrationModule.Illuminant.custom.rawValue
        var gray = daylight
        gray.grey = [0.3, 0.5, 0.1, 0]
        var mixer = ColorEqualizerModule()
        mixer.saturation = [1.5, 0.5, 1, 1.2, 0.8, 1.6, 1, 0.3]
        mixer.hue = [10, -10, 0, 20, 0, -15, 5, 0]
        mixer.brightness = [1.2, 1, 0.8, 1, 1.1, 0.6, 1, 1.3]
        mixer.hueShift = 5
        var grade = ColorBalanceRGBModule()
        grade.shadows = .init(luminance: 0.1, chroma: 0.2, hue: 200); grade.midtones = .init(luminance: 0.05, chroma: 0.1, hue: 30)
        grade.highlights = .init(luminance: -0.1, chroma: 0.15, hue: 60); grade.global = .init(luminance: 0.1, chroma: 0.1, hue: 90)
        grade.chroma = .init(global: 0.1, shadows: 0.2, midtones: -0.1, highlights: 0.1)
        grade.saturation = .init(global: 0.1, shadows: -0.2, midtones: 0.1, highlights: 0.2)
        grade.brilliance = .init(global: 0.05, shadows: 0.1, midtones: 0.1, highlights: -0.1)
        grade.vibrance = 0.3; grade.contrast = 0.2; grade.hueAngle = 10
        var lens = LensModule()
        lens.camera = photo.model; lens.lens = photo.lens; lens.cropFactor = 1.5; lens.focalLength = 22; lens.aperture = 5
        lens.distance = 3; lens.scale = 1.05
        var manual = lens
        manual.tcaOverride = true; manual.tcaRed = 1.01; manual.tcaBlue = 0.98
        var turned = RotatePerspectiveModule()
        turned.rotation = 4; turned.lensShiftV = 0.1; turned.lensShiftH = -0.05; turned.shear = 0.02
        turned.cropLeft = 0.1; turned.cropRight = 0.9; turned.cropTop = 0.05; turned.cropBottom = 0.95
        var crop = CropModule()
        crop.left = 0.1; crop.top = 0.2; crop.right = 0.8; crop.bottom = 0.9
        return [exposure, automatic, ratio, tone, SigmoidModule(), zones, local, daylight, custom, gray, mixer, grade,
                DenoiseModule(), SharpenModule(), lens, manual, turned, FlipModule(), crop]
    }()

    /// Which 4-byte words of darktable's settings are whole numbers, and the values they
    /// can have there. The rest are floats.
    static let wholeNumbers: [String: [Int: ClosedRange<Int32>]] = [
        "exposure": [0: 0...1, 5: 0...1, 6: 0...1],
        "sigmoid": [4: 0...1, 13: 0...4, 14: 0...1],
        "toneequal": [15: 0...4, 16: 0...6, 17: 0...3],
        "channelmixerrgb": [24: 0...1, 25: 0...1, 26: 0...1, 27: 0...1, 28: 0...1, 29: 0...1, 30: 0...11, 31: 0...11, 32: 0...8,
                            33: 0...4, 38: 0...1, 39: 0...2, 40: 0...1],
        "colorbalancergb": [32: 0...1],
        "colorequal": [6: 0...1],
        "flip": [0: -1...7],
        "crop": [4: -1...5, 5: -1...5],
        "bilat": [0: 0...1],
        "lens": [0: 0...2, 1: 0...7, 2: 0...1, 8: 0...8, 73: 0...1, 81: 0...1, 83: 0...1],
        "ashift": [8: 0...1, 9: 0...2, 214: 0...1],
        "denoiseprofile": [14: 0...4, 99: 0...1, 100: 0...1, 101: 0...1, 102: 0...1, 103: 0...1],
    ]

    /// What only darktable uses isn't in the format, and its other lens corrections do
    /// nothing here.
    func testWhatDarktableAloneUsesIsLeftOut() throws {
        var lens = LensModule()
        for method in [0, 2] as [Int32] {
            lens.method = method
            XCTAssertEqual(lens.settings.values["distortion"], .bool(false))
        }
        var checker = ColorCalibrationModule()
        checker.checkerBoxSet = true; checker.gamut = 3; checker.saturation[0] = 1
        XCTAssertEqual(checker.settings, ColorCalibrationModule().settings)
        var curves = DenoiseModule()
        curves.darktable.radius = 3; curves.darktable.a = [1, 2, 3]
        XCTAssertEqual(curves.settings, DenoiseModule().settings)
    }

    // MARK: Errors

    func testEverySettingIsNeededAndChecked() throws {
        for type in tools { try assertSettingsAreChecked(type) }
    }

    func assertSettingsAreChecked<T: Tool>(_ type: T.Type) throws {
        let good = T().settings
        for setting in T.format {
            func assertThrows(_ value: SettingValue?, _ expected: ToolSettingsError, line: UInt = #line) {
                var bad = good
                bad.values[setting: setting.name] = value
                XCTAssertThrowsError(try T(settings: bad), "\(T.tool) \(setting.name)", line: line) {
                    XCTAssertEqual($0 as? ToolSettingsError, expected, line: line)
                }
            }
            let wrong = ToolSettingsError.wrongValue(T.tool, setting: setting.name, expected: setting.expected)
            assertThrows(nil, .missing(T.tool, setting: setting.name))
            for value in [.null, .list([]), .number(.nan), .number(.infinity), .number(1e300)] as [SettingValue] { assertThrows(value, wrong) }
            switch good.values[setting: setting.name] {
            case .bool, .text: assertThrows(.number(1), wrong)
            default: assertThrows(.text("1"), wrong); assertThrows(.bool(true), wrong)
            }
            if !setting.choices.isEmpty { assertThrows(.text("Something else"), wrong) }
        }
        var extra = good
        extra.values["swirl"] = .number(1)
        XCTAssertThrowsError(try T(settings: extra)) { XCTAssertEqual($0 as? ToolSettingsError, .unknown(T.tool, setting: "swirl")) }
    }

    func testCropsRatioIsChecked() throws {
        for ratio in ["3", "3:", ":2", "3:0", "-3:2", "3:2:1", "a:b", "Free", ""] {
            var settings = CropModule().settings
            settings.values["aspect_ratio"] = .text(ratio)
            XCTAssertThrowsError(try CropModule(settings: settings), ratio)
        }
    }

    func testErrorsSayWhatsWrong() {
        var settings = ColorBalanceRGBModule().settings
        func message() -> String {
            do { _ = try ColorBalanceRGBModule(settings: settings); return "" } catch { return "\(error)" }
        }
        settings.values[setting: "shadows.hue"] = .text("blue")
        XCTAssertEqual(message(), "color_grading settings are damaged: shadows.hue isn't a number")
        settings.values["shadows"] = .number(3)
        XCTAssertTrue(message().hasPrefix("color_grading settings are damaged: shadows."), message())
        settings = ToolSettings(version: 2)
        XCTAssertEqual(message(), "color_grading settings are from a newer Lightmill (version 2; this one reads up to 1)")
    }

    // MARK: Versions

    /// A tool whose version 1 had its strength in percent, by another name.
    struct Grain: Tool {
        static let displayName = "Grain"
        static let tool = ToolID(rawValue: "grain")
        static let format: [ToolSetting<Self>] = [.number("strength", \.strength), .number("size", \.size)]
        static let upgrades: [SettingsUpgrade] = [{ values in
            guard case .number(let percent)? = values.removeValue(forKey: "amount") else { throw ToolSettingsError.missing(tool, setting: "amount") }
            values["strength"] = .number(percent / 100)
            values["size"] = .number(2)
        }]
        var strength: Float = 0, size: Float = 1
        func process(_ image: inout ImageBuffer, context: RenderContext) {}
    }

    func testAnOlderVersionIsUpgraded() throws {
        XCTAssertEqual(Grain.settingsVersion, 2)
        let old = try JSONDecoder().decode(ToolSettings.self, from: Data(#"{"version":1,"amount":50}"#.utf8))
        let grain = try Grain(settings: old)
        XCTAssertEqual(grain, Grain(strength: 0.5, size: 2))
        XCTAssertEqual(grain.settings, ToolSettings(version: 2, values: ["strength": .number(0.5), "size": .number(2)]))
        try assertRoundTrip(Grain.self, grain.settings)
        // The newest version isn't upgraded, and an older one missing something says so.
        XCTAssertThrowsError(try Grain(settings: ToolSettings(version: 2, values: ["amount": .number(50)])))
        XCTAssertThrowsError(try Grain(settings: ToolSettings(version: 1))) { XCTAssertEqual($0 as? ToolSettingsError, .missing(Grain.tool, setting: "amount")) }
    }

    func testANewerVersionIsKeptButNotRead() throws {
        for type in tools {
            let json = #"{"version":\#(type.settingsVersion + 1),"exposure":{"by_zone":[1,2]},"new":null}"#
            let newer = try JSONDecoder().decode(ToolSettings.self, from: Data(json.utf8))
            XCTAssertThrowsError(try type.init(settings: newer)) {
                XCTAssertEqual($0 as? ToolSettingsError, .newerVersion(type.tool, found: type.settingsVersion + 1, supported: type.settingsVersion))
            }
            XCTAssertEqual(try JSONDecoder().decode(ToolSettings.self, from: JSONEncoder().encode(newer)), newer)
        }
    }

    // MARK: Control ids

    /// Every id a control had until alpha 4 still finds it.
    func testOldControlIDsStillWork() {
        let old = """
        exposure.exposure exposure.black sigmoid.contrast sigmoid.skew sigmoid.hue \
        toneequal.zone0 toneequal.zone1 toneequal.zone2 toneequal.zone3 toneequal.zone4 toneequal.zone5 toneequal.zone6 toneequal.zone7 \
        toneequal.zone8 toneequal.blending toneequal.feathering toneequal.exposureBoost toneequal.contrastBoost bilat.detail \
        channelmixerrgb.temperature channelmixerrgb.tint \
        colorequal.hue0 colorequal.saturation0 colorequal.brightness0 colorequal.hue1 colorequal.saturation1 colorequal.brightness1 \
        colorequal.hue2 colorequal.saturation2 colorequal.brightness2 colorequal.hue3 colorequal.saturation3 colorequal.brightness3 \
        colorequal.hue4 colorequal.saturation4 colorequal.brightness4 colorequal.hue5 colorequal.saturation5 colorequal.brightness5 \
        colorequal.hue6 colorequal.saturation6 colorequal.brightness6 colorequal.hue7 colorequal.saturation7 colorequal.brightness7 \
        colorbalancergb.shadowsHue colorbalancergb.shadowsChroma colorbalancergb.midtonesHue colorbalancergb.midtonesChroma \
        colorbalancergb.highlightsHue colorbalancergb.highlightsChroma colorbalancergb.vibrance colorbalancergb.chroma \
        colorbalancergb.saturation colorbalancergb.contrast colorbalancergb.hueAngle colorbalancergb.shadowsLuminance \
        colorbalancergb.midtonesLuminance colorbalancergb.highlightsLuminance colorbalancergb.shadowsSaturation \
        colorbalancergb.highlightsSaturation denoiseprofile.luminance denoiseprofile.color sharpen.amount sharpen.radius sharpen.threshold
        """.split(separator: " ").map(String.init)
        // The catalog had these controls, in this order.
        XCTAssertEqual(old.map { EditControls.control($0)?.id }, EditControls.all.prefix(old.count).map(\.id))
        for control in EditControls.all { XCTAssertEqual(EditControls.control(control.id)?.id, control.id) }
        XCTAssertNil(EditControls.control("sigmoid.nothing"))
    }

    // MARK: Helpers

    /// The same numbers every time, on every platform.
    struct Numbers: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            // SplitMix64 (Steele, Lea & Flood 2014).
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        /// Any finite float.
        mutating func float() -> Float {
            while true {
                let f = Float(bitPattern: UInt32(truncatingIfNeeded: next()))
                if f.isFinite { return f }
            }
        }
    }
}
