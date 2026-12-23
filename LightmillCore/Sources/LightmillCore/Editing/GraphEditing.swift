import Foundation

// What the adjustments panel does to an edit: it switches tools on and off and changes their
// settings, and never touches links. A tool's panel is for its standard node, the one with
// the tool's name for an id. An import can have others of the same tool, such as the White
// Balance that stands for darktable's rgb primaries, and those aren't the panel's to change.
// A mask's own tools are changed the same way, by their ids (`NodeID(_:in:)`).
extension EditGraph {
    /// Where a photo's develop starts: Lightmill's develop for a raw, the photo as it is for
    /// anything else.
    ///
    /// A raw gets, matching darktable's scene-referred defaults: orientation from the file,
    /// +0.7 EV with the camera's exposure compensation undone, white balance from the camera
    /// via color calibration, and sigmoid tone mapping; plus, as most raw converters do
    /// (decided 2026-11-27), gentle sharpening (darktable's own sharpen defaults: radius 2,
    /// amount 0.5, threshold 0.5) and colour noise reduction (Denoise's Color at 50 %,
    /// Luminance off, so nothing is softened). Photos imported before keep the defaults they
    /// were imported with.
    ///
    /// A JPEG, HEIC or TIFF gets orientation, and tone mapping present but off. These were
    /// developed by the camera already (tone-mapped, white-balanced, brightened), so
    /// Lightmill's raw defaults would develop them twice: +0.7 EV, a second tone curve and a
    /// white balance guessed without the camera's data. With this, exporting an untouched
    /// photo gives back the original.
    public static func defaults(isRaw: Bool) -> EditGraph { isRaw ? rawDefaults : otherDefaults }

    private static let rawDefaults: EditGraph = {
        var exposure = ExposureModule()
        exposure.exposure = 0.7
        exposure.compensateExposureBias = true
        var calibration = ColorCalibrationModule()
        calibration.illuminant = ColorCalibrationModule.Illuminant.asShot.rawValue
        var colorDenoise = DenoiseModule()
        colorDenoise.luminance = 0
        var graph = EditGraph()
        for module in [FlipModule(), exposure, calibration, colorDenoise, SharpenModule(), SigmoidModule.smooth] as [any Tool] {
            graph.update(module)
        }
        return graph
    }()

    private static let otherDefaults: EditGraph = {
        var graph = EditGraph()
        graph.update(FlipModule())
        graph.update(SigmoidModule.smooth)
        graph.setEnabled(false, NodeID(.toneMapping))
        return graph
    }()

    /// A tool's settings, from its standard node unless another is named. Its defaults if the
    /// edit has none, or they can't be read. In a mask that's the settings that change nothing.
    public func settings<T: Tool>(_ type: T.Type, of node: NodeID? = nil) -> T {
        let id = node ?? NodeID(T.tool)
        return nodes[id].flatMap { try? T(settings: $0.settings) } ?? T.start(of: id)
    }

    /// Whether a tool does anything to the picture. One that isn't on the way to the output
    /// is off, like one that isn't there. A mask only has to be on.
    public func isEnabled(_ id: NodeID) -> Bool {
        guard let node = nodes[id], node.isOn else { return false }
        return node.isMask || path().contains(id)
    }

    /// Changes a tool's settings and switches it on. A tool missing from the path is
    /// inserted where its priority says.
    public mutating func update(_ tool: some Tool, of id: NodeID? = nil) {
        let type = type(of: tool).tool, id = id ?? NodeID(type)
        var tool = tool
        tool.settle()
        var node = nodes[id] ?? Node(tool: type, priority: Base.priority(of: type) ?? .infinity, settings: tool.settings)
        node.settings = tool.settings
        (node.enabled, node.deleted) = (true, false)
        insert(node, as: id)
    }

    /// Switches a tool on or off, and leaves its settings. One the edit doesn't have yet gets
    /// its defaults. Switching a mask off switches off all that works through it.
    public mutating func setEnabled(_ enabled: Bool, _ id: NodeID) {
        guard enabled != isEnabled(id) else { return }
        if var node = nodes[id] {
            (node.enabled, node.deleted) = (enabled, enabled ? false : node.deleted)
            insert(node, as: id)
        } else if let type = ModuleRegistry.tool(for: ToolID(rawValue: String(id.rawValue.prefix { $0 != "@" }))) {
            update(type.start(of: id), of: id)
        }
    }

    /// Puts one tool back where the photo's develop started: the same settings, on or off. A
    /// tool the start doesn't have gets its default settings, switched off. Its name, and
    /// darktable's blending, are kept.
    public mutating func reset(_ id: NodeID, to start: EditGraph) {
        let initial = start.nodes[id]
        guard var node = nodes[id] ?? initial, let type = ModuleRegistry.tool(for: node.tool),
              let tool = initial.map({ try? type.init(settings: $0.settings) }) ?? type.start(of: id) else { return }
        node.settings = tool.settings
        (node.enabled, node.deleted) = (initial?.isOn ?? false, false)
        // The settings only darktable has go back too. A conversion's original is kept whole.
        if node.imported?.converted == nil, let item = node.imported?.item, let tool = tool as? any DarktableModule {
            node.imported = DarktableItem(tool.historyItem(enabled: node.enabled, multiPriority: item.multiPriority, carryingOver: item))
        }
        insert(node, as: id)
    }

    /// Whether there's a use in switching a tool on or off. In a mask there isn't until it's been
    /// set to something: it's ready to be, and does nothing.
    public func hasSwitch(_ id: NodeID) -> Bool {
        guard id.mask != nil else { return true }
        guard let node = nodes[id], !node.deleted else { return false }
        return node.settings != ModuleRegistry.tool(for: node.tool)?.start(of: id).settings
    }

