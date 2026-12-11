import Foundation

/// darktable's XMP sidecar (`IMG_0001.CR3.xmp`): the edit history plus rating and labels.
///
/// Reading accepts both ways XMP can spell a struct (attributes on `rdf:li`, or child
/// elements). Writing replaces only darktable's history fields, rating and labels, and
/// keeps every other element and attribute in the file.
public struct XMPSidecar {
    public static let darktableNS = "http://darktable.sf.net/"
    public static let xmpNS = "http://ns.adobe.com/xap/1.0/"
    public static let rdfNS = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    public var root: XElement

    public init(data: Data) throws {
        root = try XMLTree.parse(data)
        guard description != nil else { throw XMLTree.ParseError(description: "no rdf:Description in sidecar") }
    }

    /// An empty sidecar, as darktable would create.
    public init() {
        let desc = XElement(name: "rdf:Description", attributes: [
            ("rdf:about", ""),
            ("xmlns:xmp", Self.xmpNS),
            ("xmlns:darktable", Self.darktableNS),
            ("darktable:xmp_version", "5"),
        ])
        let rdf = XElement(name: "rdf:RDF", attributes: [("xmlns:rdf", Self.rdfNS)], children: [.element(desc)])
        root = XElement(name: "x:xmpmeta", attributes: [("xmlns:x", "adobe:ns:meta/"), ("x:xmptk", "XMP Core 4.4.0-Exiv2")],
                          children: [.element(rdf)])
    }

    var description: XElement? { root.descendant("rdf:Description") }

    /// A property, whether written as an attribute or a child element.
    func property(_ name: String) -> String? {
        guard let d = description else { return nil }
        return d[attribute: name] ?? d.first(name)?.text
    }

    // MARK: - Reading

    public var history: EditHistory {
        guard let seq = description?.first("darktable:history")?.first("rdf:Seq") else {
            return EditHistory(items: [], end: 0, order: order)
        }
        let items: [HistoryItem] = seq.elements.filter { $0.name == "rdf:li" }.compactMap { li in
            func field(_ n: String) -> String? { li[attribute: "darktable:\(n)"] ?? li.first("darktable:\(n)")?.text }
            guard let op = field("operation"), let params = field("params").flatMap(Self.decodeBlob) else { return nil }
            return HistoryItem(
                operation: op, moduleVersion: Int32(field("modversion") ?? "") ?? 0,
                enabled: (field("enabled") ?? "1") != "0", params: params,
                blendVersion: Int32(field("blendop_version") ?? "") ?? 0,
                blendParams: field("blendop_params").flatMap(Self.decodeBlob) ?? Data(),
                multiPriority: Int32(field("multi_priority") ?? "") ?? 0, multiName: field("multi_name") ?? "",
                multiNameHandEdited: (field("multi_name_hand_edited") ?? "0") != "0")
        }
        let end = property("darktable:history_end").flatMap(Int.init) ?? items.count
        return EditHistory(items: items, end: end, order: order)
    }

    var order: ModuleOrder {
        ModuleOrder(version: property("darktable:iop_order_version").flatMap(Int32.init) ?? 4,
                    iopList: property("darktable:iop_order_list"))
    }

    /// Stars 0–5, or -1 for rejected (XMP convention).
    public var rating: Int? { property("xmp:Rating").flatMap(Int.init) }

    public var colorLabels: Set<Int> {
        guard let bag = description?.first("darktable:colorlabels")?.first("rdf:Seq")
            ?? description?.first("darktable:colorlabels")?.first("rdf:Bag") else { return [] }
        return Set(bag.elements.compactMap { Int($0.text) })
    }

