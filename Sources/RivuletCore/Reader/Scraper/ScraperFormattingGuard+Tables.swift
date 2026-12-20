// Ported from golang.org/x/net/html (`parse.go`) (BSD-3-Clause), the tree builder goquery builds its
// documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for Swift/SQLite.

import Foundation

extension ScraperFormattingGuard.Reader {
    /// `defaultScopeStopTags` for an element read in HTML context, the namespace it checks first being empty
    /// here because the guard's stack only holds HTML elements.
    static let defaultScopeStops: Set<String> = [
        "applet", "caption", "html", "table", "td", "th", "marquee", "object", "template", "select",
    ]

    static let defaultScope = Scope(stops: defaultScopeStops)
    static let buttonScope = Scope(stops: defaultScopeStops.union(["button"]))
    static let listItemScope = Scope(stops: defaultScopeStops.union(["ol", "ul"]))
    static let tableScope = Scope(stops: ["html", "table", "template"])
    static let rowScope = Scope(stops: ["html", "tr", "template"])
    static let tableBodyScope = Scope(stops: ["html", "tbody", "tfoot", "thead", "template"])

    /// `isSpecialElementMap`, for an element read in HTML context: a foreign element is never special, because
    /// its namespace is not empty, and the guard's stack only holds HTML elements.
    static let specialNames: Set<String> = [
        "address", "applet", "area", "article", "aside", "base", "basefont", "bgsound", "blockquote", "body",
        "br", "button", "caption", "center", "col", "colgroup", "dd", "details", "dir", "div", "dl", "dt",
        "embed", "fieldset", "figcaption", "figure", "footer", "form", "frame", "frameset", "h1", "h2", "h3",
        "h4", "h5", "h6", "head", "header", "hgroup", "hr", "html", "img", "input", "keygen", "li",
        "link", "listing", "main", "marquee", "menu", "meta", "nav", "noembed", "noframes", "noscript",
        "object", "ol", "p", "param", "plaintext", "pre", "script", "section", "select", "source", "style",
        "summary", "table", "tbody", "td", "template", "textarea", "tfoot", "th", "thead", "title", "tr",
        "track", "ul", "wbr", "xmp",
    ]

    /// `formattingElements`, as `ScraperDocument` reads it.
    static let formattingElements: Set<String> = [
        "a", "b", "big", "code", "em", "font", "i", "nobr", "s", "small", "strike", "strong", "tt", "u",
    ]

    /// The elements `inBodyIM` appends a marker for, which is also the one `inHeadIM` appends for `template`.
    static let markerNames: Set<String> = ["applet", "marquee", "object", "template"]

    /// The names `inBodyIM` pops an open paragraph for, its list of start tags.
    static let blockStartNames: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "details", "dialog", "dir", "div", "dl",
        "fieldset", "figcaption", "figure", "footer", "header", "hgroup", "main", "menu", "nav", "ol", "p",
        "search", "section", "summary", "ul",
    ]

    /// The same list for end tags, which is read with `defaultScope` instead, and which keeps `button`,
    /// `listing`, `pre` and `select` and drops `p`.
    static let blockEndNames: Set<String> = [
        "address", "article", "aside", "blockquote", "button", "center", "details", "dialog", "dir", "div",
        "dl", "fieldset", "figcaption", "figure", "footer", "header", "hgroup", "listing", "main", "menu",
        "nav", "ol", "pre", "search", "section", "select", "summary", "ul",
    ]

    /// The names `inBodyIM` walks back to for an implied list item, which are the three it skips.
    static let listWalkNames: Set<String> = ["address", "div", "p"]

    /// `h1` to `h6`, in the order `inBodyIM` reads them for an end tag.
    static let headNames: [String] = ["h1", "h2", "h3", "h4", "h5", "h6"]

    /// The elements `inHeadIM` inserts and takes straight off the stack again.
    static let headVoidNames: Set<String> = ["base", "basefont", "bgsound", "link", "meta"]

    /// The names both head modes share: the ones `inBodyIM` reads through `inHeadIM`.
    static let headReprocessNames: Set<String> = [
        "base", "basefont", "bgsound", "link", "meta", "noframes", "script", "style", "template", "title",
    ]

    /// The names `afterHeadIM` reads as an implied end tag for body, which is where `br` and the document
    /// tags insert the body.
    static let brAndDocumentNames: Set<String> = ["body", "html", "br"]

    /// The elements the reference reads as raw text, which is where it enters `textIM`.
    static let rawTextNames: Set<String> = [
        "textarea", "title", "style", "script", "xmp", "iframe", "noembed", "noframes", "noscript",
        "plaintext",
    ]

    /// The names `inTableIM` inserts, with `col` read as its implied `colgroup`. The three it implies a
    /// `tbody` for are read by the table-body mode.
    static let tableInsertNames: Set<String> = ["caption", "colgroup", "tbody", "tfoot", "thead"]

    /// The names `inBodyIM` ignores, because they belong to the table modes.
    static let tableOnlyNames: Set<String> = [
        "caption", "col", "colgroup", "frame", "head", "tbody", "td", "tfoot", "th", "thead", "tr",
    ]

    /// The names the cell and the table-body modes close a cell or an open row for.
    static let cellStartNames: Set<String> = [
        "caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr",
    ]

    static let voidNames: Set<String> = [
        "area", "br", "col", "embed", "hr", "img", "input", "keygen", "link", "meta", "param", "source",
        "track", "wbr",
    ]

    /// `generateImpliedEndTags`.
    static let impliedEndNames: Set<String> = [
        "dd", "dt", "li", "optgroup", "option", "p", "rb", "rp", "rt", "rtc",
    ]

    /// `attrCompare`, on the attributes of one entry: by key then by value, both as bytes. The namespace it
    /// compares first is always empty here, because the reference gives an attribute a namespace only in foreign
    /// content. An entry with fewer than two attributes is already in order.
    static func sortAttributes(_ attributes: [HTMLAttribute]) -> [HTMLAttribute] {
        attributes.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.value < $1.value
        }
    }

    /// `slices.Equal` on the attributes of two entries, the ones the Noah's Ark clause compares.
    static func attributesEqual(_ left: [HTMLAttribute], _ right: [HTMLAttribute]) -> Bool {
        guard left.count == right.count else { return false }
        for index in left.indices {
            if left[index].name != right[index].name || left[index].value != right[index].value {
                return false
            }
        }
        return true
    }
}
