import Foundation

/// What LibRaw makes of a raw from its headers alone (`LibRawDecoder.identify`): the
/// camera, and how the file would be decoded.
public struct RawIdentity: Equatable, Hashable, Sendable {
    /// LibRaw's names for the camera ("Sony", "ILCE-7M4").
    public var make: String
    public var model: String
    /// LibRaw's decoder for the file ("sony_ljpeg_load_raw").
    public var decoder: String
    /// The colour filter pattern; 0 when the file holds full-colour pixels.
    public var filters: UInt32
    /// Colours the sensor records: 1 (monochrome), 3, or 4 (CMYG, RGBE).
    public var colors: Int

    public init(make: String, model: String, decoder: String, filters: UInt32, colors: Int) {
        self.make = make; self.model = model; self.decoder = decoder; self.filters = filters; self.colors = colors
    }

    /// What the file holds: a mosaic to demosaic, full-colour pixels, or one channel. With
    /// the decoder it tells a camera's raw sizes and compressions apart (Sony's smaller
    /// lossless sizes are full-colour; its full size is a mosaic).
    public var layout: String { filters != 0 ? "mosaic" : colors == 1 ? "mono" : "full-color" }

    /// The camera's name to show ("Sony ILCE-7M4").
    public var camera: String? { PhotoInfo.camera(maker: make, model: model) }
}

/// Which raws Lightmill can develop, from the camera survey (`tools/cameras/survey.py`,
/// published in `docs/cameras.md`): its table (`CameraSupportTable.swift`, generated) lists
/// only the modes that don't work, keyed by LibRaw's names for the camera and, where a
/// camera's other modes work, by the decoder and layout that set the broken mode apart.
/// Anything not in it develops as usual.
public enum CameraSupport {
    public enum Verdict: Equatable, Sendable {
        case works
        /// Develops, but with a known problem: a line for Develop, and the issue tracking it.
        case knownProblem(note: String, issue: Int?)
        /// Lightmill can't develop it yet (LibRaw can't decode it, or decodes it wrong), so
        /// it isn't imported.
        case cantDevelop
        /// LibRaw decodes it wrong, but Apple's decoder develops it (the survey checked):
        /// where there's a fallback decoder (Apple platforms), the route skips LibRaw for it
        /// (`PhotoDecoding`); where there isn't, it can't be developed.
        case worksWithFallback
    }

    /// One broken mode (or, with no decoder or layout, every raw from the camera).
    public struct Entry: Equatable, Sendable {
        public var make: String
        public var model: String
        public var decoder: String?
        public var layout: String?
        public var verdict: Verdict

        public init(_ make: String, _ model: String, decoder: String? = nil, layout: String? = nil, _ verdict: Verdict) {
            self.make = make; self.model = model; self.decoder = decoder; self.layout = layout; self.verdict = verdict
        }

        func matches(_ id: RawIdentity) -> Bool {
            key(make) == key(id.make) && key(model) == key(id.model)
                && (decoder.map { $0 == id.decoder } ?? true) && (layout.map { $0 == id.layout } ?? true)
        }
    }

    /// Whether a raw LibRaw identified can be developed.
    public static func verdict(for id: RawIdentity, in table: [Entry] = table) -> Verdict {
        table.first { $0.matches(id) }?.verdict ?? .works
    }

    /// What the import toast says of the raws left out, by camera ("" when the camera isn't
    /// known): "3 raws from the GoPro HERO7 Black weren't added: Lightmill can't develop them yet".
    public static func notImported(_ refused: [String: Int]) -> String? {
        let total = refused.values.reduce(0, +)
        guard total > 0 else { return nil }
        let cameras = refused.keys.sorted()
        switch cameras.count {
        case 1 where cameras[0].isEmpty:
            return localized("\(total) raws weren't added: Lightmill can't develop them yet", comment: "Part of an import summary")
        case 1:
            return localized("\(total) raws from the \(cameras[0]) weren't added: Lightmill can't develop them yet",
                             comment: "Part of an import summary; the camera's name, e.g. GoPro HERO7 Black")
        case 2 where !cameras.contains(""):
            return localized("\(total) raws from the \(cameras[0]) and \(cameras[1]) weren't added: Lightmill can't develop them yet",
                             comment: "Part of an import summary; two cameras' names")
        default:
            return localized("\(total) raws from \(cameras.count) cameras weren't added: Lightmill can't develop them yet",
                             comment: "Part of an import summary")
        }
    }

    /// Names compared without case, spaces or punctuation (but "+", so the P25+ isn't the P25).
    static func key(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "+" }.map(Character.init))
    }
}
