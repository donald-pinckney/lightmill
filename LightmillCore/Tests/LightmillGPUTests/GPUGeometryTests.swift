import XCTest
import LightmillCore
@testable import LightmillGPU

/// Orientation, crop, lens correction and perspective on the GPU against the CPU reference.
final class GPUGeometryTests: XCTestCase {
    static let backend: GPUBackend? = GPUBackends.makeDefault()
    var renderer: GPURenderer!

    override func setUpWithError() throws {
        guard let backend = Self.backend else { throw XCTSkip("no GPU backend on this machine") }
        renderer = GPURenderer(backend: backend)
        LensProfiles.shared.database = try LensDatabase(xml: [Data(Self.xml.utf8)])
    }

    override func tearDown() { LensProfiles.shared.database = nil }

    /// A made-up lens with everything: distortion, chromatic aberration and vignetting.
    static let xml = """
    <lensdatabase version="2">
        <mount><name>Test M</name></mount>
        <camera><maker>Testco</maker><model>Testco 1</model><mount>Test M</mount><cropfactor>1.5</cropfactor></camera>
        <lens>
            <maker>Testco</maker><model>Testco 20mm F4</model><mount>Test M</mount><cropfactor>1.5</cropfactor>
            <calibration>
                <distortion model="ptlens" focal="20" a="0.01" b="-0.05" c="0.02"/>
                <tca model="linear" focal="20" kr="1.002" kb="0.998"/>
                <vignetting model="pa" focal="20" aperture="4" distance="1000" k1="-0.4" k2="0.1" k3="0"/>
            </calibration>
        </lens>
    </lensdatabase>
    """

    func lens() -> LensModule {
        var m = LensModule()
        (m.camera, m.cropFactor, m.lens, m.focalLength, m.aperture) = ("Testco 1", 1.5, "Testco 20mm F4", 20, 4)
        XCTAssertNotNil(m.correction())
        return m
    }

