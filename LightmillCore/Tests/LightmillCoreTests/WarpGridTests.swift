import XCTest
@testable import LightmillCore

/// The coarse grid the GPU interpolates a warp from is as good as the warp itself.
final class WarpGridTests: XCTestCase {
    override func tearDown() { LensProfiles.shared.database = nil }

    func lens() throws -> LensModule {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
        var m = LensModule()
        (m.camera, m.cropFactor, m.lens, m.focalLength, m.aperture) = ("Testco Mirrorless 1", 1.5, "Testco TM 20-60mm F4 Zoom", 22, 4)
        XCTAssertNotNil(m.correction())
        return m
    }

    /// Warps that follow one another, as the one step they're run as.
    static func joined(_ modules: [any DarktableModule]) -> PipelineStep? {
        let steps = modules.map { PipelineStep(instance: ModuleInstanceID(operation: type(of: $0).operation), module: $0, opacity: nil) }
        return steps.dropFirst().reduce(steps.first) { first, next in first.flatMap { WarpChain.joining($0, next) } }
    }

    /// The furthest a channel is off, in pixels, and the gain.
    func worst(_ modules: [any DarktableModule], width: Int, height: Int) throws -> (pixels: Double, gain: Float) {
        guard case .warp(let warp)? = Self.joined(modules)?.geometry(inputWidth: width, inputHeight: height, context: RenderContext()) else {
            throw XCTSkip("no warp")
        }
        let grid = WarpGrid(warp)
        var pixels = 0.0, gain: Float = 0
        // Every pixel in the middle (where distortion bends the most sharply), some elsewhere,
        // and the far corner.
        let xs = Set(stride(from: 0, to: warp.width, by: 37)).union((warp.width / 2 - 20)..<(warp.width / 2 + 20)).union([warp.width - 1])
        let ys = Set(stride(from: 0, to: warp.height, by: 41)).union((warp.height / 2 - 20)..<(warp.height / 2 + 20)).union([warp.height - 1])
        for y in ys {
            for x in xs {
                let a = warp.sample(Double(x), Double(y)), b = grid.sample(x, y)
                for (p, q) in [(a.red, b.red), (a.green, b.green), (a.blue, b.blue)] { pixels = max(pixels, abs(p.x - q.x), abs(p.y - q.y)) }
                gain = max(gain, abs(a.gain - b.gain) / a.gain)
            }
        }
        return (pixels, gain)
    }

    func testTheGridIsWithinAFewThousandthsOfAPixel() throws {
        var turned = RotatePerspectiveModule()
        turned.rotation = 45
        var keystone = RotatePerspectiveModule()
        keystone.rotation = -7; keystone.lensShiftV = 0.5; keystone.lensShiftH = -0.5
        for (name, modules) in [("turned 45°", [turned]), ("strong perspective", [keystone]),
                                ("lens", [try lens()]), ("lens and perspective", [try lens(), keystone])] as [(String, [any DarktableModule])] {
            for (w, h) in [(300, 200), (2048, 1365), (6016, 4016)] {
                let worst = try worst(modules, width: w, height: h)
                print("WarpGrid \(name) \(w)×\(h): \(worst.pixels) px, gain \(worst.gain)")
                XCTAssertLessThan(worst.pixels, 0.005, "\(name) at \(w)×\(h)")
                XCTAssertLessThan(worst.gain, 1e-4, "\(name) at \(w)×\(h)")
            }
        }
    }

    /// The renderer keeps what it made of a step for as long as the step's key is the same.
    func testStepsHaveTheSameKeyOnlyWithTheSameSettings() throws {
        func key(_ module: any EditModule) -> Int {
            PipelinePlan(steps: [PipelineStep(instance: ModuleInstanceID(operation: "any"), module: module, opacity: nil)], notes: []).keys(photo: 0)[.output]!
        }
        func chain(_ modules: [any DarktableModule]) -> any EditModule {
            Self.joined(modules)!.module
        }
        var turned = RotatePerspectiveModule(), more = turned
        turned.rotation = 3; more.rotation = 3.01
        let lens = try lens()
        var other = lens
        other.focalLength = 35
        XCTAssertEqual(key(chain([lens, turned])), key(chain([lens, turned])))
        XCTAssertNotEqual(key(chain([lens, turned])), key(chain([lens, more])))
        XCTAssertNotEqual(key(chain([lens, turned])), key(chain([other, turned])))
        XCTAssertNotEqual(key(chain([lens, turned])), key(turned))
        XCTAssertNotEqual(key(ExposureModule()), key(SharpenModule()))
        // The same settings with another profile, as after an update of the profiles.
        var profile = try XCTUnwrap(lens.correction())
        var before = WarpChain(), after = WarpChain()
        before.parts = [.init(warp: .lens(lens, profile), node: "lens_correction")]
        profile.centerX += 0.01
        after.parts = [.init(warp: .lens(lens, profile), node: "lens_correction")]
        XCTAssertNotEqual(key(before), key(after))
    }

    func testRedAndBlueAreOnlySplitByALens() throws {
        var turned = RotatePerspectiveModule()
        turned.rotation = 3
        let turn = PipelineStep(instance: ModuleInstanceID(operation: "ashift"), module: turned, opacity: nil)
        let correct = PipelineStep(instance: ModuleInstanceID(operation: "lens"), module: try lens(), opacity: nil)
        for (step, splits) in [(turn, false), (correct, true)] {
            guard case .warp(let warp)? = step.geometry(inputWidth: 300, inputHeight: 200, context: RenderContext()) else { return XCTFail() }
            XCTAssertEqual(WarpGrid(warp).splitsColors, splits)
        }
    }

    /// A photo without a profile, an unturned one, or an uncropped one stays as it is.
    func testGeometryThatDoesNothing() {
        for module in [LensModule(), RotatePerspectiveModule(), CropModule(), FlipModule()] as [any DarktableModule] {
            let step = PipelineStep(instance: ModuleInstanceID(operation: type(of: module).operation), module: module, opacity: nil)
            guard case .nothing? = step.geometry(inputWidth: 30, inputHeight: 20, context: RenderContext()) else {
                XCTFail("\(type(of: module))"); continue
            }
        }
        // Blended with its input, it isn't only geometry.
        XCTAssertNil(PipelineStep(instance: ModuleInstanceID(operation: "flip"), module: FlipModule(orientation: 3), opacity: 0.5)
            .geometry(inputWidth: 30, inputHeight: 20, context: RenderContext()))
        XCTAssertNil(PipelineStep(instance: ModuleInstanceID(operation: "exposure"), module: ExposureModule(), opacity: nil)
            .geometry(inputWidth: 30, inputHeight: 20, context: RenderContext()))
    }
}
