// Ported from golang.org/x/net/html (`tokenizer.go` and `parse.go`) (BSD-3-Clause), the parser goquery
// builds its documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for
// Swift/SQLite.

import SwiftSoup

/// Parses scraper pages with SwiftSoup and applies the remaining Go HTML tree rules.
///
/// Normalize line endings before tokenization. SwiftSoup 2.15 already drops the first line
/// feed in pre, listing and textarea. Removing it again would lose intentional blank lines.
/// After parsing, sort formatting attributes, restore foreign names, and convert HTML image
/// elements to void img elements. The parser guard and tree walk enforce the depth limit.
enum ScraperDocument {
    /// `insertOpenElement`'s limit: the reference refuses a document nested deeper than this.
    static let maxOpenElements = 512

    /// The error `html.Parse` answers for a document past ``maxOpenElements``: `insertOpenElement` panics
    /// there, `parse()` recovers the panic as `html: open stack of elements exceeds 512 nodes`, and
    /// `goquery.NewDocumentFromReader` answers that as the error for the page. The port reads the limit
    /// itself, so a hostile page cannot overflow the process's stack.
    struct TooDeep: Error, Equatable {}

    /// The base URL of the document, read the way both `findContentUsingCustomRules` and
    /// `ExtractContent` read it: the first `head base` element, its `href` trimmed as Go's
    /// `strings.TrimSpace` (``UnicodeSpace``), kept only when `URLRules.isAbsoluteURL` answers true.
    /// Without an element, without an `href` attribute, or with a value that is not absolute, the
    /// answer is `""` and the caller falls back to the page.
    static func baseURL(of document: Document) throws -> String {
        guard let base = try document.select("head base").first(), base.hasAttr("href") else {
            return ""
        }
        let hrefValue = UnicodeSpace.trim(try base.attr("href"))
        return URLRules.isAbsoluteURL(hrefValue) ? hrefValue : ""
    }

    /// `addFormattingElement`: the formatting elements the tree builder sorts when it inserts one in body.
    private static let formattingElements: Set<String> = [
        "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt", "u",
    ]

    /// Parses `html` as `goquery.NewDocumentFromReader` would.
    ///
    /// - Parameter html: The decoded page.
    /// - Returns: The document, with the input's line endings normalized, the leading newline of each
    ///   `pre`, `listing` and `textarea` dropped, the attributes of each formatting element sorted, and the
    ///   foreign names the reference's tables give.
    /// - Throws: The failure SwiftSoup reports for a document it cannot parse, and ``TooDeep`` for a document
    ///   nested past ``maxOpenElements``. The limit is read on the tree SwiftSoup built, which is the
    ///   reference's stack of open elements whenever the element was inserted where it was opened: foster
    ///   parenting and the adoption agency can make the two differ.
    static func parse(_ html: String) throws -> Document {
        let normalized = normalizedLineEndings(html)
        let order = ForeignAttributeOrder()
        try ScraperFormattingGuard.check(normalized, onStartTag: order.record)
        let document = try SwiftSoup.parse(normalized)

        try checkOpenElementLimit(document)

        try applyInsertionRules(document, context: .html, order: order)
        return document
    }

    /// The depth of every element, walked with an explicit stack so a hostile page reaches ``TooDeep``
    /// instead of the process's stack. The document node is not one of the open elements, so `html` is at
    /// depth 1 and each element child one deeper; a void element counts too, because the reference pushes it
    /// on the stack and reads the limit there before it pops it.
    private static func checkOpenElementLimit(_ root: Element) throws {
        var stack: [(Element, Int)] = [(root, 0)]
        while let (element, depth) = stack.popLast() {
            if depth > maxOpenElements {
                throw TooDeep()
            }
            for child in element.getChildNodes() {
                if let child = child as? Element {
                    stack.append((child, depth + 1))
                }
            }
        }
    }

    /// CR LF and a lone CR as LF, read by Unicode scalar: Swift reads CR LF as one character, which a
    /// character-based replacement would miss. ``ScraperFormattingGuard/check`` reads the page through the same
    /// preprocessing, so the tokens it counts are the tokens the reference counts.
    private static func normalizedLineEndings(_ html: String) -> String {
        guard html.unicodeScalars.contains("\r") else { return html }

        var out = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in html.unicodeScalars {
            if scalar == "\r" {
                out.append("\n")
                previousWasCR = true
                continue
            }
            if scalar == "\n" && previousWasCR {
                previousWasCR = false
                continue
            }
            previousWasCR = false
            out.append(scalar)
        }
        return String(out)
    }

    /// The names the tree builder gives each element, read from the root down: a formatting element in HTML
    /// context has its attributes sorted, and an element in foreign content gets the names its table gives.
    private static func applyInsertionRules(_ element: Element, context: ScraperForeignContent.Context,
        order: ForeignAttributeOrder) throws {
        for child in element.getChildNodes() {
            guard let child = child as? Element else { continue }
            try applyInsertionRule(to: child, parent: element, parentContext: context, order: order)
        }
    }

