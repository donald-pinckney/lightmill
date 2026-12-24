import Foundation

/// What a node's result is: what the pixels mean, which frame they're in, and what's known of
/// its noise.
public struct PictureType: Equatable, Sendable {
    /// Light as it was in front of the camera, without an upper limit, or as a display
    /// shows it.
    public enum Light: Equatable, Sendable { case scene, display }

    public enum Pixels: Equatable, Sendable {
        case color(Light)
        case gray(Light)
        /// One channel, 0 to 1: how much of a tool's change to take. It's not light, so it
        /// isn't a scene's or a display's, and one mask fits tools before and after tone
        /// mapping.
        case mask
    }

    public var pixels: Pixels
    /// The nodes that moved pixels on the way here, in order: none for the photo as
    /// decoded. A frame is named by those nodes and not by a fixed list, so tools can be in
    /// any order.
    public var frame: [NodeID]
    public var noise: Noise

    /// Whether a picture's noise is the photo's as decoded, which is measured. Denoise can only
    /// remove noise whose strength it knows.
    public struct Noise: Equatable, Sendable {
        public var brightness, color: Bool
        /// The nodes that changed the light since, and the noise with it in a way that can be
        /// worked out (`ToolType.NoiseEffect.carries`), in order.
        public var through: [NodeID] = []

        public static let known = Noise(brightness: true, color: true), unknown = Noise(brightness: false, color: false)
    }

    public init(_ pixels: Pixels, frame: [NodeID] = [], noise: Noise = .known) {
        self.pixels = pixels
        self.frame = frame
        self.noise = noise
    }

    /// Nil for a mask.
    public var light: Light? {
        switch pixels {
        case .color(let light), .gray(let light): return light
        case .mask: return nil
        }
    }

    var isGray: Bool { if case .gray = pixels { true } else { false } }
}

/// What a tool takes and gives. Every tool can take a mask besides (`Link.mask`).
public struct ToolType: Equatable, Sendable {
    public enum Result: Equatable, Sendable {
        /// The same as it takes: most tools.
        case same
        /// A picture for a display, from one of a scene.
        case display
        /// A mask made from a picture.
        case mask
    }

    /// What a tool does to what's known of its picture's noise.
    public enum NoiseEffect: Equatable, Sendable {
        /// Nothing is known after it: most tools.
        case loses
        /// It leaves the noise as it is.
        case keeps
        /// It multiplies the light, and the noise with it (`ExposureModule.carry`).
        case carries
        /// It removes noise, from brightness and color each if its settings say so
        /// (`DenoiseModule.works`). What it leaves alone is as known as before.
        case removes
    }

    /// It's made for a scene's light; otherwise either will do.
    public var takesScene = false
    public var gives = Result.same
    /// Its result is in a new frame.
    public var movesPixels = false
    /// It changes a mask (feathers it, say), which it takes by its mask input alone. Every
    /// other tool needs a picture: a tone curve means nothing on a mask.
    public var changesMasks = false
    /// Its mask is drawn on the photo as decoded, and is in that frame, whatever picture the
    /// tool is linked to.
    public var isDrawn = false
    /// It mixes a branch, its `Link.over` input, into the picture it takes. The two have to be of
    /// the same type, but for color.
    public var mixes = false
    /// The settings that add color to a gray picture, unless they're 0. No other tool gives a
    /// gray picture color (`EditModule.onGray`).
    public var tints: [String] = []
    /// On the whole picture. Through a mask or at less opacity, two kinds of noise are mixed, and
    /// a tool that keeps or carries it loses it.
    public var noise = NoiseEffect.loses

    public init(takesScene: Bool = false, gives: Result = .same, movesPixels: Bool = false, changesMasks: Bool = false, isDrawn: Bool = false, mixes: Bool = false,
                tints: [String] = [], noise: NoiseEffect = .loses) {
        self.takesScene = takesScene
        self.gives = gives
        self.movesPixels = movesPixels
        self.changesMasks = changesMasks
        self.isDrawn = isDrawn
        self.mixes = mixes
        self.tints = tints
        self.noise = noise
    }

    public static let standard: [ToolID: ToolType] = [
        .denoise: ToolType(takesScene: true, noise: .removes),
        .lensCorrection: ToolType(movesPixels: true),
        .rotatePerspective: ToolType(movesPixels: true),
        .orientation: ToolType(movesPixels: true, noise: .keeps),
        .exposure: ToolType(takesScene: true, noise: .carries),
        .highlightsShadows: ToolType(takesScene: true),
        .toneEqualizer: ToolType(takesScene: true),
        .crop: ToolType(movesPixels: true, noise: .keeps),
        .colorCalibration: ToolType(takesScene: true),
        .sharpening: ToolType(),
        .colorMixer: ToolType(takesScene: true),
        .colorGrading: ToolType(takesScene: true, tints: ["global.strength", "shadows.strength", "midtones.strength", "highlights.strength"]),
        .toneMapping: ToolType(takesScene: true, gives: .display),
        .localContrast: ToolType(),
        .linearGradient: ToolType(gives: .mask, isDrawn: true),
        .radialGradient: ToolType(gives: .mask, isDrawn: true),
        .mix: ToolType(mixes: true),
    ]
}

