// Ported from golang.org/x/net/html (`render.go`) (BSD-3-Clause), the renderer goquery's `Html()` writes
// through in Miniflux internal/reader/readability (Apache-2.0); adapted for Swift/SQLite.

import SwiftSoup

/// `html.Render` over a SwiftSoup tree: what goquery's `Html()` writes for the children of an element,
/// which is how the reference's readability writes the article it extracts.
///
/// The rules are ``HTMLRender``'s, read on SwiftSoup's node types: a text node is escaped with the six
/// characters `html.EscapeString` knows, except inside the elements whose text the renderer writes as it
/// is; SwiftSoup keeps the text of `script` and `style` as a data node, which is written as it is; a comment
/// is written as `<!--data-->` with the data escaped by `escapeComment`; a void element is closed with `/>`;
/// and a `pre`, `listing` or `textarea` whose first child is text starting with a newline gets a second
/// newline in front.
enum ReadabilityRender {
    /// `childTextNodesAreLiteral`, without `noscript`. The reference writes a `noscript` text node as it is
    /// because Go's parser keeps its content as raw text it never decoded; SwiftSoup keeps `noscript` content
    /// as markup (`docs/parity.md`, "Scraper (stage 9)"), so the text node here holds decoded text and writing
    /// it as it is would turn escaped text back into markup.
    private static let literalTextElements = HTMLRender.literalTextElements.subtracting(["noscript"])

    /// The children of `element`, one after the other: goquery's `Html()`.
    static func innerHTML(of element: Element) -> String {
        var out = ""
        for child in element.getChildNodes() {
            // `render` turns the plaintext abort into success at the top of each call, so a `plaintext` child
            // ends itself and not the children that come after it.
            _ = render(&out, child, literal: false)
        }
        return out
    }

    /// `element` itself, written by the same rules as its children: goquery's `OuterHtml`, which is
    /// `html.Render` on the node. This is what the scraper's rules path writes for every selected element,
    /// where SwiftSoup's `outerHtml()` would pretty-print.
    static func outerHTML(of element: Element) -> String {
        var out = ""
        _ = renderElement(&out, element)
        return out
    }

    /// Writes one node and answers with the plaintext abort, which is `plaintextAbort`: the error `render1`
    /// gives for a `plaintext` element, and the reason no end tag is written for the element it was reached
    /// through. `render` turns it into success, which is why the two functions above ignore the answer.
    @discardableResult
    private static func render(_ out: inout String, _ node: Node, literal: Bool) -> Bool {
        if let text = node as? TextNode {
            out += literal ? text.getWholeText() : HTMLEscape.escapeString(text.getWholeText())
            return false
        }
        if let data = node as? DataNode {
            out += literal ? data.getWholeData() : HTMLEscape.escapeString(data.getWholeData())
            return false
        }
        if let comment = node as? Comment {
            out += "<!--" + escapeComment(comment.getData()) + "-->"
            return false
        }
        if let element = node as? Element {
            return renderElement(&out, element)
        }
        return false
    }

    private static func renderElement(_ out: inout String, _ element: Element) -> Bool {
        let name = element.tagName()
        out += "<" + name
        if let attributes = element.getAttributes() {
            for attribute in attributes {
                out += " " + attribute.getKey() + "=\"" + HTMLEscape.escapeString(attribute.getValue()) + "\""
            }
        }
        if HTMLRender.voidElements.contains(name) {
            out += "/>"
            return false
        }
        out += ">"

        if let first = element.getChildNodes().first as? TextNode, first.getWholeText().hasPrefix("\n"),
            HTMLRender.newlineElements.contains(name) {
            out += "\n"
        }

        let literal = literalTextElements.contains(name)
        for child in element.getChildNodes() {
            if render(&out, child, literal: literal) { return true }
        }
        // `plaintext` must be the last thing in the output: the abort is what keeps its end tag unwritten.
        if name == "plaintext" { return true }
        out += "</" + name + ">"
        return false
    }

    /// `escapeComment`, which knows two characters: `&` is `&amp;` wherever it is, and `>` is `&gt;` only as
    /// the first byte of the data or after `!` or `-`. The reference reads the data as bytes; the two
    /// characters are ASCII, so reading it as scalars answers the same for every other byte.
    private static func escapeComment(_ data: String) -> String {
        var out = ""
        var previous: UnicodeScalar?
        for scalar in data.unicodeScalars {
            switch scalar {
            case "&":
                out += "&amp;"
            case ">":
                if let prev = previous, prev != "!", prev != "-" {
                    out.unicodeScalars.append(scalar)
                } else {
                    out += "&gt;"
                }
            default:
                out.unicodeScalars.append(scalar)
            }
            previous = scalar
        }
        return out
    }
}
