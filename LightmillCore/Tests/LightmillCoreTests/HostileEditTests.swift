@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// Whatever numbers an edit has, it renders (#142): whole, zoomed in, and as a file.
final class HostileEditTests: XCTestCase {
    override func setUpWithError() throws {
        LensProfiles.shared.database = try LensDatabase(xml: [Data(LensCorrectionTests.xml.utf8)])
    }
    override func tearDown() { LensProfiles.shared.database = nil }

    static let source = sampleImage(width: 20, height: 14)
    static let context = ToolFormatTests.context
    static let region = NormalizedRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5)
    static let tools = HostileEdits.tools(lens: ToolFormatTests.edited.compactMap { $0 as? LensModule }.first!)

    func check(_ graph: EditGraph, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let source = Self.source, context = Self.context, plan = Pipeline.plan(graph, for: context)
        let image = Pipeline.render(source, plan: plan, context: context).image
        let size = RegionRender.outputSize(sourceWidth: source.width, sourceHeight: source.height, graph: graph, context: context)
        XCTAssertEqual([image.width, image.height], [size.width, size.height], what, file: file, line: line)
        XCTAssertLessThanOrEqual(max(image.width, image.height), 3 * source.width, what, file: file, line: line)
        XCTAssertEqual(OutputEncoder.rgba8(image).count, 4 * image.pixelCount, what, file: file, line: line)
        XCTAssertEqual(OutputEncoder.rgb16BigEndian(image).count, 6 * image.pixelCount, what, file: file, line: line)
        guard let piece = RegionRender.prepare(source: source, graph: graph, context: context, region: Self.region, scale: 1) else {
            return XCTFail("no piece: \(what)", file: file, line: line)
        }
        _ = OutputEncoder.rgba8(Pipeline.render(piece).image)
    }

    func testEverySettingOfEveryTool() {
        let edits = HostileEdits.each(of: Self.tools)
        XCTAssertGreaterThan(edits.count, 1000)
        for (name, graph) in edits { check(graph, name) }
    }

    func testAnySettings() {
        var random = SeededRandom(142)
        for trial in 0..<500 { check(HostileEdits.random(of: Self.tools, &random), "trial \(trial)") }
    }

    /// Denoise after such an Exposure, which its picture's noise is worked out through.
    func testDenoiseAfterAnyExposure() {
        for (name, given) in HostileEdits.each(of: [ExposureModule(), DenoiseModule()]) {
            var graph = given
            graph.rewire(["exposure", "denoise"])
            check(graph, name)
        }
    }

    /// Zoomed into a photo that's large enough for a small copy (`GPUGraphTests` has them all).
    func testAnySettingsWithASmallCopy() {
        var random = SeededRandom(143), copies = 0
        let source = sampleImage(width: 600, height: 12), context = Self.context
        for trial in 0..<60 {
            let graph = HostileEdits.random(of: Self.tools, &random)
            guard let piece = RegionRender.prepare(source: source, graph: graph, plan: Pipeline.plan(graph, for: context), context: context, region: Self.region, scale: 1, longest: 400) else {
                XCTFail("no piece: trial \(trial)"); continue
            }
            if piece.small != nil { copies += 1 }
            _ = OutputEncoder.rgba8(Pipeline.render(piece).image)
        }
        XCTAssertGreaterThan(copies, 20)
    }

    /// Every number of darktable's settings, in a sidecar: also those Lightmill doesn't store.
    func testSidecars() throws {
        let words = HostileEdits.numbers.map { Float($0).bitPattern } + [UInt32(bitPattern: .max), UInt32(bitPattern: .min)]
        for item in DarktableGraphTests.everyTool + [ToneMappingConversionTests.agx(), DarktableGraphTests.shadhi(50, -50), DarktableGraphTests.primaries()] {
            for at in 0..<item.params.count / 4 {
                for word in words {
                    var item = item
                    withUnsafeBytes(of: word.littleEndian) { item.params.replaceSubrange(4 * at..<4 * at + 4, with: $0) }
                    var sidecar = XMPSidecar()
                    sidecar.setHistory(EditHistory(items: [item]))
                    let history = try XMPSidecar(data: sidecar.data()).history
                    XCTAssertEqual(history.items, [item])
                    let image = Pipeline.render(Self.source, graph: EditGraph(darktable: history, isRaw: true), context: Self.context).image
                    _ = OutputEncoder.rgba8(image)
                }
            }
        }
    }

    func testAsAWholeNumber() {
        XCTAssertEqual([2.9, -2.9, 0, .nan, .infinity, -.infinity, 1e300].map { Int(clamping: $0) }, [2, -2, 0, 0, 2_147_483_647, -2_147_483_648, 2_147_483_647])
        XCTAssertEqual(Int(clamping: Float.greatestFiniteMagnitude), 2_147_483_648)
    }
}
