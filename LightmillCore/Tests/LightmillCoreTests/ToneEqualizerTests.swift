@testable import LightmillCore
import LightmillTestSupport
import XCTest

/// The Tone Equalizer never makes a darker part of the scene brighter than a lighter one,
/// unless darktable did in an edit that came from there (#97).
final class ToneEqualizerTests: XCTestCase {
    typealias Module = ToneEqualizerModule

    static func module(_ gains: [Int: Float], contrast: Float = 0) -> Module {
        var module = Module()
        for (zone, gain) in gains { module.gains[zone + 8] = gain }
        module.contrastBoost = contrast
        return module
    }

    static let perEV = 64
    /// Grays from −20 to +12 EV.
    static let grays = (0...(32 * perEV)).map { Float($0) / Float(perEV) - 20 }

    /// How bright each of `grays` comes out, in EV, with each pixel its own mask.
    func after(_ module: Module) -> [Float] {
        var module = module, image = ImageBuffer(width: Self.grays.count, height: 1)
        module.details = 0
        for (x, ev) in Self.grays.enumerated() { image.setRGB(x, 0, SIMD3(repeating: exp2f(ev))) }
        module.process(&image, context: RenderContext())
        return Self.grays.indices.map { log2f(image.rgb($0, 0).x) }
    }

    /// The smallest slope, in EV out for each EV in.
    func flattest(_ module: Module) -> Float {
        let after = after(module)
        return zip(after.dropFirst(), after).map { ($0 - $1) * Float(Self.perEV) }.min()!
    }

    /// The same settings, from darktable.
    func imported(_ module: Module) throws -> Module { try Module(darktable: module.darktableBlob(), version: Module.version) }

    /// What the issue lists, faders at both ends of their range one at a time, all of them at
    /// one end or the other, and any settings.
    static let strong: [Module] = {
        var random = SeededRandom(97), all = [module([-4: 1]), module([-4: 2, -3: -2]), module([-6: 2, -5: 2, -4: 2, -2: -2, -1: -2, 0: -2])]
        for zone in -8...0 { for gain: Float in [-2, 2] { all.append(module([zone: gain])) } }
        for n in 0..<200 {
            var module = Module()
            module.gains = (0..<9).map { _ in n < 60 ? (Bool.random(using: &random) ? 2 : -2) : .random(in: -2...2, using: &random) }
            if n % 2 == 0 { module.contrastBoost = .random(in: -2...2, using: &random) }
            all.append(module)
        }
        return all
    }()

    func testItNeverTurnsTonesInsideOut() throws {
        var inverting = 0
        for module in Self.strong {
            // A little for rounding.
            XCTAssertGreaterThan(flattest(module), -0.001, "\(module)")
            if try flattest(imported(module)) < -0.5 { inverting += 1 }
        }
        XCTAssertGreaterThan(inverting, 150, "the settings are strong enough to test it")
        // Not flat either, once the faders ask for much more.
        XCTAssertGreaterThan(flattest(Self.module([-4: 2])), 0.13)
    }

    /// Outside the lines the curve is what it was, to the bit, and the lines meet it.
    func testOnlyWhatWouldFallChanges() throws {
        for module in Self.strong {
            let lines = module.lines(), weights = module.curveWeights()
            for line in lines {
                XCTAssertLessThan(line.from, line.to)
                for end in [line.from, line.to] {
                    XCTAssertEqual(line.offset + line.slope * end, Module.curve(at: end, weights: weights, sigma: module.smoothing), accuracy: 0.002, "\(module)")
                }
            }
            guard module.contrastBoost == 0 else { continue }
            let (new, old) = (after(module), after(try imported(module)))
            for (i, gray) in Self.grays.enumerated() {
                let mask = gray + log2f(Float(3).squareRoot())
                if !lines.contains(where: { mask > $0.from - 0.001 && mask < $0.to + 0.001 }) { XCTAssertEqual(new[i], old[i], "\(module) at \(gray)") }
            }
        }
    }

    /// An edit that never inverted looks as it did, to the bit, here or from darktable.
    func testGentleSettingsAreLeftAlone() throws {
        for module in [Module(), Self.module([-4: 0.5]), Self.module([-6: 0.3, -5: 0.5, -4: 0.6, -3: 0.4, -1: -0.3, 0: -0.5])] {
            XCTAssertEqual(module.lines(), [])
            XCTAssertFalse(try imported(module).canInvert)
            XCTAssertEqual(try imported(module).settings, module.settings)
        }
    }

