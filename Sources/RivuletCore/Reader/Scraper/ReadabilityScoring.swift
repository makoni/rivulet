// Ported from Miniflux internal/reader/readability/readability.go (Apache-2.0); adapted for
// Swift/SQLite.

import SwiftSoup

/// `candidate`: one element and the score readability gives it. A class, because the reference keeps
/// pointers in its map and adds to a candidate's score after it is stored.
final class ReadabilityCandidate {
    /// The element; `nil` for the empty selection `scoreNode` can be handed.
    let element: Element?

    /// `score`: the points the candidate has; the extraction adds to it after the candidate is stored.
    var score: Float

    /// Creates a candidate for `element` with `score`.
    init(element: Element?, score: Float) {
        self.element = element
        self.score = score
    }
}

/// The scoring helpers of readability: the keyword lists the score is read from, and the rules that
/// give an element its score.
enum ReadabilityScoring {
    /// `positiveKeywords`: the class or id that earns 25 points.
    static let positiveKeywords: [String] = [
        "article", "blog", "body", "content", "entry", "h-entry", "hentry", "main", "page",
        "pagination", "post", "story", "text",
    ]

    /// `negativeKeywords`: the class or id that costs 25 points; `weight` checks this list first, so it
    /// wins over `positiveKeywords`.
    static let negativeKeywords: [String] = [
        "author", "banner", "byline", "com-", "combx", "comment", "contact", "dateline", "foot",
        "hid", "masthead", "media", "meta", "modal", "outbrain", "promo", "related", "scroll",
        "share", "shopping", "shoutbox", "sidebar", "skyscraper", "sponsor", "tags", "tool",
        "widget", "writtenby",
    ]

    /// `strongCandidatesToRemove`: the words that remove a candidate without any further check.
    static let strongCandidatesToRemove: [String] = ["popupbody", "-ad", "g-plus"]

    /// `maybeCandidateToRemove`: the words that make an `unlikelyCandidateToRemove` match a
    /// false-positive, so the candidate stays.
    static let maybeCandidatesToRemove: [String] = [
        "and", "article", "body", "column", "main", "shadow", "content",
    ]

    /// `unlikelyCandidateToRemove`: the words that remove a candidate unless `maybeCandidatesToRemove`
    /// says the match is a false-positive.
    static let unlikelyCandidatesToRemove: [String] = [
        "banner", "breadcrumbs", "combx", "comment", "community", "cover-wrap", "disqus", "extra",
        "foot", "header", "legends", "menu", "modal", "related", "remark", "replies", "rss",
        "shoutbox", "sidebar", "skyscraper", "social", "sponsor", "supplemental", "ad-break",
        "agegate", "pagination", "pager", "popup", "yom-remote",
    ]

    /// `getWeight`: 25 for a value with a positive keyword, -25 for one with a negative keyword, 0 for
    /// neither, the first matching list wins in the reference's order.
    static func weight(_ value: String) -> Float {
        let lowered = value.lowercased()
        for keyword in negativeKeywords {
            if lowered.contains(keyword) {
                return -25
            }
        }
        for keyword in positiveKeywords {
            if lowered.contains(keyword) {
                return 25
            }
        }
        return 0
    }

    /// `shouldRemoveCandidate`: a value with a strong word is always removed; one with an unlikely
    /// word is removed only when a `maybeCandidateToRemove` match says the value is not a
    /// false-positive.
    static func shouldRemoveCandidate(_ value: String) -> Bool {
        let lowered = value.lowercased()

        // The reference checks the strong list first: those words have no false-positives.
        for keyword in strongCandidatesToRemove {
            if lowered.contains(keyword) {
                return true
            }
        }

        let isFalsePositive = maybeCandidatesToRemove.contains(where: { lowered.contains($0) })
        for keyword in unlikelyCandidatesToRemove {
            if lowered.contains(keyword) {
                return !isFalsePositive
            }
        }
        return false
    }

