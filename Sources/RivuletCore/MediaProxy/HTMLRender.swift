// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from golang.org/x/net/html (`render.go`) (BSD-3-Clause), the renderer the Miniflux media
// proxy writes its document through (internal/mediaproxy, Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// `html.Render` for the tree the fragment builder builds: what goquery's `Html()` writes for the
/// children of a node.
///
/// A text node and an attribute value are escaped with the six characters `html.EscapeString`
/// knows, except the text inside the elements whose text the renderer writes as it is. A void
/// element is closed with `/>`, and a `pre`, `listing` or `textarea` whose text starts with a
/// newline gets a second one in front, so the parser that reads the output does not drop it.
///
/// What the reference renders and this tree cannot hold: comments, which the builder does not keep
/// (the media proxy reads content the sanitizer wrote, which has none), and attribute namespaces.
enum HTMLRender {
    /// `voidElements`: the elements written as one tag with no end tag.
    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "keygen", "link", "meta", "param",
        "source", "track", "wbr",
    ]

    /// `childTextNodesAreLiteral`: the elements whose text is written as it is.
    static let literalTextElements: Set<String> = [
        "iframe", "noembed", "noframes", "noscript", "plaintext", "script", "style", "xmp",
    ]

    /// The elements whose leading newline is doubled.
    private static let newlineElements: Set<String> = ["pre", "listing", "textarea"]

    /// The children of `node`, one after the other: goquery's `Html()`.
    static func innerHTML(of node: HTMLNode) -> String {
        var out = ""
        for child in node.children {
            render(&out, child)
        }
        return out
    }

    private static func render(_ out: inout String, _ node: HTMLNode) {
        switch node.kind {
        case .document:
            for child in node.children {
                render(&out, child)
            }
        case .text:
            out += HTMLEscape.escapeString(node.text)
        case .element:
            renderElement(&out, node)
        }
    }

    private static func renderElement(_ out: inout String, _ node: HTMLNode) {
        out += "<" + node.name
        for attribute in node.attributes {
            out += " " + attribute.name + "=\"" + HTMLEscape.escapeString(attribute.value) + "\""
        }
        if voidElements.contains(node.name) {
            out += "/>"
            return
        }
        out += ">"

        if let first = node.firstChild, first.kind == .text, first.text.hasPrefix("\n"),
            newlineElements.contains(node.name) {
            out += "\n"
        }

        let literal = literalTextElements.contains(node.name)
        for child in node.children {
            if literal && child.kind == .text {
                out += child.text
            } else {
                render(&out, child)
            }
        }
        out += "</" + node.name + ">"
    }
}