    /// Dragging a fader through where the limit sets in, the picture changes a little at a time.
    func testNothingJumpsWhileAFaderMoves() {
        for others in [[:], [-3: -1], [-6: 1.5, 0: -1]] as [[Int: Float]] {
            var last: [Float]?
            for step in 0...200 {
                var module = Self.module(others)
                module.gains[4] = Float(step) / 100
                let now = after(module)
                if let last { XCTAssertLessThan(zip(now, last).map { abs($0 - $1) }.max()!, 0.03, "\(others) at \(step)") }
                last = now
            }
        }
    }

    // MARK: Edits from darktable

    /// darktable's own curve, until a change makes it one that doesn't invert, or a reset.
    func testAnEditFromDarktableLooksAsItDid() throws {
        let strong = Self.module([-4: 2, -3: -2])
        let context = RenderContext(), start = EditGraph.defaults(isRaw: true), history = EditHistory(items: [strong.historyItem()])
        var edit = EditGraph(darktable: history, isRaw: true)
        func module(_ edit: EditGraph) -> Module { edit.settings(Module.self) }
        XCTAssertTrue(module(edit).canInvert)
        XCTAssertEqual(module(edit).lines(), [])
        XCTAssertLessThan(flattest(module(edit)), -3)
        // Stored, copied, and written back as it came, with nothing to note.
        XCTAssertEqual(try Module(settings: module(edit).settings).settings, module(edit).settings)
        var pasted = start
        pasted.paste(edit)
        XCTAssertTrue(module(pasted).canInvert)
        XCTAssertEqual(edit.forDarktable().notes, [])
        // A change that leaves it inverting doesn't make the picture jump.
        EditControls.zones[4].set(1.9, in: &edit, context: context)
        XCTAssertTrue(module(edit).canInvert)
        EditControls.zones[5].set(0, in: &edit, context: context)
        EditControls.zones[4].set(0.4, in: &edit, context: context)
        XCTAssertFalse(module(edit).canInvert)
        XCTAssertEqual(edit.forDarktable().notes, [])
        EditControls.zones[4].set(2, in: &edit, context: context)
        XCTAssertGreaterThan(flattest(module(edit)), 0)
        pasted.reset("tone_equalizer", to: start)
        XCTAssertFalse(module(pasted).canInvert)
    }

    /// Within one drag, to a curve that doesn't invert and back: it's limited from then on, and
    /// Undo gives darktable's curve back.
    func testUndoGivesDarktablesCurveBack() {
        let context = RenderContext(), zone = EditControls.zones[4]
        let first = EditGraph(darktable: EditHistory(items: [Self.module([-4: 2]).historyItem()]), isRaw: true)
        var document = EditDocument(first, isRaw: true)
        for value: Float in [1.5, 1, 0.5, 0.3, 0.8, 1.6, 2] {
            document.change("tone_equalizer") { zone.set(value, in: &$0, context: context) }
        }
        let limited = document.graph
        XCTAssertGreaterThan(flattest(limited.settings(Module.self)), 0)
        XCTAssertEqual(limited.settings(Module.self).gains, first.settings(Module.self).gains)
        document.undo()
        XCTAssertEqual(document.graph, first)
        XCTAssertLessThan(flattest(document.graph.settings(Module.self)), -1)
        document.redo()
        XCTAssertEqual(document.graph, limited)
        // Reset All, and back.
        document.undo()
        document.resetAll()
        document.undo()
        XCTAssertEqual(document.graph, first)
    }

    /// Stored settings are read as they are, whatever order they're in: also a flag that the
    /// curve has no use for.
    func testTheFlagIsReadAsStored() throws {
        for module in Self.strong.prefix(40) + [Module(), Self.module([-4: 0.5])] {
            for canInvert in [true, false] {
                var stored = module
                stored.canInvert = canInvert
                XCTAssertEqual(try Module(settings: stored.settings), stored)
                // From any other settings to these, one at a time, in either order.
                for format in [Module.format, Module.format.reversed()] {
                    var other = try imported(Self.module([-4: 2]))
                    for setting in format { XCTAssertTrue(setting.set(&other, setting.get(stored))) }
                    XCTAssertEqual(other.settings, stored.settings)
                }
            }
        }
    }