/// Something about a node's inputs that a renderer or the person should know.
public struct GraphProblem: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case maskForPicture
        case pictureForMask
        /// A tool made for a scene's light after tone mapping. Only a note: darktable allows
        /// it, and it's rendered.
        case sceneToolAfterToneMapping
        /// The mask has been through other geometry than the picture. To fit, it goes back
        /// through `undo`, in that order, then through `apply`.
        case maskInAnotherFrame(undo: [NodeID], apply: [NodeID])
        /// Only one of a Mix's branch and the picture under it has been through these. They'd show
        /// different parts of the photo, so they aren't mixed.
        case branchInAnotherFrame([NodeID])
        /// One of a Mix's branch and the picture under it is after tone mapping, and the other isn't.
        case branchInOtherLight
        /// A Mix in a mode for a display's light, before tone mapping.
        case modeNeedsDisplay
        /// Denoise should remove noise whose strength isn't known: it leaves that alone.
        case unknownNoise
    }

    public var node: NodeID
    public var kind: Kind
}

extension EditGraph {
    /// The type of every node's result and of the picture it takes, and the problems, by node.
    /// A node that's off, deleted or of a tool this version doesn't know passes on what it
    /// takes. For a graph that has been resolved.
    public func check(photo: PictureType = PictureType(.color(.scene)),
                      tools: [ToolID: ToolType] = ToolType.standard) -> (types: [NodeID: PictureType], takes: [NodeID: PictureType], problems: [GraphProblem]) {
        let inputs = Dictionary(grouping: links, by: \.to).mapValues { Dictionary($0.map { ($0.input, $0.from) }, uniquingKeysWith: min) }
        var types: [NodeID: PictureType] = [.photo: photo], takes: [NodeID: PictureType] = [:]
        var problems: [NodeID: [GraphProblem]] = [:]

        func type(of id: NodeID) -> PictureType {
            if let known = types[id] { return known }
            types[id] = photo // For a cycle, which a resolved graph doesn't have.
            let mask = inputs[id]?[Link.mask].map(type)
            // One whose mask can't be used, because that's off, say, does nothing.
            let isUsable = mask.map { $0.pixels == .mask } ?? true
            var tool = nodes[id].flatMap { $0.isOn && isUsable ? tools[$0.tool] : nil }
            var image = inputs[id]?[Link.image].map(type)
            if tool?.isDrawn == true { image = photo }
            func report(_ kind: GraphProblem.Kind) { problems[id, default: []].append(GraphProblem(node: id, kind: kind)) }
            if image?.pixels == .mask {
                report(.maskForPicture)
                image?.pixels = photo.pixels // Said once, not for every node after it.
            }
            if !isUsable { report(.pictureForMask) }

            if image == nil, let mask, mask.pixels == .mask, let tool, !tool.changesMasks {
                report(.maskForPicture)
                image = PictureType(photo.pixels, frame: mask.frame, noise: .unknown)
            }
            var result = image ?? mask ?? photo
            takes[id] = result
            if tool?.mixes == true {
                var over = inputs[id]?[Link.over].map(type)
                if over?.pixels == .mask {
                    report(.maskForPicture)
                    over?.pixels = photo.pixels
                }
                let apart = over.map { Set($0.frame).symmetricDifference(result.frame) } ?? []
                var mixed = false
                if let over, over.frame != result.frame {
                    report(.branchInAnotherFrame((over.frame + result.frame).filter(apart.contains)))
                } else if let over, over.light != result.light {
                    report(.branchInOtherLight)
                } else if over != nil, result.light == .scene, let node = nodes[id], (try? MixModule(settings: node.settings))?.mode == .screen {
                    report(.modeNeedsDisplay)
                } else if let over {
                    if result.isGray { result.pixels = over.pixels }
                    mixed = true
                }
                if !mixed { tool = nil } // It does nothing.
            }
            if let tool {
                if tool.takesScene, result.light == .display, photo.light == .scene { report(.sceneToolAfterToneMapping) }
                if let image, let mask, mask.pixels == .mask, mask.frame != image.frame {
                    let shared = zip(mask.frame, image.frame).prefix { $0 == $1 }.count
                    report(.maskInAnotherFrame(undo: mask.frame.dropFirst(shared).reversed(), apply: Array(image.frame.dropFirst(shared))))
                }
                switch (tool.gives, result.pixels) {
                case (.mask, _): result.pixels = .mask
                case (.display, .color): result.pixels = .color(.display)
                case (.display, .gray): result.pixels = .gray(.display)
                case (.same, _), (.display, .mask): break
                }
                if result.isGray, let light = result.light, let settings = nodes[id]?.settings.values,
                   tool.tints.contains(where: { (settings[setting: $0]?.float ?? 0) != 0 }) {
                    result.pixels = .color(light)
                }
                // The balance import adds for darktable's blue mapping is a part of the photo's decode.
                let isDecode = id == .blueMapping && nodes[id]!.settings == nodes[id]!.imported?.converted
                switch isDecode ? .keeps : tool.noise {
                case .removes:
                    guard let works = nodes[id].flatMap({ try? DenoiseModule(settings: $0.settings) })?.works(onGray: result.isGray) else { break }
                    if works.brightness && !result.noise.brightness || works.color && !result.noise.color { report(.unknownNoise) }
                    if works.brightness { result.noise.brightness = false }
                    if works.color { result.noise.color = false }
                case .keeps where mask == nil && nodes[id]!.opacity >= 1: break
                case .carries where mask == nil && nodes[id]!.opacity >= 1: result.noise.through.append(id)
                case .loses, .keeps, .carries: result.noise = .unknown
                }
                if result.pixels == .mask || !result.noise.brightness && !result.noise.color { result.noise = .unknown }
                if tool.movesPixels { result.frame.append(id) }
            }
            types[id] = result
            return result
        }
        for id in inputs.keys.sorted() { _ = type(of: id) }
        return (types, takes, problems.sorted { $0.key < $1.key }.flatMap(\.value))
    }
}