    /// One element read with the three rules. The content an `image` carried is no longer under it once the
    /// element is void, so each part of it is read with the parent's context, as the reference reads the
    /// siblings the element put there.
    private static func applyInsertionRule(to element: Element, parent: Element,
        parentContext: ScraperForeignContent.Context, order: ForeignAttributeOrder) throws {
        let context = ScraperForeignContent.context(of: element, parent: parent, parentContext: parentContext)
        let sourceKeys = order.take(for: element)
        switch context {
        case .html:
            if formattingElements.contains(element.tagName()) {
                try sortAttributes(element)
            }
            if element.tagName() == "image" {
                let content = element.getChildNodes()
                try readImageAsImg(element, content: content)
                for node in content {
                    if let moved = node as? Element {
                        try applyInsertionRule(to: moved, parent: parent, parentContext: parentContext, order: order)
                    }
                }
                return
            }
        case .svg, .math:
            try adjustNames(element, context, sourceKeys: sourceKeys)
        }
        try applyInsertionRules(element, context: context, order: order)
    }

    /// `inBodyIM`'s name for an `image` start tag, read in HTML context: the element is void, so the tree
    /// builder cannot put content inside it and what was read inside it goes after the element, in the order it
    /// came. `image` is an SVG element, so in foreign content the rule does not read it and the name it has is
    /// the one the foreign table gives.
    private static func readImageAsImg(_ element: Element, content: [Node]) throws {
        try element.tagName("img")
        guard !content.isEmpty, let parent = element.parent() else { return }
        for node in content {
            try node.remove()
        }
        let index = parent.getChildNodes().firstIndex(where: { $0 === element }) ?? 0
        try parent.insertChildren(index + 1, content)
    }

    /// `attrCompare`, on the attributes of one formatting element: by key then by value, both as bytes. The
    /// namespace it compares first is always empty here, because the reference gives an attribute a namespace
    /// only in foreign content and the sort runs on the elements read in HTML context. An element with fewer
    /// than two attributes is already in order.
    private static func sortAttributes(_ element: Element) throws {
        let attributes = element.getAttributes()?.asList() ?? []
        guard attributes.count >= 2 else { return }

        let sorted = attributes.sorted { lhs, rhs in
            let leftKey = lhs.getKeyUTF8()
            let rightKey = rhs.getKeyUTF8()
            if leftKey != rightKey {
                return leftKey.lexicographicallyPrecedes(rightKey)
            }
            return lhs.getValueUTF8().lexicographicallyPrecedes(rhs.getValueUTF8())
        }
        if (sorted.map { $0.getKeyUTF8() }) == (attributes.map { $0.getKeyUTF8() }) {
            return
        }
        try writeAttributes(element, sorted.map { ($0.getKeyUTF8(), $0.getValueUTF8()) })
    }

    /// SwiftSoup appends each recased SVG or MathML attribute to the end of the tag.
    /// Go renames it in place. Save only candidate key sequences during the existing
    /// token pass. Match repeated tags in document order, keeping all values from the DOM.
    private final class ForeignAttributeOrder {
        private struct Tag: Hashable {
            let name: String
            let keys: Set<String>
        }

        private var orders: [Tag: ArraySlice<[String]>] = [:]

        func record(_ token: HTMLToken) {
            guard token.attributes.count > 1, token.attributes.contains(where: {
                ScraperForeignContent.svgAttributeNames[$0.name] != nil ||
                ScraperForeignContent.mathMLAttributeNames[$0.name] != nil
            }) else { return }
            let keys = token.attributes.map(\.name)
            let tag = Tag(name: token.name, keys: Set(keys))
            orders[tag, default: []].append(keys)
        }

        func take(for element: Element) -> [String]? {
            guard !orders.isEmpty, let attributes = element.getAttributes(), attributes.size() > 1 else {
                return nil
            }
            let keys = attributes.asList().map { $0.getKey().lowercased() }
            let tag = Tag(name: element.tagNameNormal(), keys: Set(keys))
            guard let source = orders[tag]?.popFirst(), source != keys,
                  source.count == tag.keys.count, keys.count == tag.keys.count else { return nil }
            return source
        }
    }

    /// Restore the original attribute order and the names from the foreign content tables.
    private static func adjustNames(_ element: Element, _ context: ScraperForeignContent.Context,
        sourceKeys: [String]?) throws {
        let name = ScraperForeignContent.tagName(of: element, context)
        if name != element.tagName() {
            try element.tagName(name)
        }
        let attributes = element.getAttributes()?.asList() ?? []
        let ordered: [Attribute]
        if let sourceKeys {
            let byKey = Dictionary(uniqueKeysWithValues: attributes.map { ($0.getKey().lowercased(), $0) })
            ordered = sourceKeys.compactMap { byKey[$0] }
        } else {
            ordered = attributes
        }
        let renamed = ordered.map {
            (Array(ScraperForeignContent.attributeName($0.getKey(), context).utf8), $0.getValueUTF8())
        }
        if (renamed.map { $0.0 }) == (attributes.map { $0.getKeyUTF8() }) {
            return
        }
        try writeAttributes(element, renamed)
    }

    /// Writes `keysAndValues` as the element's attributes, in that order. SwiftSoup's public API cannot
    /// change a key in place, so the attributes are taken, removed and put back.
    private static func writeAttributes(_ element: Element, _ keysAndValues: [([UInt8], [UInt8])]) throws {
        guard let attributes = element.getAttributes() else { return }
        attributes.removeAll(keys: attributes.asList().map { $0.getKeyUTF8() })
        for (key, value) in keysAndValues {
            try attributes.put(key, value)
        }
    }
}
