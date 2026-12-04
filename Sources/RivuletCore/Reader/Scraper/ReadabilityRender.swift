// Ported from golang.org/x/net/html (`render.go`) (BSD-3-Clause), the renderer goquery's `Html()` writes
// through in Miniflux internal/reader/readability (Apache-2.0); adapted for Swift/SQLite.

import SwiftSoup

/// `html.Render` over a SwiftSoup tree: what goquery's `Html()` writes for the children of an element,
/// which is how the reference's readability writes the article it extracts.
///
/// The rules are ``HTMLRender``'s, read on SwiftSoup's node types: a text node is escaped with the six
/// characters `html.EscapeString` knows, except inside the elements whose text the renderer writes as it
/// is; SwiftSoup keeps the text of `script` and `style` as a data node, which is written as it is; a
/// comment is written as `<!--data-->`; a void element is closed with `/>`; and a `pre`, `listing` or
/// `textarea` whose first child is text starting with a newline gets a second newline in front.
enum ReadabilityRender {
    /// The children of `element`, one after the other: goquery's `Html()`.
    static func innerHTML(of element: Element) -> String {
        var out = ""
        for child in element.getChildNodes() {
            render(&out, child, literal: HTMLRender.literalTextElements.contains(element.tagName()))
        }
        return out
    }

    /// `element` itself, written by the same rules as its children: goquery's `OuterHtml`, which is
    /// `html.Render` on the node. This is what the scraper's rules path writes for every selected
    /// element, where SwiftSoup's `outerHtml()` would pretty-print.
    static func outerHTML(of element: Element) -> String {
        var out = ""
        renderElement(&out, element)
        return out
    }

    private static func render(_ out: inout String, _ node: Node, literal: Bool) {
        if let text = node as? TextNode {
            out += literal ? text.getWholeText() : HTMLEscape.escapeString(text.getWholeText())
        } else if let data = node as? DataNode {
            out += literal ? data.getWholeData() : HTMLEscape.escapeString(data.getWholeData())
        } else if let comment = node as? Comment {
            out += "<!--" + comment.getData() + "-->"
        } else if let element = node as? Element {
            renderElement(&out, element)
        }
    }

    private static func renderElement(_ out: inout String, _ element: Element) {
        let name = element.tagName()
        out += "<" + name
        if let attributes = element.getAttributes() {
            for attribute in attributes {
                out += " " + attribute.getKey() + "=\"" + HTMLEscape.escapeString(attribute.getValue()) + "\""
            }
        }
        if HTMLRender.voidElements.contains(name) {
            out += "/>"
            return
        }
        out += ">"

        if let first = element.getChildNodes().first as? TextNode, first.getWholeText().hasPrefix("\n"),
            HTMLRender.newlineElements.contains(name) {
            out += "\n"
        }

        let literal = HTMLRender.literalTextElements.contains(name)
        for child in element.getChildNodes() {
            render(&out, child, literal: literal)
        }
        out += "</" + name + ">"
    }
}
