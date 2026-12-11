import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// A minimal XML element tree, enough to edit XMP sidecars without disturbing what
/// other tools wrote. Names keep their namespace prefixes ("rdf:li"); namespace
/// declarations stay as ordinary attributes.
public final class XElement {
    public var name: String
    /// Attributes in document order.
    public var attributes: [(name: String, value: String)]
    public var children: [XNode]

    public init(name: String, attributes: [(String, String)] = [], children: [XNode] = []) {
        self.name = name
        self.attributes = attributes.map { (name: $0.0, value: $0.1) }
        self.children = children
    }

    public subscript(attribute name: String) -> String? {
        get { attributes.first { $0.name == name }?.value }
        set {
            if let i = attributes.firstIndex(where: { $0.name == name }) {
                if let newValue { attributes[i].value = newValue } else { attributes.remove(at: i) }
            } else if let newValue {
                attributes.append((name: name, value: newValue))
            }
        }
    }

    public var elements: [XElement] { children.compactMap { if case .element(let e) = $0 { return e } else { return nil } } }

    public func first(_ name: String) -> XElement? { elements.first { $0.name == name } }

    /// Depth-first search.
    public func descendant(_ name: String) -> XElement? {
        for e in elements {
            if e.name == name { return e }
            if let found = e.descendant(name) { return found }
        }
        return nil
    }

    public var text: String {
        children.map { if case .text(let t) = $0 { return t } else { return "" } }.joined()
    }

    public func removeChildren(named name: String) {
        children.removeAll { if case .element(let e) = $0 { return e.name == name } else { return false } }
    }

    public func append(_ element: XElement) { children.append(.element(element)) }
}

public enum XNode {
    case element(XElement)
    case text(String)
}

public enum XMLTree {
    public struct ParseError: Error, CustomStringConvertible {
        public let description: String
    }

    public static func parse(_ data: Data) throws -> XElement {
        let delegate = Builder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        guard parser.parse(), let root = delegate.root else {
            throw ParseError(description: parser.parserError?.localizedDescription ?? "invalid XML")
        }
        return root
    }

    final class Builder: NSObject, XMLParserDelegate {
        var stack: [XElement] = []
        var root: XElement?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            // XMLParser hands attributes over as a dictionary, so their original order is
            // lost; sort them so output is at least stable, with namespace declarations first.
            let attrs = attributes.sorted { a, b in
                let ax = a.key.hasPrefix("xmlns"), bx = b.key.hasPrefix("xmlns")
                return ax != bx ? ax : a.key < b.key
            }
            let e = XElement(name: qualifiedName ?? name, attributes: attrs.map { ($0.key, $0.value) })
            stack.last?.append(e)
            if root == nil { root = e }
            stack.append(e)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            stack.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard let top = stack.last else { return }
            // XMLParser delivers text in pieces (it splits at entities like &amp;).
            if case .text(let previous)? = top.children.last {
                top.children[top.children.count - 1] = .text(previous + string)
            } else {
                top.children.append(.text(string))
            }
        }
    }

    public static func serialize(_ root: XElement, declaration: String? = nil) -> String {
        var out = declaration.map { $0 + "\n" } ?? ""
        write(root, into: &out, indent: 0)
        out += "\n"
        return out
    }

    static func write(_ e: XElement, into out: inout String, indent: Int) {
        let pad = String(repeating: " ", count: indent)
        out += "\(pad)<\(e.name)"
        let multiline = e.attributes.count > 1
        for a in e.attributes {
            out += multiline ? "\n\(pad)   " : " "
            out += "\(a.name)=\"\(escape(a.value))\""
        }
        let meaningful = e.children.filter {
            if case .text(let t) = $0 { return !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return true
        }
        if meaningful.isEmpty { out += "/>"; return }
        out += ">"
        if meaningful.count == 1, case .text(let t) = meaningful[0] {
            out += escape(t) + "</\(e.name)>"
            return
        }
        for child in meaningful {
            switch child {
            case .element(let c): out += "\n"; write(c, into: &out, indent: indent + 1)
            case .text(let t): out += escape(t.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        out += "\n\(pad)</\(e.name)>"
    }

    static func escape(_ s: String) -> String {
        var r = ""
        for ch in s {
            switch ch {
            case "&": r += "&amp;"
            case "<": r += "&lt;"
            case ">": r += "&gt;"
            case "\"": r += "&quot;"
            default: r.append(ch)
            }
        }
        return r
    }
}