    /// Two devices, one with darktable's curve and one that changed it: both end with the last
    /// change, flag and all, and pasting and saving keep it.
    func testDevicesAgreeOnTheFlag() async throws {
        let dir = try temporaryDirectory(self), server = InMemorySyncServer()
        var time: Int64 = 1_000_000
        func device(_ name: String) throws -> LightmillStore {
            try LightmillStore(path: dir.appendingPathComponent(name + ".db").path, device: name, now: { time })
        }
        let mac = try device("mac"), phone = try device("phone")
        let photo = PhotoInfo(key: PhotoKey(contentHash: "0000000000000097"), filename: "A.RAF")
        func sync() async throws { for store in [mac, phone, mac] { time += 1000; try await store.sync(with: server) } }
        func module(_ store: LightmillStore) throws -> Module { try store.graph(for: photo.id).settings(Module.self) }
        try mac.addPhoto(photo)
        let first = EditGraph(darktable: EditHistory(items: [Self.module([-4: 2]).historyItem()]), isRaw: true)
        try mac.edit(photo.id) { $0 = first }
        try await sync()
        for store in [mac, phone] { XCTAssertEqual(try module(store).settings, first.settings(Module.self).settings) }
        // The phone changes it to one that doesn't invert, and back.
        for value: Float in [0.4, 2] {
            time += 1000
            try phone.edit(photo.id) { EditControls.zones[4].set(value, in: &$0, context: RenderContext()) }
        }
        try await sync()
        for store in [mac, phone] {
            XCTAssertFalse(try module(store).canInvert)
            XCTAssertEqual(try module(store).gains[4], 2)
        }
        // And the Mac puts darktable's back.
        time += 1000
        try mac.edit(photo.id) { $0.paste(first) }
        try await sync()
        for store in [mac, phone] { XCTAssertTrue(try module(store).canInvert) }
    }

    /// Made here, the same settings go to darktable with a note, as it does invert there.
    func testDarktableIsNotedToDifferWhereTheLimitWorks() {
        var edit = EditGraph.defaults(isRaw: true)
        edit.update(Self.module([-4: 2]))
        XCTAssertEqual(edit.forDarktable().notes.map(\.instance.operation), ["toneequal"])
        edit.update(Self.module([-4: 0.5]))
        XCTAssertEqual(edit.forDarktable().notes, [])
    }

    /// "Shadows and highlights" converted to a Tone Equalizer keeps its curve too.
    func testAConversionKeepsItsCurve() throws {
        for (shadows, highlights) in [(100, -100), (-100, 100), (50, -50)] as [(Float, Float)] {
            let item = DarktableGraphTests.shadhi(shadows, highlights)
            let made = try XCTUnwrap(ShadowsHighlightsConversion.convert(item, toneMapping: .smooth)).module
            XCTAssertEqual(made.lines(), [])
            XCTAssertEqual(made.canInvert, made.wouldInvert)
        }
    }

    /// Settings from before the limit: those that inverted still do.
    func testVersion1IsRead() throws {
        for (module, inverts) in [(Self.module([-4: 2]), true), (Self.module([-4: 0.5]), false), (Module(), false)] {
            var values = module.settings.values
            values["can_invert"] = nil
            let read = try Module(settings: ToolSettings(version: 1, values: values))
            XCTAssertEqual(read.canInvert, inverts)
            XCTAssertEqual(read.gains, module.gains)
            // One that's off with nothing set isn't in use.
            var edit = EditGraph.defaults(isRaw: true)
            edit.insert(Node(tool: .toneEqualizer, priority: 6, settings: ToolSettings(version: 1, values: values), enabled: false), as: "tone_equalizer")
            XCTAssertEqual(UsableTools(edit, photo: RenderContext()).shows(.toneEqualizer), module.gains != Module().gains)
        }
    }

    func testNumbersThatMakeNoSense() throws {
        for gain in [Float.nan, .infinity, 1e30, -1e30] {
            var module = Self.module([-4: gain])
            XCTAssertEqual(module.lines(), [])
            module = Self.module([-4: 2], contrast: gain)
            _ = module.lines()
            _ = try imported(module)
        }
    }
}
