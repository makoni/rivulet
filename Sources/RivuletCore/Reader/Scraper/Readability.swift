// Ported from Miniflux internal/reader/readability/readability.go (Apache-2.0); adapted for
// Swift/SQLite.

import SwiftSoup

/// The extraction half of readability: it reads a page, removes what is unlikely to be the content,
/// scores what is left, and writes the article it picks.
///
/// Two rules are where SwiftSoup differs from goquery and the port reads the tree the parser built,
/// not what SwiftSoup's own helpers answer: the text of a node is the concatenation the reference
/// walks (`ReadabilityScoring.text(of:)`), because SwiftSoup's `text()` collapses whitespace runs,
/// and a parent is an element node only, because SwiftSoup's `Document` is an `Element` subclass
/// while goquery reads element nodes only.
enum Readability {
    /// `defaultTagsToScore`: the elements the scoring pass reads.
    private static let defaultTagsToScore = "section, h2, h3, h4, h5, h6, p, td, pre, div"

    /// The child tag names that stop the walk in `transformMisusedDivsIntoParagraphs`.
    private static let blockChildTags: Set<String> = [
        "a", "blockquote", "div", "dl", "img", "ol", "p", "pre", "table", "ul",
    ]

    /// `ExtractContent`: the whole extraction.
    ///
    /// - Parameter html: The page, as the decoded bytes read as text.
    /// - Returns: The base URL — the first `head base` element's `href`, trimmed with Go's
    ///   `strings.TrimSpace`, kept only when `URLRules.isAbsoluteURL` answers true, otherwise `""` —
    ///   and the extracted article.
    /// - Throws: The failure of a document that cannot be parsed.
    static func extractContent(_ html: String) throws -> (baseURL: String, content: String) {
        let document = try ScraperDocument.parse(html)

        var baseURL = ""
        if let base = try document.select("head base").first(), base.hasAttr("href") {
            let hrefValue = UnicodeSpace.trim(try base.attr("href"))
            if URLRules.isAbsoluteURL(hrefValue) { baseURL = hrefValue }
        }

        for element in try document.select("script,style") {
            try element.remove()
        }

        try removeUnlikelyCandidates(document)
        try transformMisusedDivsIntoParagraphs(document)

        let candidates = try candidates(document)
        let top = try topCandidate(document, candidates)
        return (baseURL, try article(top, candidates))
    }

    /// `removeUnlikelyCandidates`: every element with a `class` or an `id` is read in document
    /// order, never `html` or `body`, never an element that is or sits under a `pre` or a `code` —
    /// `Closest` includes the element itself, so the walk starts on the element — and the element is
    /// removed when its class says so, or its id when the class is not there or does not say so. An
    /// element under an already-removed ancestor keeps its parent pointers, so its removal cannot
    /// fail and changes nothing the document answers.
    static func removeUnlikelyCandidates(_ document: Document) throws {
        for element in try document.select("[class], [id]") {
            if element.tagName() == "html" || element.tagName() == "body" { continue }
            if closestPreOrCode(element) { continue }

            if element.hasAttr("class"),
               ReadabilityScoring.shouldRemoveCandidate((try? element.attr("class")) ?? "") {
                try element.remove()
            } else if element.hasAttr("id"),
                      ReadabilityScoring.shouldRemoveCandidate((try? element.attr("id")) ?? "") {
                try element.remove()
            }
        }
    }

    /// `transformMisusedDivsIntoParagraphs`: every `div` in document order. A div with no element
    /// children becomes a `p`. Otherwise the walk reads the element children in order: a child whose
    /// current tag name is one of the block tags stops the walk, and any other child renames the div
    /// to a `p` and the walk goes on — so a div renamed by an inline child stays renamed even when a
    /// block child comes after it.
    static func transformMisusedDivsIntoParagraphs(_ document: Document) throws {
        for element in try document.select("div") {
            let children = element.children().array()
            if children.isEmpty {
                try element.tagName("p")
                continue
            }
            for child in children {
                if blockChildTags.contains(child.tagName()) { break }
                try element.tagName("p")
            }
        }
    }

