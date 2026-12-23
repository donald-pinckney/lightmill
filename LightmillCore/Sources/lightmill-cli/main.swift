import Foundation
import LightmillCore
import LightmillGPU
import LightmillRaw
#if canImport(CoreImage) && canImport(ImageIO)
import LightmillApple
#endif

// Lightmill's command-line tool: render scene-referred images through an edit, and inspect
// darktable libraries and sidecars. Mostly for development on machines without Xcode.

func usage() -> Never {
    print("""
    usage:
      lightmill-cli synth <out.pfm> [kelvin]               write a synthetic HDR test scene
      lightmill-cli render <in.pfm> <out.png> [options]    render through an edit
          --xmp <file.xmp>      use the history in a darktable sidecar
          --defaults            use Lightmill's defaults for a new raw (default if no --xmp)
          --kelvin <K>          as-shot illuminant for "as shot" white balance
          --p3                  write Display P3 instead of sRGB
          --max <px>            downscale so the long edge is at most this
          --gpu                 render on the GPU (Metal or Vulkan) instead of the CPU
      lightmill-cli raw <file> <out.png> [--full] [--max <px>] [--gpu]
                                                        decode a raw with LibRaw and develop it with
                                                        Lightmill's defaults (as-shot white balance)
      lightmill-cli develop <photo> <out.png> [options]    develop any photo as the apps do (their decoders: LibRaw,
                                                        and on a Mac Apple's as fallbacks), with its defaults or an edit
          --xmp <file.xmp>      the edit in a darktable sidecar
          --max <px>            fit the finished photo in this size (like darktable-cli --width/--height)
          --preview <px>        decode at this size and develop that, as the apps' previews do (faster)
          --without <tools>     turn these off (comma-separated tools, e.g. denoise, or darktable modules)
          --set <id=value,…>    set controls as a slider would (ids as in EditControls, e.g.
                                color_grading.saturation=0.2,exposure.exposure=1), and
                                highlights_shadows.highlights, .shadows, .whites and .blacks,
                                each -1 to 1
          --p3                  write Display P3 instead of sRGB
          --16                  write 16 bits per channel
          --gpu                 render on the GPU
          --clip-highlights     clip a raw's blown highlights instead of rebuilding them
          --decoder <name>      only this decoder (libraw, coreimage, imageio), whatever the route picks
          --lens-db <folder>    lensfun's database (its XML files), for Lens Correction
          --correct-lens        turn Lens Correction on for the photo's lens (needs --lens-db)
      lightmill-cli libraw <raw> <out.png> [--half]       LibRaw's own development of a raw (camera white
                                                        balance, its colour matrix, sRGB, upright), to tell
                                                        LibRaw's problems from Lightmill's
      lightmill-cli libraw-cameras                         the cameras LibRaw lists as supported
      lightmill-cli identify <raw>…                       what LibRaw makes of each raw without decoding it (camera,
                                                        decoder, layout) and whether import takes it, as JSON lines
      lightmill-cli darktable-check <library.db>           import a darktable library into a scratch store and
                                                        check every photo against darktable's records
      lightmill-cli noise <raw>                            the noise Denoise measures in a raw, at full size
                                                        and box-shrunk to ½, ¼ and ⅛
      lightmill-cli highlights <raw>…                      how much of each raw is blown
      lightmill-cli library <library.db>                   list film rolls and images
      lightmill-cli history <library.db> <image id>        show an image's edit, decoded
      lightmill-cli survey <library.db>                    how Lightmill handles every edit in a library,
                                                        whether each becomes a graph and comes back with
                                                        nothing lost, and whether darktable's sidecars match
      lightmill-cli xmp <file.xmp>                         show a sidecar's edit, decoded
      lightmill-cli lens-db <folder> [<camera> <lens> <focal>]
                                                        download lensfun's database into a folder (or use
                                                        what's there) and look a lens up
    """)
    exit(2)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func describe(_ history: EditHistory) {
    print("history: \(history.items.count) items, applied up to \(history.end); order v\(history.order.version)"
          + (history.order.iopList != nil ? " (custom list)" : ""))
    for item in history.pipe {
        let state = item.enabled ? "on " : "off"
        let name = ModuleRegistry.type(for: item.operation)?.displayName ?? "—"
        var line = "  [\(state)] \(item.instance.description.padding(toLength: 22, withPad: " ", startingAt: 0)) v\(item.moduleVersion)  \(name)"
        if ModuleRegistry.handledByDecoder.contains(item.operation) { line += "  (raw decoder)" }
        print(line)
        do {
            if let m = try ModuleRegistry.decode(item) {
                print("        \(m)".replacingOccurrences(of: "LightmillCore.", with: ""))
            }
        } catch {
            print("        ! \(error)")
        }
    }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { usage() }
args.removeFirst()

func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}

// Any command: lensfun's database for Lens Correction, from a folder of its XML files.
if let folder = option("--lens-db") {
    LensProfiles.shared.database = LensProfileUpdater(folder: URL(fileURLWithPath: folder)).cached()
    if LensProfiles.shared.database == nil { fail("no lensfun database in \(folder)") }
}

switch command {
case "synth":
    guard let out = args.first else { usage() }
    let kelvin = args.count > 1 ? Double(args[1]) ?? 6504 : 6504
    try PFM.write(TestScene.make(illuminantKelvin: kelvin)).write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")

case "render":
    guard args.count >= 2 else { usage() }
    let input = try PFM.read(Data(contentsOf: URL(fileURLWithPath: args[0])))
    var image = input
    if let max = option("--max").flatMap(Int.init) { image = image.fitting(maxEdge: max) }
    let edit = try option("--xmp").map { EditGraph(darktable: try XMPSidecar(data: Data(contentsOf: URL(fileURLWithPath: $0))).history, isRaw: true) }
        ?? .defaults(isRaw: true)
    var context = RenderContext(scale: Float(image.width) / Float(input.width))
    if let k = option("--kelvin").flatMap(Double.init) {
        context.asShotIlluminant = k < 4000 ? Chromaticity.planckian(kelvin: k) : Chromaticity.daylight(kelvin: k)
    }
    var result: RenderResult
    var start = Date()
    if args.contains("--gpu") {
        guard let backend = GPUBackends.makeDefault() else { fail("no GPU backend available") }
        let renderer = GPURenderer(backend: backend)
        _ = try renderer.render(image, graph: edit, context: context)  // warm up: compile kernels
        start = Date()
        result = try renderer.render(image, graph: edit, context: context)
        print("GPU: \(backend.deviceName)")
    } else {
        result = Pipeline.render(image, graph: edit, context: context)
    }
    let ms = Int(Date().timeIntervalSince(start) * 1000)
    let space: OutputEncoder.Space = args.contains("--p3") ? .displayP3 : .sRGB
    try PNGWriter.encode(result.image, space: space).write(to: URL(fileURLWithPath: args[1]))
    print("rendered \(result.image.width)×\(result.image.height) in \(ms) ms → \(args[1])")
    for note in result.notes { print("  note: \(note)") }

case "raw":
    guard args.count >= 2 else { usage() }
    var start = Date()
    let raw = try LibRawDecoder.decode(file: URL(fileURLWithPath: args[0]), halfSize: !args.contains("--full"))
    let decodeMs = Int(Date().timeIntervalSince(start) * 1000)
    var image = raw.image
    var context = raw.context
    if let max = option("--max").flatMap(Int.init), max < Swift.max(image.width, image.height) {
        image = image.resampled(maxEdge: max)
        context.scale *= Float(image.width) / Float(raw.image.width)
    }
    let asShot = raw.context.asShotIlluminant.map { String(format: "x %.4f y %.4f", $0.x, $0.y) } ?? "unknown"
    print("\(raw.make) \(raw.model) — \(raw.fullWidth)×\(raw.fullHeight), decoded \(raw.image.width)×\(raw.image.height) in \(decodeMs) ms")
    print("  orientation bits \(raw.context.fileOrientation), as-shot illuminant \(asShot), ISO \(Int(raw.iso)), lens \(raw.lens.isEmpty ? "—" : raw.lens)")
    print("  exposure compensation \(raw.context.exposureBias) EV, highlight preservation \(raw.context.highlightPreservation) EV, blown \(String(format: "%.2f", (raw.highlights?.clippedFraction ?? 0) * 100))%")
    if let levels = raw.context.rawLevels {
        print("  raw levels (EV below saturation): " + [1, 10, 25, 50, 75, 90, 99].map { String(format: "p%d %.2f", $0, levels.level(atPercentile: Float($0))) }.joined(separator: ", "))
    }
    start = Date()
    let developed: RenderResult
    if args.contains("--gpu"), let backend = GPUBackends.makeDefault() {
        developed = try GPURenderer(backend: backend).render(image, graph: .defaults(isRaw: true), context: context)
    } else {
        developed = Pipeline.render(image, graph: .defaults(isRaw: true), context: context)
    }
    let renderMs = Int(Date().timeIntervalSince(start) * 1000)
    start = Date()
    try PNGWriter.encode(developed.image).write(to: URL(fileURLWithPath: args[1]))
    print("  developed \(developed.image.width)×\(developed.image.height) in \(renderMs) ms, PNG written in \(Int(Date().timeIntervalSince(start) * 1000)) ms → \(args[1])")

case "libraw":
    guard args.count >= 2 else { usage() }
    let start = Date()
    let ref = try LibRawDecoder.developReference(file: URL(fileURLWithPath: args[0]), halfSize: args.contains("--half"))
    print("\(ref.make) \(ref.model) — \(ref.width)×\(ref.height) in \(Int(Date().timeIntervalSince(start) * 1000)) ms, LibRaw \(LibRawDecoder.version)")
    print("  colour matrix: \(ref.noColourMatrix ? "none (LibRaw doesn't know this camera's colours)" : ref.isDNG ? "the DNG's" : "LibRaw's")")
    var rgba = [UInt8](repeating: 255, count: ref.width * ref.height * 4)
    for i in 0..<(ref.width * ref.height) { for k in 0..<3 { rgba[4 * i + k] = ref.rgb[3 * i + k] } }
    try PNGWriter.encode(pixels: rgba, width: ref.width, height: ref.height)
        .write(to: URL(fileURLWithPath: args[1]))
    print("wrote \(ref.width)×\(ref.height) → \(args[1])")

case "libraw-cameras":
    for camera in LibRawDecoder.cameraList { print(camera) }

case "identify":
    // One JSON object a line: what LibRaw makes of the raw, and the camera table's verdict
    // (the camera survey records it, and builds the table from it).
    guard !args.isEmpty else { usage() }
    for path in args {
        var line: [String: Any] = ["file": path]
        do {
            let headers = try LibRawDecoder.headers(file: URL(fileURLWithPath: path))
            let id = headers.identity
            line["exposure_bias"] = headers.exposureBias
            line["full_width"] = headers.fullWidth; line["full_height"] = headers.fullHeight
            line["orientation"] = Int(headers.orientation)
            line["exif_make"] = headers.exifMake; line["exif_model"] = headers.exifModel
            line["date_time_original"] = headers.dateTimeOriginal; line["lens"] = headers.lens
            line["make"] = id.make; line["model"] = id.model; line["decoder"] = id.decoder
            line["filters"] = Int(id.filters); line["colors"] = id.colors; line["layout"] = id.layout
            switch CameraSupport.verdict(for: id) {
            case .works: line["import"] = "works"
            case .cantDevelop: line["import"] = "can't develop"
            case .worksWithFallback: line["import"] = "works with Apple's decoder"
            case .knownProblem(_, let issue): line["import"] = "known problem"; line["issue"] = issue
            }
        } catch {
            line["error"] = String(describing: error)
        }
        let data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys])
        print(String(decoding: data, as: UTF8.self))
    }

