// Ported from golang.org/x/net/html (`parse.go` and `foreign.go`) (BSD-3-Clause), the parser goquery
// builds its documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for
// Swift/SQLite.

import Testing
import SwiftSoup
@testable import RivuletCore

/// `ScraperDocument.parse`, rule by rule, read against the reference parser's output for the same input.
///
/// Each case parses the input through `ScraperDocument`, takes the body, and compares it with what
/// goquery's `Html()` writes for the children of that body — the tree Go's `golang.org/x/net/html` tree
/// builder builds, rendered by `html.Render`. The expected strings are the reference's, produced with
/// Go's own libraries. The line-ending preprocessing and the leading newline of `pre`, `listing` and
/// `textarea` are pinned in `ReadabilityRenderTests` and are not repeated here.
///
/// The cases for the open-element limit assert what the reference answers for the page rather than its
/// output: the inputs are the reference's own boundary, checked with Go.
@Suite struct ScraperDocumentTests {
    private func rendered(_ input: String) throws -> String {
        let document = try ScraperDocument.parse("<html><body>\(input)</body></html>")
        let body = try #require(document.body())
        return ReadabilityRender.innerHTML(of: body)
    }

    /// Go adjusts foreign attribute names in place, even on successive tags with the same keys.
    @Test func foreignAttributesKeepTheirSourceOrder() throws {
        let input = #"<svg viewBox="a" id="x" preserveAspectRatio="b" width="1"></svg>"#
            + #"<svg id="y" viewbox="c" width="2" preserveaspectratio="d"></svg>"#
            + #"<math definitionurl="u" id="m"></math>"#
        let expected = #"<svg viewBox="a" id="x" preserveAspectRatio="b" width="1"></svg>"#
            + #"<svg id="y" viewBox="c" width="2" preserveAspectRatio="d"></svg>"#
            + #"<math definitionURL="u" id="m"></math>"#
        #expect(try rendered(input) == expected)
    }

    @Test func paragraphBreaksOutOfSVGAndHorizontalRuleClosesTheParagraph() throws {
        #expect(try rendered(#"<svg><p viewBox="k"></p></svg><p>before<hr>after"#)
            == #"<svg></svg><p viewbox="k"></p><p>before</p><hr/>after"#)
    }

    /// A formatting element's attributes are sorted, by key then by value, both as bytes.
    @Test func formattingElementAttributesAreSortedByKeyThenValue() throws {
        #expect(try rendered("<a href=\"x\" class=\"y\" id=\"z\">t</a>")
            == #"<a class="y" href="x" id="z">t</a>"#)
    }

    /// The sort is the same for the formatting elements that are not `a`.
    @Test func theSortAppliesToEveryFormattingElement() throws {
        #expect(try rendered(#"<b title="t" class="c">x</b>"#) == #"<b class="c" title="t">x</b>"#)
    }

    /// The key is compared as UTF-8 bytes, not by any other order.
    @Test func theKeyIsComparedAsBytes() throws {
        #expect(try rendered(#"<a href="1" data-b="2" data-a="3">x</a>"#)
            == #"<a data-a="3" data-b="2" href="1">x</a>"#)
    }

    /// An element that is not a formatting element keeps the order the input carried.
    @Test func anElementThatIsNotAFormattingElementKeepsItsAttributeOrder() throws {
        #expect(try rendered(#"<span title="t" class="c">x</span>"#) == #"<span title="t" class="c">x</span>"#)
    }

    /// A formatting element read inside foreign content is not one of the elements the tree builder
    /// sorts when it inserts it in body, so its order is kept.
    @Test func aFormattingElementInForeignContentKeepsItsAttributeOrder() throws {
        #expect(try rendered("<svg><a href=\"x\" class=\"y\"></a></svg>") == #"<svg><a href="x" class="y"></a></svg>"#)
    }

    /// A formatting element under an integration point is read in body, where the sort applies, and both
    /// parsers keep it in the same place. `a` is not a `breakout` element, so the integration point alone
    /// decides the context here.
    @Test func aFormattingElementUnderAnIntegrationPointIsSorted() throws {
        #expect(try rendered(#"<svg viewBox="k"><foreignObject><a title="t" class="c">x</a></foreignObject></svg>"#)
            == #"<svg viewBox="k"><foreignObject><a class="c" title="t">x</a></foreignObject></svg>"#)
    }

    /// An SVG element's tag name and attribute names keep the case the tables give them; the children of
    /// `foreignObject`, `desc` and `title` are read in HTML context, so a `div` there keeps the name the
    /// parser read, lowercased.
    @Test func svgNamesKeepTheCaseTheTablesGiveThem() throws {
        #expect(try rendered(#"<svg viewBox="0 0 1 1" preserveAspectRatio="none"><linearGradient gradientUnits="u"></linearGradient><foreignObject><div viewBox="k"></div></foreignObject><clipPath clipPathUnits="u"></clipPath></svg>"#)
            == #"<svg viewBox="0 0 1 1" preserveAspectRatio="none"><linearGradient gradientUnits="u"></linearGradient><foreignObject><div viewbox="k"></div></foreignObject><clipPath clipPathUnits="u"></clipPath></svg>"#)
    }

    /// A MathML element's attribute names keep the case the table gives them; the children of `mi`, `mo`,
    /// `mn`, `ms` and `mtext` are read in HTML context, so a `span` there keeps the name the parser read,
    /// lowercased.
    @Test func mathMLNamesKeepTheCaseTheTableGivesThem() throws {
        #expect(try rendered(#"<math definitionURL="d"><mi><span definitionURL="x"></span></mi></math>"#)
            == #"<math definitionURL="d"><mi><span definitionurl="x"></span></mi></math>"#)
    }