    /// `containsSentence`: content that ends with a period or has one followed by a space.
    static func containsSentence(_ content: String) -> Bool {
        // Read on bytes, as Go's `strings` functions are: Swift compares characters, and a combining
        // mark after the full stop would make it part of another character.
        let bytes = Array(content.utf8)
        if bytes.last == UInt8(ascii: ".") { return true }
        return bytes.indices.dropLast().contains {
            bytes[$0] == UInt8(ascii: ".") && bytes[$0 + 1] == UInt8(ascii: " ")
        }
    }

    /// `getSelectionLength`: the sum, over the nodes, of the UTF-8 byte count of every text under them,
    /// because Go's `len()` counts bytes.
    static func textLength(of nodes: [Node]) -> Int {
        sum(on: nodes, { $0.utf8.count })
    }

    /// goquery's `Text()`: the concatenation, depth first and in document order, of every
    /// `TextNode.getWholeText()` and `DataNode.getWholeData()` under the element. SwiftSoup's `text()`
    /// collapses whitespace runs, which goquery does not, so the port walks the tree itself.
    static func text(of element: Element) -> String {
        var out = ""
        appendText(&out, on: element)
        return out
    }

    /// The same walk as `sum`, writing instead of counting. A comment writes nothing, as
    /// `getText` answers an empty string for a comment node and does not walk its children.
    private static func appendText(_ out: inout String, on node: Node) {
        if let text = node as? TextNode {
            out += text.getWholeText()
            return
        }
        if let data = node as? DataNode {
            out += data.getWholeData()
            return
        }
        if node is Comment {
            return
        }
        for child in node.childNodesCopy() {
            appendText(&out, on: child)
        }
    }

    /// `getSelectionCommaCount`: the same walk, counting `,`.
    static func commaCount(of nodes: [Node]) -> Int {
        sum(on: nodes, { $0.utf8.reduce(0) { $0 + ($1 == UInt8(ascii: ",") ? 1 : 0) } })
    }

    /// `getLinkDensity`: the text under the links as a share of the total text of the element.
    static func linkDensity(of element: Element) -> Float {
        let total = textLength(of: [element])
        if total == 0 {
            return 0
        }

        // goquery's `Find` reads descendants only, so an element that is itself an `a` is not one of
        // its own links, while SwiftSoup's `select` returns it as well. The selector cannot fail, so
        // the `try?` only keeps the reference's total function.
        let links = (try? element.select("a").array())?.filter { $0 !== element } ?? []
        let linkLength = textLength(of: links.map { $0 as Node })

        return Float(linkLength) / Float(total)
    }

    /// `scoreNode`: the points for the tag, plus the weight of the class and the id when the element
    /// has them, even as empty attributes.
    static func scoreNode(_ element: Element?) -> ReadabilityCandidate {
        let candidate = ReadabilityCandidate(element: element, score: 0)
        guard let element else {
            return candidate
        }

        switch element.tagName() {
        case "div":
            candidate.score += 5
        case "pre", "td", "blockquote", "img":
            candidate.score += 3
        case "address", "ol", "ul", "dl", "dd", "dt", "li", "form":
            candidate.score -= 3
        case "h1", "h2", "h3", "h4", "h5", "h6", "th":
            candidate.score -= 5
        default:
            break
        }

        // `hasAttr` says whether the attribute is there; with it true the read cannot throw, so the
        // `try?` only keeps the reference's total function.
        if element.hasAttr("class") {
            candidate.score += weight((try? element.attr("class")) ?? "")
        }
        if element.hasAttr("id") {
            candidate.score += weight((try? element.attr("id")) ?? "")
        }

        return candidate
    }

    /// `sumMapOnSelection`: `f` mapped over the text of each node under `nodes`, the nodes themselves
    /// included, depth first. The text of `script` and `style` is a `DataNode` here while it is a text
    /// node in Go, so both count; comments are not text.
    private static func sum(on nodes: [Node], _ f: (String) -> Int) -> Int {
        var total = 0
        for node in nodes {
            if let text = node as? TextNode {
                total += f(text.getWholeText())
            } else if let data = node as? DataNode {
                total += f(data.getWholeData())
            }
            total += sum(on: node.childNodesCopy(), f)
        }
        return total
    }
}
