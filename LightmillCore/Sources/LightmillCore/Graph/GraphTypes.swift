import Foundation

/// What a node's result is: what the pixels mean, and which frame they're in.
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

    public init(_ pixels: Pixels, frame: [NodeID] = []) {
        self.pixels = pixels
        self.frame = frame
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
    /// The settings that add color to a gray picture, unless they're 0. No other tool gives a
    /// gray picture color (`EditModule.onGray`).
    public var tints: [String] = []

    public init(takesScene: Bool = false, gives: Result = .same, movesPixels: Bool = false, changesMasks: Bool = false, isDrawn: Bool = false,
                tints: [String] = []) {
        self.takesScene = takesScene
        self.gives = gives
        self.movesPixels = movesPixels
        self.changesMasks = changesMasks
        self.isDrawn = isDrawn
        self.tints = tints
    }

    public static let standard: [ToolID: ToolType] = [
        .denoise: ToolType(takesScene: true),
        .lensCorrection: ToolType(movesPixels: true),
        .rotatePerspective: ToolType(movesPixels: true),
        .orientation: ToolType(movesPixels: true),
        .exposure: ToolType(takesScene: true),
        .highlightsShadows: ToolType(takesScene: true),
        .toneEqualizer: ToolType(takesScene: true),
        .crop: ToolType(movesPixels: true),
        .colorCalibration: ToolType(takesScene: true),
        .sharpening: ToolType(),
        .colorMixer: ToolType(takesScene: true),
        .colorGrading: ToolType(takesScene: true, tints: ["global.strength", "shadows.strength", "midtones.strength", "highlights.strength"]),
        .toneMapping: ToolType(takesScene: true, gives: .display),
        .localContrast: ToolType(),
        .linearGradient: ToolType(gives: .mask, isDrawn: true),
        .radialGradient: ToolType(gives: .mask, isDrawn: true),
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
            let tool = nodes[id].flatMap { $0.isOn ? tools[$0.tool] : nil }
            var image = inputs[id]?[Link.image].map(type)
            if tool?.isDrawn == true { image = photo }
            func report(_ kind: GraphProblem.Kind) { problems[id, default: []].append(GraphProblem(node: id, kind: kind)) }
            if image?.pixels == .mask {
                report(.maskForPicture)
                image?.pixels = photo.pixels // Said once, not for every node after it.
            }
            if let mask, mask.pixels != .mask { report(.pictureForMask) }

            if image == nil, let mask, mask.pixels == .mask, let tool, !tool.changesMasks {
                report(.maskForPicture)
                image = PictureType(photo.pixels, frame: mask.frame)
            }
            var result = image ?? mask ?? photo
            takes[id] = result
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
                if tool.movesPixels { result.frame.append(id) }
            }
            types[id] = result
            return result
        }
        for id in inputs.keys.sorted() { _ = type(of: id) }
        return (types, takes, problems.sorted { $0.key < $1.key }.flatMap(\.value))
    }
}