    /// Keywords (`dc:subject`). darktable writes its tags here, with hierarchy levels
    /// joined by "|" in `lr:hierarchicalSubject`.
    public var tags: [String] {
        let container = description?.first("lr:hierarchicalSubject") ?? description?.first("dc:subject")
        guard let bag = container?.first("rdf:Bag") ?? container?.first("rdf:Seq") else { return [] }
        return bag.elements.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    // MARK: - Writing

    public mutating func setTags(_ tags: [String]) {
        guard let d = description else { return }
        d.removeChildren(named: "dc:subject")
        d.removeChildren(named: "lr:hierarchicalSubject")
        guard !tags.isEmpty else { return }
        if d[attribute: "xmlns:dc"] == nil { d[attribute: "xmlns:dc"] = "http://purl.org/dc/elements/1.1/" }
        if d[attribute: "xmlns:lr"] == nil { d[attribute: "xmlns:lr"] = "http://ns.adobe.com/lightroom/1.0/" }
        // dc:subject holds the leaf names; lr:hierarchicalSubject the full paths.
        let leaves = XElement(name: "rdf:Bag")
        for t in Array(Set(tags.map { String($0.split(separator: "|").last ?? Substring($0)) })).sorted() {
            leaves.append(XElement(name: "rdf:li", children: [.text(t)]))
        }
        d.append(XElement(name: "dc:subject", children: [.element(leaves)]))
        let paths = XElement(name: "rdf:Bag")
        for t in tags.sorted() { paths.append(XElement(name: "rdf:li", children: [.text(t)])) }
        d.append(XElement(name: "lr:hierarchicalSubject", children: [.element(paths)]))
    }

    public mutating func setHistory(_ history: EditHistory) {
        guard let d = description else { return }
        if d[attribute: "xmlns:darktable"] == nil { d[attribute: "xmlns:darktable"] = Self.darktableNS }
        d[attribute: "darktable:history_end"] = String(history.end)
        d[attribute: "darktable:iop_order_version"] = String(history.order.version)
        d[attribute: "darktable:iop_order_list"] = history.order.iopList
        for n in ["darktable:history_end", "darktable:iop_order_version", "darktable:iop_order_list", "darktable:history"] {
            d.removeChildren(named: n)
        }
        let seq = XElement(name: "rdf:Seq")
        for (num, item) in history.items.enumerated() {
            var attrs: [(String, String)] = [
                ("darktable:num", String(num)),
                ("darktable:operation", item.operation),
                ("darktable:enabled", item.enabled ? "1" : "0"),
                ("darktable:modversion", String(item.moduleVersion)),
                ("darktable:params", Self.encodeBlob(item.params)),
                ("darktable:multi_name", item.multiName),
                ("darktable:multi_name_hand_edited", item.multiNameHandEdited ? "1" : "0"),
                ("darktable:multi_priority", String(item.multiPriority)),
            ]
            attrs.append(("darktable:blendop_version", String(item.blendVersion)))
            if !item.blendParams.isEmpty {
                attrs.append(("darktable:blendop_params", Self.encodeBlob(item.blendParams)))
            }
            seq.append(XElement(name: "rdf:li", attributes: attrs))
        }
        d.append(XElement(name: "darktable:history", children: [.element(seq)]))
    }

    public mutating func setRating(_ stars: Int, rejected: Bool) {
        guard let d = description else { return }
        if d[attribute: "xmlns:xmp"] == nil { d[attribute: "xmlns:xmp"] = Self.xmpNS }
        d.removeChildren(named: "xmp:Rating")
        d[attribute: "xmp:Rating"] = rejected ? "-1" : String(clamp(stars, 0, 5))
    }

    public mutating func setColorLabels(_ labels: Set<Int>) {
        guard let d = description else { return }
        d.removeChildren(named: "darktable:colorlabels")
        guard !labels.isEmpty else { return }
        let seq = XElement(name: "rdf:Seq")
        for l in labels.sorted() { seq.append(XElement(name: "rdf:li", children: [.text(String(l))])) }
        d.append(XElement(name: "darktable:colorlabels", children: [.element(seq)]))
    }

    public func data() -> Data {
        Data(XMLTree.serialize(root, declaration: "<?xml version=\"1.0\" encoding=\"UTF-8\"?>").utf8)
    }

    // MARK: - Blob encoding

    /// darktable writes blobs as lowercase hex, or as "gz" + a two-digit compression
    /// factor + base64 of zlib-compressed bytes for large ones.
    public static func decodeBlob(_ s: String) -> Data? {
        let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("gz") {
            let chars = Array(s)
            guard chars.count > 4, let factor = Int(String(chars[2...3])),
                  let compressed = Data(base64Encoded: String(chars[4...])) else { return nil }
            return Zlib.decompress(compressed, sizeHint: max(1, factor) * compressed.count)
        }
        guard s.count % 2 == 0 else { return nil }
        var out = Data(capacity: s.count / 2)
        var it = s.utf8.makeIterator()
        while let hi = it.next(), let lo = it.next() {
            guard let h = hexValue(hi), let l = hexValue(lo) else { return nil }
            out.append(h << 4 | l)
        }
        return out
    }

    static func hexValue(_ c: UInt8) -> UInt8? {
        switch c {
        case 48...57: return c - 48
        case 97...102: return c - 87
        case 65...70: return c - 55
        default: return nil
        }
    }

    /// Encodes like darktable's default ("only large entries" compressed, over 100 bytes).
    public static func encodeBlob(_ data: Data) -> String {
        if data.count > 100 {
            let compressed = Zlib.compress(data)
            let factor = min(data.count / max(compressed.count, 1) + 1, 99)
            return "gz" + String(format: "%02d", factor) + compressed.base64EncodedString()
        }
        return data.map { String(format: "%02x", $0) }.joined()
    }
}
