import LightmillTestSupport
import XCTest
@testable import LightmillCore

/// Around black, a small change in a pixel makes a small change in its color. Raws have noise
/// there, below black too, and a zoomed-in view's pixels are never exactly the whole photo's, so
/// where a tool is steep, colored specks come and go.
final class NearBlackTests: XCTestCase {
    /// Colors of every size around black: half of them near gray, half any three channels.
    private func colors(_ random: inout SeededRandom) -> ImageBuffer {
        var image = ImageBuffer(width: 48, height: 48)
        for i in 0..<image.pixelCount {
            let size = powf(10, .random(in: -6 ... -1, using: &random))
            let gray: Float = i % 2 == 0 ? .random(in: -1...1, using: &random) : 0
            for c in 0..<3 {
                let color = Float.random(in: -0.5...0.5, using: &random)
                image.pixels[4 * i + c] = size * (gray + color)
            }
        }
        return image
    }

    /// The most that a channel changes, over how much the pixels did: `step` in each channel.
    private func steepest(_ graph: EditGraph, step: Float, _ random: inout SeededRandom) -> Float {
        let image = colors(&random)
        var moved = image
        for i in 0..<image.pixelCount {
            for c in 0..<3 { moved.pixels[4 * i + c] += Bool.random(using: &random) ? step : -step }
        }
        let before = Pipeline.render(image, graph: graph, context: RenderContext()).image
        let after = Pipeline.render(moved, graph: graph, context: RenderContext()).image
        let changes = zip(before.pixels, after.pixels).map { abs($0 - $1) }
        return changes.max()! / step
    }

    /// Some of a tool's sliders anywhere in this part of their range.
    private func sliders(_ tool: ToolID, _ part: Float, _ random: inout SeededRandom) -> EditGraph {
        var graph = EditGraph(nodes: [:])
        for control in EditControls.all where control.tool == tool && Bool.random(using: &random) {
            let value = Float.random(in: control.range, using: &random), start = control.defaultValue
            control.set(control.wraps ? value : start + part * (value - start), in: &graph, context: RenderContext())
        }
        return graph
    }

    /// A pixel that's a millionth off, a 60th of a 14-bit raw's step, can't be seen to change:
    /// with ordinary settings by less than 0.001, and with any that a slider goes to by 0.03.
    private func check(_ tool: ToolID, trials: Int, file: StaticString = #filePath, line: UInt = #line) {
        var random = SeededRandom(202)
        for (part, most) in [(0.3, 1000), (1, 30000)] as [(Float, Float)] {
            for trial in 0..<trials {
                let slope = steepest(sliders(tool, part, &random), step: 1e-6, &random)
                XCTAssertLessThan(slope, most, "\(tool), \(part) of the sliders, trial \(trial)", file: file, line: line)
            }
        }
    }

    func testColorGrading() { check(.colorGrading, trials: 500) }
    func testColorMixer() { check(.colorMixer, trials: 500) }

    /// Local Contrast isn't here: it still jumps (#207).
    func testTheOtherTools() {
        for tool in [ToolID.exposure, .highlightsShadows, .toneEqualizer, .colorCalibration, .toneMapping] { check(tool, trials: 100) }
    }

    /// The color #202 was found with, and 1% more of it.
    func testAColorBroughtBackToBlack() {
        var graph = EditGraph(nodes: [:])
        EditControls.control("color_grading.hue_shift")!.set(54, in: &graph, context: RenderContext())
        EditControls.control("color_grading.shadows.brightness")!.set(0.3, in: &graph, context: RenderContext())
        let colors = [1, 1.01].map { (much: Float) in
            var pixel = ImageBuffer(width: 1, height: 1)
            pixel.setRGB(0, 0, much * SIMD3(-0.0463734, -0.0549473, -0.0806689))
            return Pipeline.render(pixel, graph: graph, context: RenderContext()).image.rgb(0, 0)
        }
        XCTAssertClose(colors[0], colors[1], tolerance: 0.001)
    }

    /// The color #206 was traced with: every hue moved by 20° made it 12 times as strong.
    func testAMixedColorBelowBlack() {
        var mixer = ColorEqualizerModule(), pixel = ImageBuffer(width: 1, height: 1)
        mixer.hue = Array(repeating: 20, count: 8)
        let color = SIMD3<Float>(0.0086477, -0.0085898, -0.0096955)
        pixel.setRGB(0, 0, color)
        mixer.process(&pixel, context: RenderContext())
        XCTAssertClose(pixel.rgb(0, 0), color, tolerance: 0.005)
        XCTAssertGreaterThan(pixel.rgb(0, 0).x, pixel.rgb(0, 0).y, "still more red than green")
    }

    /// The Color Mixer's saturation and brightness take what's below black with them: a vivid
    /// color outside of Rec.2020 gets duller and darker as a whole.
    func testAVividColorIsMixedAsAWhole() {
        let color = SIMD3<Float>(0.4, 0.25, -0.02)
        func mixed(_ change: (inout ColorEqualizerModule) -> Void) -> SIMD3<Float> {
            var mixer = ColorEqualizerModule(), pixel = ImageBuffer(width: 1, height: 1)
            change(&mixer)
            pixel.setRGB(0, 0, color)
            mixer.process(&pixel, context: RenderContext())
            return pixel.rgb(0, 0)
        }
        let dark = mixed { $0.brightness = Array(repeating: 0.5, count: 8) }
        XCTAssertLessThan(dark.x, color.x / 2)
        XCTAssertClose(dark.z / dark.x, color.z / color.x, tolerance: 0.02)
        let dull = mixed { $0.saturation = Array(repeating: 0, count: 8) }
        XCTAssertClose(dull, SIMD3(repeating: dull.y), tolerance: 0.002)
    }

    /// What's below black is gray with a gray photo's light, and with no color left.
    func testGrayStaysGray() {
        var grade = ColorBalanceRGBModule()
        grade.hueAngle = 54; grade.contrast = -0.4; grade.midtones.luminance = 0.3; grade.vibrance = 0.5
        var mixer = ColorEqualizerModule()
        mixer.hue = Array(repeating: 40, count: 8); mixer.saturation = Array(repeating: 1.8, count: 8)
        for value in [-0.02, -1e-5, 0, 1e-5, 0.0003, 0.02] as [Float] {
            var pixel = ImageBuffer(width: 1, height: 1)
            pixel.setRGB(0, 0, SIMD3(repeating: value))
            grade.process(&pixel, context: RenderContext())
            mixer.process(&pixel, context: RenderContext())
            let rgb = pixel.rgb(0, 0)
            XCTAssertLessThanOrEqual(rgb.max() - rgb.min(), 1e-3 * abs(rgb.x), "\(value)")
        }
        grade = .init(); grade.saturation.global = -1
        var pixel = ImageBuffer(width: 1, height: 1)
        pixel.setRGB(0, 0, SIMD3(0.01, -0.004, -0.007))
        grade.process(&pixel, context: RenderContext())
        XCTAssertClose(pixel.rgb(0, 0), SIMD3(repeating: pixel.rgb(0, 0).y), tolerance: 1e-5)
    }
}