    /// `getCandidates`: the scoring pass over the tags `defaultTagsToScore` answers, in document
    /// order. Text of less than 25 bytes is skipped; the score of what is read goes to the element's
    /// parent, and half of it to the grandparent, the parent being an element node that is not the
    /// `Document`. After the loop every candidate is scaled by its link density; a candidate with no
    /// element keeps its score.
    static func candidates(_ document: Document) throws -> ReadabilityCandidates {
        var scored = ReadabilityCandidates()

        for element in try document.select(defaultTagsToScore) {
            let textLen = ReadabilityScoring.textLength(of: [element])
            if textLen < 25 { continue }

            var contentScore = 1
            contentScore += ReadabilityScoring.commaCount(of: [element]) + 1
            contentScore += min(textLen / 100, 3)

            guard let parent = elementParent(of: element) else { continue }
            scored.candidate(for: parent).score += Float(contentScore)

            if let grandParent = elementParent(of: parent) {
                scored.candidate(for: grandParent).score += Float(contentScore) / 2
            }
        }

        // Good content should have a small link density and be mostly unaffected by this.
        for candidate in scored.ordered {
            if let element = candidate.element {
                candidate.score *= (1 - ReadabilityScoring.linkDensity(of: element))
            }
        }

        return scored
    }

    /// `getTopCandidate`: the first candidate in `ordered` with the highest score, the best replaced
    /// only when a later candidate strictly beats it. The reference walks a Go map, whose order is
    /// random, so on a tie its choice is random; this port answers the first scored — the order
    /// `ReadabilityCandidates` keeps. None: a candidate for the body, read with `Find("body")` as the
    /// reference does — the first `body` element under the root, which SwiftSoup's `body()` answers the
    /// same way for every tree the parser builds, including a frameset document where both answer nothing.
    static func topCandidate(_ document: Document, _ candidates: ReadabilityCandidates) throws
        -> ReadabilityCandidate {
        var best: ReadabilityCandidate?
        for candidate in candidates.ordered {
            if best == nil {
                best = candidate
            } else if best!.score < candidate.score {
                best = candidate
            }
        }
        if let best {
            return best
        }
        return ReadabilityCandidate(element: try document.select("body").first(), score: 0)
    }

    /// `getArticle`: the top element wrapped in `div`, with the related content among its siblings.
    ///
    /// The nodes are goquery's `Siblings().Union(selection)`: every element sibling of the top
    /// element, before and after it, in document order, not the element itself, and the top element
    /// last. With no top element there are no nodes. A node is written when it is the top element,
    /// when its candidate reaches the threshold `max(10, top.score / 5)`, or when it is a `p` that
    /// passes the paragraph rules.
    static func article(_ top: ReadabilityCandidate, _ candidates: ReadabilityCandidates) throws
        -> String {
        var output = "<div>"
        let threshold = max(10.0, top.score / 5)

        var nodes: [Element] = []
        if let topElement = top.element {
            if let parent = elementParent(of: topElement) {
                nodes = parent.children().array().filter { $0 !== topElement }
            }
            nodes.append(topElement)
        }

        for node in nodes {
            var append = false
            var tag = "div"

            if node === top.element {
                append = true
            } else if let candidate = candidates[node], candidate.score >= threshold {
                append = true
            } else if node.tagName() == "p" {
                tag = "p"
                let linkDensity = ReadabilityScoring.linkDensity(of: node)
                let contentLength = ReadabilityScoring.textLength(of: [node])

                if contentLength >= 80 {
                    if linkDensity < 0.25 { append = true }
                } else if linkDensity == 0
                    && ReadabilityScoring.containsSentence(ReadabilityScoring.text(of: node)) {
                    append = true
                }
            }

            if append {
                output += "<" + tag + ">" + ReadabilityRender.innerHTML(of: node) + "</" + tag + ">"
            }
        }

        output += "</div>"
        return output
    }

    /// `Closest("pre,code")` from goquery, which includes the element itself.
    private static func closestPreOrCode(_ element: Element) -> Bool {
        var current: Element? = element
        while let node = current {
            if node.tagName() == "pre" || node.tagName() == "code" { return true }
            current = node.parent()
        }
        return false
    }

    /// goquery's `Parent()` reads element nodes only, so an element whose parent is the document has
    /// no parent. SwiftSoup's `Document` is an `Element` subclass, so the port names the guard.
    private static func elementParent(of element: Element) -> Element? {
        guard let parent = element.parent(), !(parent is Document) else { return nil }
        return parent
    }
}