case "highlights":
    // How much of each raw is blown, and the light's colour around it.
    for path in args {
        let raw = try LibRawDecoder.decode(file: URL(fileURLWithPath: path), halfSize: true)
        let h = raw.highlights
        print(String(format: "%7.3f%%  ratio %@  %@", (h?.clippedFraction ?? 0) * 100,
                     h.map { String(format: "%.3f %.3f %.3f", $0.ratio.x, $0.ratio.y, $0.ratio.z) } ?? "—", path))
    }

case "darktable-check":
    // Imports a darktable library into a scratch Lightmill store, then checks every photo
    // against darktable's own records: marks, keywords, metadata, location, shoots,
    // stacks, edits and camera data.
    guard let libPath = args.first else { usage() }
    let lib = try DarktableLibrary(path: libPath, readOnly: true)
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("lightmill-dt-check-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let store = try LightmillStore(path: scratch.appendingPathComponent("lightmill.db").path, device: "check")
    let started = Date()
    let result = try DarktableTransfer.importLibrary(lib, into: store, locate: { image in
        FileManager.default.fileExists(atPath: image.path) ? URL(fileURLWithPath: image.path) : nil
    })
    let images = try lib.images()
    print("imported \(result.added.count) of \(images.count) images in \(Int(Date().timeIntervalSince(started))) s; \(result.missing.count) files missing, \(result.alreadyPresent.count) duplicates")

    let tags = try lib.tags(), meta = try lib.metadata(), places = try lib.locations()
    var problems: [String: [String]] = [:]
    var checked: [String: Int] = [:]
    func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String) {
        checked[what, default: 0] += 1
        if !ok { problems[what, default: []].append(detail()) }
    }
    var shootOfRoll: [Int64: Set<String>] = [:]
    var groups: [Int64: [Int64]] = [:]
    for image in images {
        guard let id = result.photoIDs[image.id], result.added.contains(id) else { continue }
        let name = image.filename + (image.version > 0 ? " (v\(image.version))" : "")
        let summary = try store.summary(id)
        check("rating", summary?.rating == image.rating, "\(name): \(summary?.rating ?? -1) vs \(image.rating)")
        check("reject", summary?.rejected == image.rejected, "\(name): \(summary?.rejected ?? false) vs \(image.rejected)")
        check("colour labels", summary?.colorLabels == image.colorLabels, "\(name): \(summary?.colorLabels.sorted() ?? []) vs \(image.colorLabels.sorted())")
        let expectedTags = Set((tags[image.id] ?? []).filter { !$0.hasPrefix("darktable|") }.map(LightmillStore.keywordPath(fromDarktableTag:)).filter { !$0.isEmpty })
        let gotTags = Set(try store.keywordPaths(for: id))
        check("keywords", gotTags == expectedTags, "\(name): \(gotTags.subtracting(expectedTags).map { $0.joined(separator: "|") }) extra, \(expectedTags.subtracting(gotTags).map { $0.joined(separator: "|") }) missing")
        for (key, value) in meta[image.id] ?? [:] {
            let got = try store.metadata(key, for: id)
            check("metadata", got == value, "\(name) \(key): \(got ?? "nil") vs \(value)")
        }
        if let place = places[image.id] {
            let got = try store.metadata("location", for: id)
            check("location", got == DarktableTransfer.location(place.latitude, place.longitude, place.altitude), "\(name): \(got ?? "nil")")
        }
        let info = try store.photo(id)
        check("capture time", info?.captureTime == image.dateTaken, "\(name): \(String(describing: info?.captureTime)) vs \(String(describing: image.dateTaken))")
        check("camera and lens", info?.model == image.model && info?.lens == image.lens, "\(name)")
        let edit = EditHistory(try store.graph(for: id)), theirs = try lib.history(imageID: image.id)
        check("edit", edit.pipe == theirs.pipe && edit.order == theirs.order, "\(name)")
        if let shoot = summary?.shootID { shootOfRoll[image.filmRollID, default: []].insert(shoot) } else { check("shoot", false, "\(name): none") }
        groups[image.groupID, default: []].append(image.id)
    }
    // Each film roll is one shoot, and no two rolls share one.
    var seen: [String: Int64] = [:]
    for (roll, shoots) in shootOfRoll {
        check("shoot", shoots.count == 1, "film roll \(roll): \(shoots.count) shoots")
        for s in shoots { check("shoot", seen[s] == nil || seen[s] == roll, "shoot shared by rolls \(roll) and \(seen[s] ?? 0)"); seen[s] = roll }
    }
    // Each darktable group of two or more is one stack, its leader the cover.
    for (leader, members) in groups where members.count > 1 {
        let ids = members.compactMap { result.photoIDs[$0] }
        let stacks = Set(try ids.map { try store.stackID(of: $0) ?? "none" })
        check("stack", stacks.count == 1 && !stacks.contains("none"), "group \(leader): \(stacks.count) stacks")
        if let stack = stacks.first, stack != "none", let leaderPhoto = result.photoIDs[leader] {
            check("stack cover", try store.stackCover(stack) == leaderPhoto, "group \(leader)")
        }
    }
    print("")
    for what in checked.keys.sorted() {
        let bad = problems[what] ?? []
        print(String(format: "%-16@ %5d checked  %@", what as NSString, checked[what]!, bad.isEmpty ? "all match" : "\(bad.count) differ"))
        for example in bad.prefix(5) { print("    \(example)") }
    }

