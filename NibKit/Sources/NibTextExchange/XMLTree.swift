import Foundation

/// A small XML element tree built with Foundation's `XMLParser` (namespace aware, no external entities). Element
/// names are matched by local name plus namespace URI, so files that use other prefixes read the same.
final class XNode {
    let ns: String
    let name: String
    /// Attributes by local name (the prefix is dropped); `qualified` keeps the names as written.
    var attributes: [String: String] = [:]
    var qualified: [String: String] = [:]
    var children: [XNode] = []
    /// Character data directly inside this element.
    var text = ""

    init(ns: String, name: String) {
        self.ns = ns
        self.name = name
    }

    func `is`(_ ns: String, _ name: String) -> Bool { self.name == name && self.ns == ns }

    func child(_ ns: String, _ name: String) -> XNode? { children.first { $0.is(ns, name) } }

    func children(_ ns: String, _ name: String) -> [XNode] { children.filter { $0.is(ns, name) } }

    /// The first element below this one (depth first) that matches.
    func descendant(_ ns: String, _ name: String) -> XNode? {
        for c in children {
            if c.is(ns, name) { return c }
            if let d = c.descendant(ns, name) { return d }
        }
        return nil
    }

    func descendants(_ ns: String, _ name: String) -> [XNode] {
        var out: [XNode] = []
        func walk(_ e: XNode) {
            for c in e.children {
                if c.is(ns, name) { out.append(c) }
                walk(c)
            }
        }
        walk(self)
        return out
    }

    /// An attribute by local name; when several prefixes share it, `prefix:name` picks one.
    func attr(_ name: String, prefix: String? = nil) -> String? {
        if let prefix, let v = qualified[prefix + ":" + name] { return v }
        return attributes[name]
    }

    /// `w:val` and friends.
    var val: String? { attr("val") }

    /// Concatenated text of this element and everything below it.
    var allText: String { text + children.map(\.allText).joined() }

    struct ParseResult {
        var root: XNode?
        var error: Error?
    }

    /// Parses `data`. A damaged file returns what was read before the error along with the error.
    /// More than `maxElements` elements stop the parse with `XMLTreeError.tooLarge` and no tree.
    static func parse(_ data: Data, maxDepth: Int = 256, maxElements: Int = TextImportLimits.maxXMLElements) -> ParseResult {
        let builder = Builder(maxDepth: maxDepth, maxElements: maxElements)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
        parser.delegate = builder
        let ok = parser.parse()
        if builder.tooLarge { return ParseResult(root: nil, error: XMLTreeError.tooLarge) }
        return ParseResult(root: builder.root, error: ok ? nil : (parser.parserError ?? builder.error ?? XMLTreeError.malformed))
    }

    enum XMLTreeError: Error { case malformed, tooDeep, tooLarge }

    final class Builder: NSObject, XMLParserDelegate {
        var root: XNode?
        var stack: [XNode] = []
        var error: Error?
        let maxDepth: Int
        let maxElements: Int
        var elements = 0
        var tooLarge = false
        var skipDepth = 0

        init(maxDepth: Int, maxElements: Int) {
            self.maxDepth = maxDepth
            self.maxElements = maxElements
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            elements += 1
            if elements > maxElements {
                if !tooLarge {
                    tooLarge = true
                    root = nil
                    stack = []
                    parser.abortParsing()
                }
                return
            }
            if skipDepth > 0 || stack.count >= maxDepth {
                skipDepth += 1
                return
            }
            let e = XNode(ns: namespaceURI ?? "", name: elementName)
            for (k, v) in attributeDict {
                e.qualified[k] = v
                let local = k.split(separator: ":").last.map(String.init) ?? k
                // An unprefixed or `w:` attribute wins over another prefix with the same local name.
                if e.attributes[local] == nil || !k.contains(":") || k.hasPrefix("w:") { e.attributes[local] = v }
            }
            if let parent = stack.last { parent.children.append(e) } else if root == nil { root = e }
            stack.append(e)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?) {
            if skipDepth > 0 { skipDepth -= 1; return }
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard skipDepth == 0 else { return }
            stack.last?.text += string
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) { error = parseError }
    }
}