    /// In HTML context, a name the parser lowercased stays lowercased: the tables are read only in
    /// foreign content.
    @Test func htmlNamesStayLowercased() throws {
        #expect(try rendered(#"<div viewBox="k"></div>"#) == #"<div viewbox="k"></div>"#)
    }

    /// `annotation-xml` is an integration point only for the encoding that says the page is HTML in, so
    /// its child `article` — not a `breakout` element — is read in HTML context.
    @Test func annotationXMLWithTheHTMLEncodingIsAnIntegrationPoint() throws {
        #expect(try rendered(#"<math definitionurl="d"><annotation-xml encoding="text/html"><article definitionurl="x"></article></annotation-xml></math>"#)
            == #"<math definitionURL="d"><annotation-xml encoding="text/html"><article definitionurl="x"></article></annotation-xml></math>"#)
    }

    /// `mglyph` and `malignmark` are the two children of a MathML text integration point that stay in
    /// MathML, so they get the table.
    @Test func mglyphStaysInMathML() throws {
        #expect(try rendered(#"<math><mi definitionurl="d"><mglyph definitionurl="x"></mglyph></mi></math>"#)
            == #"<math><mi definitionURL="d"><mglyph definitionURL="x"></mglyph></mi></math>"#)
    }

    /// `mi`, `mo`, `mn`, `ms` and `mtext` are themselves integration points, which the port read only for
    /// `annotation-xml` before: `foo` is not a `breakout` element, so the integration point alone decides the
    /// context here, and in HTML context the key stays as the parser read it.
    @Test func aChildOfAMathMLTextIntegrationPointIsReadInHTMLContext() throws {
        #expect(try rendered(#"<math><mi><foo definitionURL="x"></foo></mi></math>"#)
            == #"<math><mi><foo definitionurl="x"></foo></mi></math>"#)
    }

    /// A `svg` start tag under `annotation-xml` is read by the rules for the body whatever the encoding
    /// says, so it starts the SVG context and its children get the SVG table.
    @Test func aSVGStartTagUnderAnnotationXMLStartsSVG() throws {
        #expect(try rendered(#"<math><annotation-xml><svg viewBox="0 0 1 1"><clippath></clippath></svg></annotation-xml></math>"#)
            == #"<math><annotation-xml><svg viewBox="0 0 1 1"><clipPath></clipPath></svg></annotation-xml></math>"#)
    }

    /// `inBodyIM` reads an `image` start tag as `img`, outside foreign content, and the tree builder cannot
    /// put content inside it, so the children it read move after the element in the order they came.
    @Test func anImageStartTagInHTMLContextIsReadAsImg() throws {
        #expect(try rendered("<image src=\"x.png\">t<p>u</p>") == "<img src=\"x.png\"/>t<p>u</p>")

        // The rule twice: the content that moves out of the outer element is read with the parent's context, so
        // the inner `image` is named too. Go's answer for the same input is what is written here.
        #expect(try rendered("<image><image>x<p>u</p></image></image>") == "<img/><img/>x<p>u</p>")
    }

    /// `image` is an SVG element, so inside the SVG context the rule does not read it and the name it has is
    /// the one the table gives.
    @Test func anImageElementInSVGStaysImage() throws {
        #expect(try rendered("<svg><image href=\"x\"></image></svg>") == "<svg><image href=\"x\"></image></svg>")
    }

    /// The open-element limit, read on the tree SwiftSoup built: a document that reaches exactly 512
    /// elements parses, and the reference renders it the same way.
    @Test func aDocumentAtTheLimitParses() throws {
        let input = String(repeating: "<div>", count: 510) + "x"
        #expect(try rendered(input) == input + String(repeating: "</div>", count: 510))
    }

    /// One element past the limit is the reference's error, so the limit counts from `html` at depth 1:
    /// `html`, `body`, then the 511 `div` elements.
    @Test func aDocumentOnePastTheLimitThrowsTooDeep() throws {
        #expect(throws: ScraperDocument.TooDeep()) {
            try ScraperDocument.parse("<html><body>" + String(repeating: "<div>", count: 511) + "x</body></html>")
        }
    }

    /// A void element counts towards the limit as well, because the reference pushes it on the stack, reads
    /// the limit there, and only then pops it.
    @Test func aVoidElementCountsTowardsTheLimit() throws {
        #expect(throws: ScraperDocument.TooDeep()) {
            try ScraperDocument.parse("<html><body>" + String(repeating: "<div>", count: 510) + "<br></body></html>")
        }
    }

    /// A hostile page far past the limit answers with the error instead of crashing the process: the depth is
    /// read with an explicit stack, so the recursive walks are never reached. The parse runs on a pool thread,
    /// as the scraper runs it there, so a recursive walk shows as the runner crashing rather than as a failure
    /// this case could report.
    @Test func aPageFarPastTheLimitThrowsWithoutCrashing() async throws {
        let input = "<html><body>" + String(repeating: "<div><span>", count: 100_000) + "x</body></html>"
        let thrown = await Task.detached { () -> any Error? in
            do {
                _ = try ScraperDocument.parse(input)
            } catch {
                return error
            }
            return nil
        }.value
        #expect(thrown is ScraperDocument.TooDeep)
    }
}