    /// Whether the mask that a node works through is there. True for the whole photo's tools.
    public func hasMask(of id: NodeID) -> Bool { id.mask.map { nodes[$0]?.deleted == false } ?? true }

    /// Whether a tool is on or off, or set, differently than in `start`.
    public func differs(_ id: NodeID, from start: EditGraph) -> Bool {
        let isOn = isEnabled(id)
        return isOn != start.isEnabled(id) || isOn && nodes[id]?.settings != start.nodes[id]?.settings
    }
}

// MARK: - Turning the photo

/// A quarter turn or a flip of the photo as it's shown.
public enum Turn: Sendable { case left, right, flip }

extension EditGraph {
    /// Turns or flips the photo, and its crop with it, so that the same part of it stays.
    public mutating func turn(_ turn: Turn, fileOrientation: Int32) {
        let orientation = settings(FlipModule.self), old = settings(CropModule.self)
        var crop = old
        switch turn {
        case .left:
            update(orientation.rotatedCounterClockwise(fileOrientation: fileOrientation))
            (crop.left, crop.top, crop.right, crop.bottom) = (old.top, 1 - old.right, old.bottom, 1 - old.left)
        case .right:
            update(orientation.rotatedClockwise(fileOrientation: fileOrientation))
            (crop.left, crop.top, crop.right, crop.bottom) = (1 - old.bottom, old.left, 1 - old.top, old.right)
        case .flip:
            update(orientation.flippedHorizontally(fileOrientation: fileOrientation))
            (crop.left, crop.right) = (1 - old.right, 1 - old.left)
        }
        if turn != .flip { (crop.ratioNumerator, crop.ratioDenominator) = (old.ratioDenominator, old.ratioNumerator) }
        if isEnabled(NodeID(.crop)) { update(crop) }
    }
}

// MARK: - Masks

/// One of an edit's masks, for listing them.
public struct PhotoMask: Identifiable, Equatable, Sendable {
    /// Its node. Its shape is that node's settings, and its tools are `NodeID(_:in:)`.
    public let id: NodeID
    public let tool: ToolID
    /// What the person called it (`Node.name`), or else its kind and number: "Radial 2".
    public let name: String
    public let isEnabled: Bool
}

extension EditGraph {
    /// The masks, in the order they were added. A deleted one keeps its number, so that the
    /// others keep theirs.
    ///
    /// - To add one, `update` its tool with a random id.
    /// - `delete` it, and what works through it does nothing either. Only the mask is marked, so
    ///   if another device has changed it since, it's back with all of its adjustments.
    public var masks: [PhotoMask] {
        // Their ids have the time they were added after the tool's name.
        nodes.filter(\.value.isMask).map { (added: $0.key.rawValue.dropFirst($0.value.tool.rawValue.count), id: $0.key, node: $0.value) }
            .sorted { ($0.added, $0.id) < ($1.added, $1.id) }.enumerated().filter { !$0.element.node.deleted }.map { index, mask in
                let number = index + 1
                let kind = mask.node.tool == .linearGradient ? localized("Linear \(number)", comment: "A mask's name: a linear gradient, and its number")
                    : localized("Radial \(number)", comment: "A mask's name: a radial gradient, and its number")
                return PhotoMask(id: mask.id, tool: mask.node.tool, name: mask.node.name ?? kind, isEnabled: mask.node.enabled)
            }
    }
}

extension Tool {
    /// The settings a node starts with: the tool's defaults, or in a mask the ones that change
    /// nothing.
    static func start(of id: NodeID) -> Self { id.mask == nil ? Self() : maskStart }
}

// MARK: - Copying edits between photos

extension EditGraph {
    /// What Paste Edit leaves alone: framing (orientation, crop, straightening, perspective)
    /// belongs to each photo, and lens correction and what darktable does to raws belong to
    /// the camera and lens that took it.
    public static let pasteKeepsOwn: Set<ToolID> = {
        let tools: [ToolID] = [.orientation, .crop, .rotatePerspective, .lensCorrection]
        let darktables = tools.map { ModuleRegistry.type(for: $0)!.operation } + ["clipping", "rawdenoise", "hotpixels", "cacorrect", "cacorrectrgb"]
        return Set(tools + darktables.map(ToolID.init(darktable:)))
    }()

    /// Pastes another photo's edit over this one (Lightroom's Paste Settings): every tool
    /// `source` has, except `pasteKeepsOwn`, takes `source`'s settings and on/off state.
    /// Tools only this edit has stay as they are.
    ///
    /// Masks, and the tools that take one or anything else besides the picture, are left alone both
    /// ways, like the crop: they belong to each photo's composition. Without its mask a tool would
    /// change the whole photo.
    public mutating func paste(_ source: EditGraph) {
        let left = source.needingTheirLinks
        for id in source.path() where id != .blueMapping && !left.contains(id) {
            guard var node = source.nodes[id], !node.deleted, !Self.pasteKeepsOwn.contains(node.tool) else { continue }
            // What import added there is a setting like any other here.
            if node.imported?.item == nil { node.imported = nil }
            if node.imported == nil, let own = nodes[id]?.imported, own.converted != nil { node.imported = own }
            // Another node can stand for the same darktable module here: AgX is Tone Mapping
            // in one edit, and only kept in one whose Tone Mapping was changed.
            if let module = node.imported?.item?.instance {
                for (other, its) in nodes where other != id && its.imported?.item?.instance == module { remove(other) }
            }
            insert(node, as: id)
        }
    }
}
