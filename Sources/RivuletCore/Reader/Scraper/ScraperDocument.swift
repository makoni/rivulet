// Ported from golang.org/x/net/html (`tokenizer.go` and `parse.go`) (BSD-3-Clause), the parser goquery
// builds its documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for
// Swift/SQLite.

import SwiftSoup

/// The SwiftSoup document the scraper reads a page into, with the five steps of the HTML parsing rules
/// that `golang.org/x/net/html` applies and SwiftSoup's parser does not.
///
/// The first is the preprocessing of the input stream: a CR LF pair and a lone CR become one LF before
/// anything is tokenized, so no text, attribute value or comment holds a CR the page did not write as
/// a character reference. The second is the tree builder's rule for `pre`, `listing` and `textarea`: a
/// newline that is the first text of the element is dropped, because the start tag's line ending is not
/// content. The third and the fourth are the names the tree builder gives an element when it inserts it:
/// the attributes of a formatting element in HTML context are sorted, and foreign content restores the
/// case its tables give a tag name and an attribute key. Both are read on the whole tree after the parse,
/// which is where ``ScraperForeignContent`` and the pins in `ScraperDocumentTests` read them. The fifth is
/// the limit on the stack of open elements, which SwiftSoup has no equivalent of: ``TooDeep``.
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

    /// The elements whose first newline the tree builder drops.
    private static let leadingNewlineElements = "pre, listing, textarea"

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
        let document = try SwiftSoup.parse(normalizedLineEndings(html))

        try checkOpenElementLimit(document)

        for element in try document.select(leadingNewlineElements) {
            // Only the element's first child counts: a comment before the newline keeps it, as the
            // reference's check is that the element has no child yet when the text arrives.
            guard let first = element.getChildNodes().first as? TextNode else { continue }
            let text = first.getWholeText()
            if text.hasPrefix("\n") {
                first.text(String(text.dropFirst()))
            }
        }

        try applyInsertionRules(document, context: .html)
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
    /// character-based replacement would miss.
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
    private static func applyInsertionRules(_ element: Element, context: ScraperForeignContent.Context) throws {
        for child in element.getChildNodes() {
            guard let child = child as? Element else { continue }
            let childContext = ScraperForeignContent.context(of: child, parent: element, parentContext: context)
            switch childContext {
            case .html:
                if formattingElements.contains(child.tagName()) {
                    try sortAttributes(child)
                }
            case .svg, .math:
                try adjustNames(child, childContext)
            }
            try applyInsertionRules(child, context: childContext)
        }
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

    /// The tag name and the attribute keys the foreign table gives `element`, in the order they were read.
    private static func adjustNames(_ element: Element, _ context: ScraperForeignContent.Context) throws {
        let name = ScraperForeignContent.tagName(of: element, context)
        if name != element.tagName() {
            try element.tagName(name)
        }
        let attributes = element.getAttributes()?.asList() ?? []
        let renamed = attributes.map {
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
