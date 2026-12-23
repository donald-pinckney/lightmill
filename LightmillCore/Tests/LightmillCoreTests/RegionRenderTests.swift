import XCTest
import LightmillTestSupport
@testable import LightmillCore

/// True zoom: a region rendered on its own matches the same pixels of a whole render.
final class RegionRenderTests: XCTestCase {
    /// Texture and hard edges, so the tone equalizer's guided filter has something to do.
    static func source(width: Int = 150, height: Int = 100) -> ImageBuffer {
        var img = ImageBuffer(width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let fx = Float(x) / Float(width), fy = Float(y) / Float(height)
                var l = 0.02 + 0.6 * fx * fy + 0.05 * sinf(Float(x) * 0.9) * cosf(Float(y) * 0.7)
                if (x / 17 + y / 13) % 2 == 0 { l *= 3 }   // blocks with sharp edges
                img.setRGB(x, y, SIMD3(l * 1.1, l, l * 0.8))
            }
        }
        return img
    }

    func edit(orientation: Int32, crop: (Float, Float, Float, Float)?, localContrast: Bool = false,
              straighten: RotatePerspectiveModule? = nil, lens: LensModule? = nil) -> EditGraph {
        var h = EditGraph.defaults(isRaw: true)
        h.update(FlipModule(orientation: orientation))
        if let straighten { h.update(straighten) }
        if let lens { h.update(lens) }
        var te = ToneEqualizerModule()
        te.gains = [1, 0.8, 0.5, 0.2, 0, -0.3, -0.6, -0.8, -1]
        te.blending = 12
        te.details = 4
        te.iterations = 2
        h.update(te)
        if localContrast {
            var lc = LocalContrastModule()
            lc.detail = 0.8
            h.update(lc)
        }
        if let crop {
            var c = CropModule()
            (c.left, c.top, c.right, c.bottom) = crop
            h.update(c)
        }
        return h
    }

    func assertRegionMatchesWhole(orientation: Int32, crop: (Float, Float, Float, Float)?,
                                  pixels: (x: Int, y: Int, w: Int, h: Int), localContrast: Bool = false,
                                  tones: HighlightsShadowsModule? = nil, straighten: RotatePerspectiveModule? = nil, lens: LensModule? = nil,
                                  size: (Int, Int) = (150, 100), tolerance: Float = 1e-4,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        var graph = edit(orientation: orientation, crop: crop, localContrast: localContrast, straighten: straighten, lens: lens)
        if let tones { graph.update(tones) }
        try assertRegionMatchesWhole(graph, pixels: pixels, size: size, tolerance: tolerance, file: file, line: line)
    }

    @discardableResult
    func assertRegionMatchesWhole(_ graph: EditGraph, pixels: (x: Int, y: Int, w: Int, h: Int), size: (Int, Int), tolerance: Float,
                                  file: StaticString = #filePath, line: UInt = #line) throws -> PreparedRegion {
        let src = Self.source(width: size.0, height: size.1)
        // The photo's noise, as the decoder measures it (raws are denoised by default).
        let context = RenderContext().with { $0.noise = DenoiseModule.estimate(src) }
        let whole = Pipeline.render(src, graph: graph, context: context).image
        let size = RegionRender.outputSize(sourceWidth: src.width, sourceHeight: src.height, graph: graph,
                                           context: context)
        XCTAssertEqual(size.width, whole.width, file: file, line: line)
        XCTAssertEqual(size.height, whole.height, file: file, line: line)

        let region = NormalizedRect(x: Double(pixels.x) / Double(whole.width), y: Double(pixels.y) / Double(whole.height),
                                    width: Double(pixels.w) / Double(whole.width), height: Double(pixels.h) / Double(whole.height))
        let prepared = try XCTUnwrap(RegionRender.prepare(source: src, graph: graph, context: context,
                                                          region: region, scale: 1), file: file, line: line)
        let part = Pipeline.render(prepared.image, warp: prepared.warp, graph: prepared.graph, context: prepared.context).image
        let ox = Int((prepared.inner.x * Double(part.width)).rounded())
        let oy = Int((prepared.inner.y * Double(part.height)).rounded())
        XCTAssertEqual(Int((prepared.inner.width * Double(part.width)).rounded()), pixels.w, file: file, line: line)
        XCTAssertEqual(Int((prepared.inner.height * Double(part.height)).rounded()), pixels.h, file: file, line: line)

        var worst: Float = 0
        for y in 0..<pixels.h {
            for x in 0..<pixels.w {
                let a = whole.rgb(pixels.x + x, pixels.y + y), b = part.rgb(ox + x, oy + y)
                worst = max(worst, (a - b).max(), (b - a).max())
            }
        }
        XCTAssertLessThan(worst, tolerance, "largest difference \(worst)", file: file, line: line)
        return prepared
    }

    /// Straightened (rotation and perspective, cropped to the photo), with orientation and a
    /// crop on top: the region is warped as it's cut out, the same as the whole render.
    func testRegionOfAStraightenedPhoto() throws {
        var m = RotatePerspectiveModule()
        m.rotation = 3.5; m.lensShiftV = 0.08; m.lensShiftH = -0.04
        m = m.autoCropped(width: 150, height: 100)
        try assertRegionMatchesWhole(orientation: 0, crop: nil, pixels: (30, 20, 50, 40), straighten: m, tolerance: 1e-3)
        try assertRegionMatchesWhole(orientation: 6, crop: (0.1, 0.05, 0.9, 0.8), pixels: (11, 17, 40, 50), straighten: m,
                                     tolerance: 1e-3)
        // Off: the source is cut out as before.
        var off = m; off.rotation = 0; off.lensShiftV = 0; off.lensShiftH = 0
        off.cropLeft = 0; off.cropTop = 0; off.cropRight = 1; off.cropBottom = 1
        try assertRegionMatchesWhole(orientation: 0, crop: nil, pixels: (30, 20, 50, 40), straighten: off)
    }

    /// Lens correction (distortion, TCA and vignetting, each channel from its own place)
    /// and straightening after it: the region matches the whole render.
    func testRegionWithLensCorrection() throws {
        let db = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
        LensProfiles.shared.database = db
        defer { LensProfiles.shared.database = nil }
        var lens = try XCTUnwrap(LensModule(camera: CameraInfo(make: "Testco", model: "Testco Mirrorless 1",
                                                               lens: "Testco TM 20-60mm F4 Zoom", focalLength: 24, aperture: 5),
                                              width: 150, height: 100, database: db))
        lens.scale = 1.05
        try assertRegionMatchesWhole(orientation: 0, crop: nil, pixels: (20, 15, 60, 40), lens: lens, tolerance: 1e-3)
        var m = RotatePerspectiveModule()
        m.rotation = -2.5
        m = m.autoCropped(width: 150, height: 100)
        try assertRegionMatchesWhole(orientation: 6, crop: (0.1, 0.05, 0.9, 0.8), pixels: (11, 17, 40, 50), straighten: m,
                                     lens: lens, tolerance: 1e-3)
    }

    /// Local contrast's pyramid: the region snaps to its coarsest grid and has margin
    /// for its filters, so a zoomed-in view matches the whole render closely.
    func testRegionWithLocalContrast() throws {
        try assertRegionMatchesWhole(orientation: 0, crop: nil, pixels: (180, 130, 90, 60), localContrast: true,
                                     size: (480, 320), tolerance: 2e-3)
        // A crop whose corner is off local contrast's grid (13, 37 px), region inside it.
        try assertRegionMatchesWhole(orientation: 6, crop: (0.04, 0.077, 0.9, 0.95), pixels: (101, 77, 60, 40),
                                     localContrast: true, size: (480, 320))
    }

    /// Highlights & Shadows runs before Crop, so its pyramid starts at the photo's corner, and
    /// Local Contrast's at the crop's: a region has both.
    func testRegionWithHighlightsAndShadows() throws {
        let tones = HighlightsShadowsTests.tones(-1, 1, 0.5, -0.5)
        for localContrast in [false, true] {
            try assertRegionMatchesWhole(orientation: 0, crop: nil, pixels: (180, 130, 90, 60), localContrast: localContrast, tones: tones,
                                         size: (480, 320), tolerance: 2e-3)
            // A crop whose corner is on neither grid.
            for orientation: Int32 in [0, 6] {
                try assertRegionMatchesWhole(orientation: orientation, crop: (0.27, 0.153, 0.93, 0.95), pixels: (101, 77, 60, 40),
                                             localContrast: localContrast, tones: tones, size: (480, 320), tolerance: 2e-3)
            }
            var m = RotatePerspectiveModule()
            m.rotation = 3.5; m.lensShiftV = 0.08
            m = m.autoCropped(width: 480, height: 320)
            for crop in [nil, (0.27, 0.153, 0.93, 0.95)] as [(Float, Float, Float, Float)?] {
                try assertRegionMatchesWhole(orientation: 0, crop: crop, pixels: (101, 77, 60, 40), localContrast: localContrast, tones: tones,
                                             straighten: m, size: (480, 320), tolerance: 2e-3)
            }
        }
    }

    /// Far from the photo's corner, the region is cut out on one grid and cropped to the other.
    /// The photo is long, so that the filters don't reach the corner from there.
    func testRegionOnBothGrids() throws {
        var local = LocalContrastModule(), crop = CropModule()
        local.detail = 0.8
        (crop.left, crop.top, crop.right, crop.bottom) = (0.04, 0.04, 0.97, 0.97)
        let tones = HighlightsShadowsTests.tones(-1, 1)
        for tools in [[tones], [local], [tones, local]] as [[any Tool]] {
            let graph = TestGraphs.graph([TestGraphs.bright, crop, SigmoidModule.smooth] + tools)
            let wide = try assertRegionMatchesWhole(graph, pixels: (900, 60, 50, 50), size: (1024, 200), tolerance: 1e-4)
            XCTAssertLessThan(wide.image.width, 1000, "it isn't cut out from the photo's corner")
            let tall = try assertRegionMatchesWhole(graph, pixels: (60, 900, 50, 50), size: (200, 1024), tolerance: 1e-4)
            XCTAssertLessThan(tall.image.height, 1000)
        }
    }

    func testRegionMatchesWholeRender() throws {
        try assertRegionMatchesWhole(orientation: 0, crop: nil, pixels: (40, 30, 50, 35))
    }

    func testRegionThroughRotationAndCrop() throws {
        // Rotated 90° (transposed and flipped), then cropped.
        for orientation: Int32 in [5, 6, 3] {
            try assertRegionMatchesWhole(orientation: orientation, crop: (0.1, 0.15, 0.85, 0.9), pixels: (12, 20, 30, 25))
        }
    }

    func testRegionAtTheEdgeOfThePhoto() throws {
        try assertRegionMatchesWhole(orientation: 6, crop: (0.05, 0.05, 0.95, 0.95), pixels: (0, 0, 20, 30))
    }

    /// Without the margin the filter sees different neighbours, and the test notices.
    func testMarginIsNeeded() {
        let te = edit(orientation: 0, crop: nil).settings(ToneEqualizerModule.self)
        XCTAssertGreaterThan(te.reach(longEdge: 150), 30)
    }

    /// At a reduced scale the region still lines up with a downscaled whole render.
    func testRegionAtReducedScale() throws {
        let src = Self.source(width: 300, height: 200)
        let graph = edit(orientation: 6, crop: nil)
        let region = NormalizedRect(x: 0.25, y: 0.3, width: 0.5, height: 0.4)
        let noise = DenoiseModule.estimate(src)
        let prepared = try XCTUnwrap(RegionRender.prepare(source: src, graph: graph, context: RenderContext().with { $0.noise = noise },
                                                          region: region, scale: 0.5))
        XCTAssertEqual(prepared.context.scale, 0.5, accuracy: 0.02)
        XCTAssertEqual(prepared.context.wholeImageLongEdge ?? 0, 150, accuracy: 3)
        let part = Pipeline.render(prepared.image, warp: prepared.warp, graph: prepared.graph, context: prepared.context).image
        let half = Pipeline.render(src.resampled(maxEdge: 150), graph: graph,
                                   context: RenderContext(scale: 0.5).with { $0.noise = noise }).image

        var total: Float = 0, count = 0
        let iw = Int(prepared.inner.width * Double(part.width)), ih = Int(prepared.inner.height * Double(part.height))
        let ox = Int(prepared.inner.x * Double(part.width)), oy = Int(prepared.inner.y * Double(part.height))
        let hx = Int(region.x * Double(half.width)), hy = Int(region.y * Double(half.height))
        for y in 0..<min(ih, half.height - hy) {
            for x in 0..<min(iw, half.width - hx) {
                total += abs((part.rgb(ox + x, oy + y) - half.rgb(hx + x, hy + y)).sum()) / 3
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 1000)
        // The two are resampled on different grids, and sharpening (on by default for raws)
        // amplifies that, so they only roughly agree pixel by pixel.
        XCTAssertLessThan(total / Float(count), 0.05)
    }
}

extension RegionRenderTests {
    /// Moving a slider keeps the layout, so the cut-out source can be reused while editing;
    /// rotating or cropping changes it.
    func testLayoutDependsOnlyOnGeometry() {
        let region = NormalizedRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3)
        func layout(_ h: EditGraph) -> RegionRender.Layout? {
            // Big enough that the filters' margins (denoise's reaches 62 px) leave room.
            RegionRender.layout(sourceWidth: 600, sourceHeight: 400, graph: h, context: RenderContext(), region: region, scale: 0.7)
        }
        var a = edit(orientation: 6, crop: nil)
        let before = layout(a)
        var e = ExposureModule()
        e.exposure = 2
        a.update(e)
        XCTAssertEqual(layout(a), before)
        XCTAssertNotEqual(layout(edit(orientation: 3, crop: nil)), before)
        XCTAssertNotEqual(layout(edit(orientation: 6, crop: (0.1, 0.1, 0.9, 0.9))), before)
    }
}