case "noise":
    // The noise Denoise measures in a raw, at full size and box-downscaled.
    guard let path = args.first else { usage() }
    let raw = try LibRawDecoder.decode(file: URL(fileURLWithPath: path), halfSize: false)
    let w = raw.image.width, h = raw.image.height
    for factor in [1, 2, 4, 8] {
        let img = factor == 1 ? raw.image : raw.image.resampled(maxEdge: max(w, h) / factor)
        let start = Date()
        let p = DenoiseModule.estimate(img)
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        print("1/\(factor) (\(img.width)×\(img.height), \(ms) ms):")
        for j in 0..<DenoiseModule.levels {
            let v = (0..<3).map { String(format: "%.3e", p.variance(level: j, channel: $0, mu: 0.05)) }
            print("  level \(j): σ² at μ 0.05  Y \(v[0])  U \(v[1])  V \(v[2])")
            if args.contains("--fit") {
                print(String(format: "    a %.2e %.2e %.2e   b %.2e %.2e %.2e", p.a[j].x, p.a[j].y, p.a[j].z, p.b[j].x, p.b[j].y, p.b[j].z))
            }
        }
    }

case "lens-db":
    guard let folder = args.first else { usage() }
    let updater = LensProfileUpdater(folder: URL(fileURLWithPath: folder))
    var start = Date()
    let db: LensDatabase
    if let cached = updater.cached(), args.count > 1 { db = cached } else { db = try await updater.update() }
    print("\(db.lenses.count) lenses, \(db.cameras.count) cameras (published \(updater.cachedTimestamp ?? 0)); loaded in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    start = Date()
    _ = updater.cached()
    print("parsing the cache: \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    if args.count >= 4 {
        let cam = db.camera(maker: "", model: args[1])
        let focal = Double(args[3]) ?? 0
        guard let lens = db.lens(named: args[2], camera: cam, focal: focal) else { fail("no profile for \(args[2])") }
        let c = LensCorrection(profile: lens, cameraCrop: cam?.cropFactor ?? lens.cropFactor, focal: focal, aperture: 8, distance: 1000)
        print("camera: \(cam.map { "\($0.model), crop \($0.cropFactor)" } ?? "unknown")")
        print("lens: \(lens.model) (calibrated at crop \(lens.cropFactor))")
        print("distortion \(c.distortion ?? []) tca \(c.tca.map { "\($0.red) \($0.blue)" } ?? "none") vignetting \(c.vignetting ?? [])")
    }

case "develop":
    guard args.count >= 2 else { usage() }
    let url = URL(fileURLWithPath: args[0])
    var start = Date()
    // The apps' route on every platform; only the set of decoders differs (Apple's
    // fallbacks, and ImageIO for photos that aren't raws).
    #if canImport(CoreImage) && canImport(ImageIO)
    var decoders = PhotoDecoders.apple
    #else
    var decoders = PhotoDecoders.libRawOnly
    #endif
    if args.contains("--clip-highlights") {
        decoders.raw = decoders.raw.map { $0.kind == .libRaw ? LibRawPhotoDecoder(reconstructHighlights: false) : $0 }
    }
    // One decoder only, whatever the route would pick (the camera survey checks LibRaw's
    // and Apple's renders of the same raw).
    if let only = option("--decoder") {
        let kinds: [String: DecoderKind] = ["libraw": .libRaw, "coreimage": .coreImage, "imageio": .imageIO]
        guard let kind = kinds[only.lowercased()] else { fail("--decoder: \(only) (libraw, coreimage or imageio)") }
        decoders.raw = decoders.raw.filter { $0.kind == kind }
        decoders.image = decoders.image.filter { $0.kind == kind }
        if decoders.raw.isEmpty && decoders.image.isEmpty { fail("--decoder: \(only) isn't available on this platform") }
    }
    let decoded = try PhotoDecoding.decode(url, DecodeRequest(maxEdge: option("--preview").flatMap(Int.init)), with: decoders)
    let (source, context) = (decoded.image, decoded.context)
    let decoder = decoded.decoder?.rawValue ?? "unknown"
    print("decoded \(source.width)×\(source.height) with \(decoder) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    if let c = context.camera {
        print("  camera: \(c.make) \(c.model), lens \(c.lens.isEmpty ? "unknown" : c.lens) at \(c.focalLength) mm f/\(c.aperture)")
    }
    print("  exposure compensation \(context.exposureBias) EV, highlight preservation \(context.highlightPreservation) EV")
    // Changed as the apps change it.
    var document = EditDocument(try option("--xmp").map {
        EditGraph(darktable: try XMPSidecar(data: Data(contentsOf: URL(fileURLWithPath: $0))).history, isRaw: context.sceneReferred)
    } ?? .defaults(isRaw: context.sceneReferred), isRaw: context.sceneReferred)
    // Turn modules off, to find which one causes something: --without denoise,local_contrast
    if let off = option("--without")?.split(separator: ",").map(String.init) {
        for (id, node) in document.graph.nodes where off.contains(node.tool.rawValue)
            || ModuleRegistry.type(for: node.tool).map({ off.contains($0.operation) }) == true || node.imported?.item.map({ off.contains($0.operation) }) == true {
            document.change { $0.setEnabled(false, id) }
        }
    }
    // Set controls, as a slider would: --set color_grading.saturation=0.2,exposure.exposure=1
    // A tool that darktable has no module for has no controls yet, and is set in the graph:
    // --set highlights_shadows.highlights=-1,highlights_shadows.shadows=1
    var ownTools: [NodeID: Node] = [:]
    for setting in option("--set")?.split(separator: ",") ?? [] {
        let parts = setting.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let value = Float(parts[1]) else { fail("--set: \(setting) (expected id=value)") }
        if let control = EditControls.control(parts[0]) {
            document.change(control.node) { control.set(value, in: &$0, context: context) }
            continue
        }
        let name = parts[0].split(separator: ".", maxSplits: 1).map(String.init)
        guard name.count == 2, let tool = ModuleRegistry.tool(for: ToolID(rawValue: name[0])), !(tool is any DarktableModule.Type),
              let priority = Base.priority(of: tool.tool), tool.init().settings.values[name[1]] != nil else {
            fail("--set: no control called \(parts[0])")
        }
        ownTools[NodeID(tool.tool), default: Node(tool: tool.tool, priority: priority, settings: tool.init().settings)]
            .settings.values[name[1]] = SettingValue(value)
    }
    print("  light: " + [EditControls.temperature, EditControls.tint].map { "\($0.title.lowercased()) \($0.format($0.value(in: document.graph, context: context)))" }.joined(separator: ", "))
    if args.contains("--correct-lens") {
        guard let db = LensProfiles.shared.database else { fail("--correct-lens needs --lens-db") }
        guard let lens = LensModule(photo: decoded, database: db) else { fail("no lens profile for this photo") }
        document.change { $0.update(lens) }
        print("  lens correction: \(lens.lens), zoomed ×\(lens.scale)")
    }
    var edit = document.graph
    for (id, node) in ownTools { edit.insert(node, as: id) }
    for id in edit.path() where edit.nodes[id]?.tool == .exposure && edit.isEnabled(id) {
        let e = edit.settings(ExposureModule.self, of: id)
        if e.mode == 1 {
            print(String(format: "  automatic exposure %+.3f EV (the raw's %.2fth percentile at %.2f EV)",
                         e.effectiveExposure(context), e.deflickerPercentile, context.rawLevels?.level(atPercentile: e.deflickerPercentile) ?? .nan))
        }
    }
    start = Date()
    let developed: RenderResult
    if args.contains("--gpu"), let backend = GPUBackends.makeDefault() {
        developed = try GPURenderer(backend: backend).render(source, graph: edit, context: context)
    } else {
        developed = Pipeline.render(source, graph: edit, context: context)
    }
    print("developed \(developed.image.width)×\(developed.image.height) in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
    for note in developed.notes { print("  note: \(note)") }
    // Fit the finished photo, as darktable-cli's --width/--height do.
    let finished = option("--max").flatMap(Int.init).map { developed.image.resampled(maxEdge: $0) } ?? developed.image
    try PNGWriter.encode(finished, space: args.contains("--p3") ? .displayP3 : .sRGB, sixteenBit: args.contains("--16"))
        .write(to: URL(fileURLWithPath: args[1]))
    print("wrote \(finished.width)×\(finished.height) → \(args[1])")

case "library":
    guard let path = args.first else { usage() }
    let lib = try DarktableLibrary(path: path, readOnly: true)
    print("darktable library, schema v\(lib.schemaVersion)")
    for roll in try lib.filmRolls() {
        let images = try lib.images(filmRoll: roll.id)
        print("\n\(roll.folder)  (\(images.count) images)")
        for img in images {
            let stars = img.rejected ? "rejected" : String(repeating: "★", count: img.rating)
            print("  #\(img.id) \(img.filename)\(img.version > 0 ? " [v\(img.version)]" : "")  \(stars)  history \(img.historyEnd)")
        }
    }

case "history":
    guard args.count >= 2, let id = Int64(args[1]) else { usage() }
    let lib = try DarktableLibrary(path: args[0], readOnly: true)
    let img = try lib.image(id: id)
    print("\(img.path)")
    describe(try lib.history(imageID: id))

case "survey":
    // How Lightmill would handle every edit in a real darktable library, whether each one's
    // conversion to a graph and back loses nothing, and whether the XMP sidecars darktable
    // wrote decode to the same edit as the library holds.
    guard let path = args.first else { usage() }
    let lib = try DarktableLibrary(path: path, readOnly: true)
    let images = try lib.images()
    var edited = 0, exact = 0, historyErrors: [String: Int] = [:]
    var notesByKind: [String: Int] = [:], imagesByNote: [String: Int] = [:]
    var sidecarsFound = 0, sidecarsMatching = 0, sidecarsMissing = 0
    var sidecarErrors: [String: Int] = [:], sidecarMismatches: [String: Int] = [:]
    var mismatchExamples: [String] = []
    var conversionProblems: [String: Int] = [:], converted = 0, nodes = 0, nodesWithOriginal = 0
    for img in images {
        let history: EditHistory
        do { history = try lib.history(imageID: img.id) } catch {
            historyErrors["\(error)", default: 0] += 1
            continue
        }
        if !history.items.isEmpty {
            edited += 1
            let isRaw = PhotoInfo.isRaw(filename: img.filename)
            let problems = ConversionCheck.problems(history, isRaw: isRaw)
            if problems.isEmpty { converted += 1 }
            for problem in Set(problems) { conversionProblems[problem, default: 0] += 1 }
            let graph = EditGraph(darktable: history, isRaw: isRaw)
            nodes += graph.nodes.count
            nodesWithOriginal += graph.nodes.values.filter { $0.imported?.item != nil }.count
            let plan = Pipeline.plan(graph, sceneReferred: isRaw)
            if plan.notes.isEmpty { exact += 1 }
            var seen = Set<String>()
            for note in plan.notes {
                let kind: String
                switch note.kind {
                case .moduleMissing: kind = "missing"
                case .unreadable: kind = "unreadable"
                case .partial: kind = "partial"
                case .substituted: kind = "substituted"
                }
                // Group by what happened, not which image: drop instance-specific numbers.
                let key = "\(kind): \(note.detail)"
                notesByKind[key, default: 0] += 1
                if seen.insert(key).inserted { imagesByNote[key, default: 0] += 1 }
            }
        }
        guard FileManager.default.fileExists(atPath: img.sidecarPath) else {
            if !history.items.isEmpty { sidecarsMissing += 1 }
            continue
        }
        sidecarsFound += 1
        do {
            let sidecar = try XMPSidecar(data: Data(contentsOf: URL(fileURLWithPath: img.sidecarPath))).history
            if sidecar == history {
                sidecarsMatching += 1
            } else {
                // Name the first thing that differs.
                var why = "different"
                if sidecar.items.count != history.items.count {
                    why = "item count \(sidecar.items.count) vs library \(history.items.count)"
                } else if let i = sidecar.items.indices.first(where: { sidecar.items[$0] != history.items[$0] }) {
                    let (s, l) = (sidecar.items[i], history.items[i])
                    var field = "multi-instance name/priority"
                    if s.operation != l.operation { field = "operation" }
                    else if s.moduleVersion != l.moduleVersion { field = "module version" }
                    else if s.enabled != l.enabled { field = "enabled" }
                    else if s.params != l.params { field = "params" }
                    else if s.blendParams != l.blendParams { field = "blend params" }
                    else if s.blendVersion != l.blendVersion { field = "blend version" }
                    why = "\(field) of \(l.operation)"
                } else if sidecar.end != history.end {
                    why = "history end \(sidecar.end) vs library \(history.end)"
                } else if sidecar.order != history.order {
                    why = "module order"
                }
                sidecarMismatches[why, default: 0] += 1
                if mismatchExamples.count < 8 { mismatchExamples.append("#\(img.id) \(img.sidecarPath): \(why)") }
            }
        } catch {
            sidecarErrors["\(error)", default: 0] += 1
        }
    }
    func table(_ d: [String: Int]) { for (k, v) in d.sorted(by: { $0.value > $1.value }) { print(String(format: "  %6d  %@", v, k)) } }
    print("darktable library, schema v\(lib.schemaVersion): \(images.count) images, \(edited) edited")
    print("edits Lightmill renders with no notes: \(exact) of \(edited)")
    if !historyErrors.isEmpty { print("histories that couldn't be read:"); table(historyErrors) }
    print("\nnotes (images affected):")
    table(imagesByNote)
    print("\nedits that become a graph and come back with nothing lost: \(converted) of \(edited) (\(nodesWithOriginal) of \(nodes) nodes keep darktable's item)")
    if !conversionProblems.isEmpty { print("what differs (edits affected):"); table(conversionProblems) }
    print("\nsidecars: \(sidecarsFound) found, \(sidecarsMatching) match the library, \(sidecarsMissing) edited images without one")
    if !sidecarMismatches.isEmpty { print("sidecars that differ from the library:"); table(sidecarMismatches) }
    for e in mismatchExamples { print("  e.g. \(e)") }
    if !sidecarErrors.isEmpty { print("sidecars that couldn't be read:"); table(sidecarErrors) }

case "xmp":
    guard let path = args.first else { usage() }
    describe(try XMPSidecar(data: Data(contentsOf: URL(fileURLWithPath: path))).history)

case "example-xmp":
    // A hand-made edit for trying the modules: recover the sky, lift the shadows, warm grade.
    guard let out = args.first else { usage() }
    var edit = EditGraph.defaults(isRaw: true)
    var teq = ToneEqualizerModule()
    teq.gains = [0.6, 0.8, 1.0, 0.9, 0.5, 0, -0.6, -1.4, -1.8]
    edit.update(teq)
    var cb = ColorBalanceRGBModule()
    cb.chroma.global = 0.15
    cb.vibrance = 0.2
    cb.contrast = 0.1
    cb.highlights = .init(luminance: 0, chroma: 0.06, hue: 60)
    cb.shadows = .init(luminance: 0, chroma: 0.05, hue: 220)
    edit.update(cb)
    var sidecar = XMPSidecar()
    sidecar.setHistory(EditHistory(edit))
    sidecar.setRating(4, rejected: false)
    try sidecar.data().write(to: URL(fileURLWithPath: out))
    print("wrote \(out)")

default:
    usage()
}