    /// Fine texture and hard edges, bright and dark, where a sample in the wrong place shows.
    func image(width: Int = 331, height: Int = 217) -> ImageBuffer {
        var img = ImageBuffer(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                var l = 0.2 + 0.1 * sinf(Float(x) * 0.9) * cosf(Float(y) * 0.7)
                if (x / 17 + y / 13) % 2 == 0 { l *= 4 }
                img.setRGB(x, y, SIMD3(l * 1.1, l, l * 0.8 + 0.001 * Float(x)))
            }
        }
        return img
    }

    /// GPU geometry is held to 1 part in 10,000 (of white, or of the value where it's
    /// brighter), but for one value in 5,000, held to 1 part in 20: where a sample falls
    /// exactly on a pixel (along the middle row and column of a photo with an odd size), the
    /// CPU's bicubic can jump, because the neighbours whose range it's kept within change
    /// there. So the least rounding difference shows.
    func assertMatches(_ modules: [any DarktableModule], exactly: Bool = false, file: StaticString = #filePath, line: UInt = #line) throws {
        // Tone mapping off, so the geometry is all there is.
        var h = EditHistory(items: [], order: .v50)
        for m in modules { h.record(m.historyItem()) }
        h.record(SigmoidModule().historyItem(enabled: false))
        let src = image()
        let gpu = try renderer.render(src, graph: EditGraph(darktable: h, isRaw: true)).image, cpu = Pipeline.render(src, graph: EditGraph(darktable: h, isRaw: true)).image
        XCTAssertEqual(renderer.lastStats.cpuSteps, 0, file: file, line: line)
        XCTAssertEqual(gpu.width, cpu.width, file: file, line: line)
        XCTAssertEqual(gpu.height, cpu.height, file: file, line: line)
        let off = zip(gpu.pixels, cpu.pixels).map { abs($0 - $1) / max(1, abs($1)) }
        XCTAssertLessThanOrEqual(off.filter { $0 > (exactly ? 0 : 1e-4) }.count, exactly ? 0 : off.count / 5_000, file: file, line: line)
        XCTAssertLessThanOrEqual(off.max() ?? 0, 0.05, file: file, line: line)
    }

    func turn(_ degrees: Float, v: Float = 0, h: Float = 0, cropped: Bool = true) -> RotatePerspectiveModule {
        var m = RotatePerspectiveModule()
        m.rotation = degrees; m.lensShiftV = v; m.lensShiftH = h
        return cropped ? m.autoCropped(width: 331, height: 217) : m
    }

    func testOrientationAndCropAreExact() throws {
        for o in Int32(0)..<8 { try assertMatches([FlipModule(orientation: o)], exactly: true) }
        var crop = CropModule()
        crop.left = 0.11; crop.top = 0.23; crop.right = 0.87; crop.bottom = 0.71
        try assertMatches([crop], exactly: true)
        try assertMatches([FlipModule(orientation: 6), crop], exactly: true)
    }

    func testStraightenAndPerspective() throws {
        try assertMatches([turn(0.3)])
        try assertMatches([turn(-12, v: 0.2, h: -0.1)])
        // Uncropped, the corners past the photo are empty and the picture is bigger.
        try assertMatches([turn(30, cropped: false)])
        try assertMatches([turn(45, v: 0.5, h: 0.5, cropped: false)])
    }

    func testLensCorrection() throws {
        try assertMatches([lens()])
        try assertMatches([lens(), turn(4, v: 0.1)])
    }

    /// The whole develop, geometry included, goes up once and comes back once, and the
    /// picture is the CPU's.
    func testAWholeEditStaysOnTheGPU() throws {
        var h = EditGraph.defaults(isRaw: true)
        h.update(FlipModule(orientation: 6))
        h.update(lens())
        h.update(turn(-3))
        var crop = CropModule()
        crop.left = 0.1; crop.bottom = 0.9
        h.update(crop)
        let src = image()
        let gpu = try renderer.render(src, graph: h).image, cpu = Pipeline.render(src, graph: h).image
        XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
        XCTAssertEqual(renderer.lastStats.transfers, 2)
        XCTAssertEqual(gpu.width, cpu.width)
        XCTAssertEqual(gpu.height, cpu.height)
        let a = OutputEncoder.rgba8(gpu, space: .sRGB), b = OutputEncoder.rgba8(cpu, space: .sRGB)
        XCTAssertLessThanOrEqual(zip(a, b).map { abs(Int($0) - Int($1)) }.max() ?? 0, 1)
    }

    /// Two warps with something between them (darktable lets edits be ordered so): each
    /// keeps its own grid.
    func testTwoSeparateWarps() throws {
        try assertMatches([turn(5), FlipModule(orientation: 5), lens()])
        var h = EditHistory(items: [], order: .v50)
        h.record(turn(5).historyItem())
        h.record(turn(-9).historyItem(multiPriority: 1))
        h.record(SigmoidModule().historyItem(enabled: false))
        let src = image()
        let gpu = try renderer.render(src, graph: EditGraph(darktable: h, isRaw: true)).image, cpu = Pipeline.render(src, graph: EditGraph(darktable: h, isRaw: true)).image
        XCTAssertLessThan(zip(gpu.pixels, cpu.pixels).map { abs($0 - $1) }.max() ?? 1, 3e-3)
    }

    /// Straightening changes the picture's size with every step; the buffers stay.
    func testTheDialReusesItsBuffers() throws {
        let src = image()
        func step(_ degrees: Float) throws -> GPUFrame {
            var h = EditGraph.defaults(isRaw: true)
            h.update(turn(degrees))
            let out = try renderer.renderDisplay(src, graph: h, space: .sRGB, sourceKey: "p")
            return try renderer.frame(width: out.width, height: out.height)
        }
        let first = try step(1)
        for degrees: Float in [2, 5, 11, 3, 0] { XCTAssertTrue(try step(degrees) === first) }
    }

    /// Zoomed in on a corrected, straightened photo: the cut-out is warped on the GPU like
    /// the CPU warps it.
    func testAWarpedRegion() throws {
        var h = EditGraph.defaults(isRaw: true)
        h.update(lens())
        h.update(turn(3))
        let src = image()
        for scale in [1, 0.6] {
            let region = try XCTUnwrap(RegionRender.prepare(source: src, graph: h, context: RenderContext(),
                                                            region: NormalizedRect(x: 0.3, y: 0.3, width: 0.4, height: 0.3), scale: scale))
            XCTAssertNotNil(region.warp)
            let gpu = try renderer.renderDisplay(region.image, warp: region.warp, graph: region.graph, context: region.context,
                                                 space: .sRGB, sourceKey: "region \(scale)")
            XCTAssertEqual(renderer.lastStats.cpuSteps, 0)
            let cpu = OutputEncoder.rgba8(Pipeline.render(region.image, warp: region.warp, graph: region.graph,
                                                          context: region.context).image, space: .sRGB)
            XCTAssertEqual(gpu.rgba.count, cpu.count)
            XCTAssertLessThanOrEqual(zip(gpu.rgba, cpu).map { abs(Int($0) - Int($1)) }.max() ?? 0, 1)
        }
    }
}
