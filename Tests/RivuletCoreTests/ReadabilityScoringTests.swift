// Ported from Miniflux internal/reader/readability/readability_test.go (Apache-2.0); adapted for
// Swift/SQLite. Every case keeps the reference's input and its expected value. Three
// `TestGetLinkDensity` cases are not in the reference's table; they carry values derived from the
// reference's code, and they say so where they are.

import Testing
import SwiftSoup
@testable import RivuletCore

/// The scoring helpers of the readability port, read case by case against the reference:
/// `TestGetClassWeight`, `TestContainsSentence`, `TestGetLinkDensity`, `TestScoreNode`,
/// `TestScoreNodeWithClassWeights` and `TestScoreNodeEdgeCases`.
@Suite struct ReadabilityScoringTests {
    /// The rows of `TestGetClassWeight`. The reference carries these values but never asserts them;
    /// they are what `getWeight` gives the class plus what it gives the id, which is what the port
    /// reads the test as asserting.
    private static let classWeightRows: [(name: String, html: String, expected: Float)] = [
        ("no class or id", #"<div>content</div>"#, 0),
        ("positive class only", ##"<div class="article">content</div>"##, 25),
        ("negative class only", ##"<div class="comment">content</div>"##, -25),
        ("positive id only", ##"<div id="main">content</div>"##, 25),
        ("negative id only", ##"<div id="sidebar">content</div>"##, -25),
        ("positive class and positive id", ##"<div class="content" id="main">content</div>"##, 50),
        ("negative class and negative id", ##"<div class="comment" id="sidebar">content</div>"##, -50),
        ("positive class and negative id", ##"<div class="article" id="comment">content</div>"##, 0),
        ("negative class and positive id", ##"<div class="banner" id="content">content</div>"##, 0),
        ("multiple positive classes", ##"<div class="article content">content</div>"##, 25),
        ("multiple negative classes", ##"<div class="comment sidebar">content</div>"##, -25),
        // The negative list wins because `getWeight` checks it first.
        ("mixed positive and negative classes", ##"<div class="article comment">content</div>"##, -25),
        ("case insensitive class", ##"<div class="ARTICLE">content</div>"##, 25),
        ("case insensitive id", ##"<div id="MAIN">content</div>"##, 25),
        ("non-matching class and id", ##"<div class="random" id="unknown">content</div>"##, 0),
        ("empty class and id", ##"<div class="" id="">content</div>"##, 0),
        // Matches "com-" in the negative list.
        ("class with special characters", ##"<div class="com-section">content</div>"##, -25),
        // Matches "h-entry" in the positive list.
        ("id with special characters", ##"<div id="h-entry-123">content</div>"##, 25),
    ]

    @Test func weightReadsEachKeywordListInItsOrder() throws {
        for row in Self.classWeightRows {
            let div = try #require(ScraperDocument.parse(row.html).select("div").first(), "\(row.name)")
            var score: Float = 0
            if div.hasAttr("class") { score += ReadabilityScoring.weight(try div.attr("class")) }
            if div.hasAttr("id") { score += ReadabilityScoring.weight(try div.attr("id")) }
            #expect(score == row.expected, "expected \(row.expected) for \(row.name)")
        }
    }

    private static let sentenceRows: [(name: String, content: String, expected: Bool)] = [
        ("ends with period", "This is a sentence.", true),
        ("contains period with space", "First sentence. Second sentence", true),
        ("no sentence markers", "Just a fragment", false),
        ("period without space", "Something.else", false),
        ("empty string", "", false),
        ("only period", ".", true),
        ("period and space at end", "Sentence. ", true),
        ("multiple sentences", "First. Second. Third", true),
        ("period in middle only", "Text. More text", true),
        ("whitespace around period", "Text . More", true),
    ]

    /// Rows the reference's table does not have, with the values Go's own libraries give.
    /// `strings.ToLower` lowercases each rune with `unicode.ToLower`, the simple mapping: `İ` U+0130 becomes
    /// `i`, where Swift's full case mapping gives `i` plus U+0307; and `strings.Contains` compares bytes, so
    /// a combining mark inside a keyword still matches, where Swift reads the mark and the letter before it
    /// as one character.
    @Test func theKeywordChecksReadLowercaseAndBytesAsGoDoes() {
        #expect(ReadabilityScoring.weight("foot\u{301}er") == -25, "Go: -25")
        #expect(ReadabilityScoring.weight("s\u{130}debar") == -25, "Go: -25")
        #expect(ReadabilityScoring.weight("article\u{301}") == 25, "Go: 25")
        #expect(ReadabilityScoring.weight("art\u{130}cle") == 25, "Go: 25")
        #expect(ReadabilityScoring.weight("s\u{C7}debar") == 0, "Go: 0, the control that matches nothing")
        #expect(ReadabilityScoring.shouldRemoveCandidate("foot\u{301}er"))
        #expect(ReadabilityScoring.shouldRemoveCandidate("s\u{130}debar"))
        #expect(!ReadabilityScoring.shouldRemoveCandidate("s\u{C7}debar"), "Go: false, the control")
    }

    @Test func containsSentenceMatchesTheReference() {
        for row in Self.sentenceRows {
            #expect(ReadabilityScoring.containsSentence(row.content) == row.expected, "\(row.name)")
        }
    }

    /// A row the reference's table does not have, with the value its code gives: Go's `strings` reads
    /// bytes, so a full stop and a space followed by a combining mark is still `". "`, where Swift reads
    /// the space and the mark as one character.
    @Test func containsSentenceReadsBytes() {
        #expect(ReadabilityScoring.containsSentence("a. \u{301}b"))
    }

    /// A row the reference's table does not have: `strings.Count` counts the comma byte, so a comma
    /// followed by a combining mark counts, where Swift reads the two as one character.
    @Test func commaCountReadsBytes() throws {
        let p = try #require(ScraperDocument.parse("<p>a,\u{301} b, c</p>").select("p").first())
        #expect(ReadabilityScoring.commaCount(of: [p]) == 2)
    }

    private static let linkDensityRows: [(name: String, html: String, expected: Float)] = [
        ("no links", ##"<div>This is plain text content with no links at all.</div>"##, 0),
        ("all links", ##"<div><a href="#">Link one</a><a href="#">Link two</a></div>"##, 1),
        // "Link text" is 9 of the 20 characters "Plain text Link text".
        ("half links", ##"<div>Plain text <a href="#">Link text</a></div>"##, 0.45),
        // "Link nested" against "Text Link nested more text".
        ("nested links", ##"<div>Text <a href="#">Link <span>nested</span></a> more text</div>"##,
         Float(11) / Float(26)),
        ("empty content", "<div></div>", 0),
        ("whitespace only", "<div>   </div>", 0),
        // An empty link contributes 0 to the link length.
        ("links with no text", ##"<div>Text content <a href="#"></a></div>"##, 0),
        // "firstsecond" against "Start first middle second end".
        ("multiple links", ##"<div>Start <a href="#">first</a> middle <a href="#">second</a> end</div>"##,
         Float(11) / Float(29)),
    ]

    @Test func linkDensityIsTheTextUnderLinksOverTheTotalText() throws {
        for row in Self.linkDensityRows {
            let div = try #require(ScraperDocument.parse(row.html).select("div").first(), "\(row.name)")
            // The reference compares with a small epsilon.
            let epsilon: Float = 0.001
            #expect(abs(ReadabilityScoring.linkDensity(of: div) - row.expected) < epsilon, "\(row.name)")
        }
    }

    /// A row the reference's table does not have, with the value its code gives: `getSelectionLength`
    /// counts with Go's `len()`, which is bytes, so the é counts as 2 in both parts, and the answer is
    /// `Float(3) / Float(9)`. Counting characters would give `Float(2) / Float(7)` instead.
    @Test func textLengthCountsUTF8Bytes() throws {
        let div = try #require(
            ScraperDocument.parse(##"<div>café <a href="#">xé</a></div>"##).select("div").first())
        #expect(abs(ReadabilityScoring.linkDensity(of: div) - Float(3) / Float(9)) < 0.001)
    }

    /// A row the reference's table does not have, with the value its code gives: goquery's `Find` reads
    /// descendants only, so an element that is itself an `a` has no `a` under it and the link length is
    /// 0, whatever the element's own text is. SwiftSoup's `select` returns the element itself as well,
    /// which would give 1 here.
    @Test func linkDensityDoesNotCountTheElementItselfAsItsOwnLink() throws {
        let a = try #require(
            ScraperDocument.parse(##"<p><a href="#">Link text</a></p>"##).select("a").first())
        #expect(ReadabilityScoring.linkDensity(of: a) == 0)
    }

    /// A row the reference's table does not have, with the value its code gives: in Go the text of
    /// `script` is a text node and `sumMapOnSelection` adds it, so the total is 4 + 3 + 3 = 10 bytes and
    /// the answer is `Float(3) / Float(10)`. Skipping SwiftSoup's `DataNode` would give
    /// `Float(3) / Float(7)` instead.
    @Test func textLengthCountsTheDataNodesOfScriptAndStyle() throws {
        let div = try #require(
            ScraperDocument.parse(##"<div>text<script>abc</script><a href="#">xyz</a></div>"##)
                .select("div").first())
        #expect(abs(ReadabilityScoring.linkDensity(of: div) - Float(3) / Float(10)) < 0.001)
    }

    private static let scoreNodeRows: [(name: String, html: String, expectedScore: Float, expectedTag: String)] = [
        ("div element with no class or id", "<div>Some content</div>", 5, "div"),
        ("pre element with no class or id", "<pre>Some code</pre>", 3, "pre"),
        ("td element with no class or id", "<table><tr><td>Table cell</td></tr></table>", 3, "td"),
        ("blockquote element with no class or id", "<blockquote>Quote</blockquote>", 3, "blockquote"),
        ("img element with no class or id", ##"<img src="test.jpg" alt="test">"##, 3, "img"),
        ("ol element with no class or id", "<ol><li>Item</li></ol>", -3, "ol"),
        ("ul element with no class or id", "<ul><li>Item</li></ul>", -3, "ul"),
        ("address element with no class or id", "<address>Contact info</address>", -3, "address"),
        ("dl element with no class or id", "<dl><dt>Term</dt><dd>Definition</dd></dl>", -3, "dl"),
        ("dd element with no class or id", "<dd>Definition</dd>", -3, "dd"),
        ("dt element with no class or id", "<dt>Term</dt>", -3, "dt"),
        ("li element with no class or id", "<li>List item</li>", -3, "li"),
        ("form element with no class or id", "<form>Form content</form>", -3, "form"),
        ("h1 element with no class or id", "<h1>Heading</h1>", -5, "h1"),
        ("h2 element with no class or id", "<h2>Heading</h2>", -5, "h2"),
        ("h3 element with no class or id", "<h3>Heading</h3>", -5, "h3"),
        ("h4 element with no class or id", "<h4>Heading</h4>", -5, "h4"),
        ("h5 element with no class or id", "<h5>Heading</h5>", -5, "h5"),
        ("h6 element with no class or id", "<h6>Heading</h6>", -5, "h6"),
        ("th element with no class or id", "<table><tr><th>Header cell</th></tr></table>", -5, "th"),
        ("p element with no class or id (default case)", "<p>Paragraph content</p>", 0, "p"),
        ("span element with no class or id (default case)", "<span>Span content</span>", 0, "span"),
    ]

    @Test func scoreNodeScoresTags() throws {
        for row in Self.scoreNodeRows {
            let element = try #require(
                ScraperDocument.parse(row.html).select(row.expectedTag).first(), "\(row.name)")
            let candidate = ReadabilityScoring.scoreNode(element)
            #expect(candidate.score == row.expectedScore, "\(row.name)")
            // The reference checks that the selection is preserved in the candidate.
            #expect(candidate.element === element, "\(row.name)")
            #expect(candidate.element?.tagName() == row.expectedTag, "\(row.name)")
        }
    }

    private static let scoreNodeClassRows: [(name: String, html: String, expectedScore: Float)] = [
        ("div with positive class", ##"<div class="content">Content</div>"##, 30), // 5 (div) + 25
        ("div with negative class", ##"<div class="comment">Content</div>"##, -20), // 5 (div) - 25
        ("div with positive id", ##"<div id="main">Content</div>"##, 30),            // 5 (div) + 25
        ("div with negative id", ##"<div id="sidebar">Content</div>"##, -20),        // 5 (div) - 25
        // 5 (div) + 25 (positive class) + 25 (positive id)
        ("div with both positive class and id", ##"<div class="content" id="main">Content</div>"##, 55),
        // 5 (div) - 25 (negative class) - 25 (negative id)
        ("div with both negative class and id", ##"<div class="comment" id="sidebar">Content</div>"##, -45),
        // 5 (div) + 25 (positive class) - 25 (negative id)
        ("div with mixed class and id weights", ##"<div class="content" id="sidebar">Content</div>"##, 5),
        // -5 (h1) + 25 (positive class)
        ("h1 with positive class (should still be negative overall)", ##"<h1 class="content">Heading</h1>"##, 20),
        // -3 (ul) - 25 (negative class)
        ("ul with negative class (more negative)", ##"<ul class="comment">List</ul>"##, -28),
        // 0 (p) + 0 (neutral class) + 0 (neutral id)
        ("p with neutral class/id (no weight change)", ##"<p class="normal" id="regular">Paragraph</p>"##, 0),
    ]

    @Test func scoreNodeAddsTheWeightsOfTheAttributesItHas() throws {
        for row in Self.scoreNodeClassRows {
            let element = try #require(
                ScraperDocument.parse(row.html).select(Self.scoredTags).first(), "\(row.name)")
            #expect(ReadabilityScoring.scoreNode(element).score == row.expectedScore, "\(row.name)")
        }
    }

    /// The selector `TestScoreNodeWithClassWeights` finds its element with.
    private static let scoredTags = "div, h1, h2, h3, h4, h5, h6, ul, ol, p, pre, blockquote, img, td, th, address, dl, dd, dt, li, form, span"

    @Test func scoreNodeHandlesTheEmptySelection() throws {
        // "empty selection" of `TestScoreNodeEdgeCases`. The reference also checks `String()`, which
        // this step does not port.
        let doc = try ScraperDocument.parse("<div></div>")
        let emptySelection = try doc.select("nonexistent")
        #expect(emptySelection.count == 0)

        let candidate = ReadabilityScoring.scoreNode(nil)
        #expect(candidate.score == 0)
        #expect(candidate.element == nil)
    }

    @Test func scoreNodeScoresOnlyTheFirstElementOfTheSelection() throws {
        // "multiple elements in selection" of `TestScoreNodeEdgeCases`.
        let doc = try ScraperDocument.parse(#"""
            <div>
                <p class="article">First paragraph</p>
                <p class="sidebar">Second paragraph</p>
            </div>
            """#)
        let selection = try doc.select("p")
        #expect(selection.count == 2)

        let candidate = ReadabilityScoring.scoreNode(selection.first())
        // 0 (p) + 25 (positive class) of the first element.
        #expect(candidate.score == 25)
        #expect(candidate.element?.tagName() == "p")
    }

    @Test func scoreNodeScoresEachLevelOfANestedSelection() throws {
        // "nested elements" of `TestScoreNodeEdgeCases`.
        let doc = try ScraperDocument.parse(#"""
            <div class="article">
                <p class="content">
                    <span class="highlight">Text</span>
                </p>
            </div>
            """#)

        #expect(ReadabilityScoring.scoreNode(try doc.select("div").first()).score == 30, "5 (div) + 25")
        #expect(ReadabilityScoring.scoreNode(try doc.select("p").first()).score == 25, "0 (p) + 25")
        // 0 (span) + 0 (neutral class).
        #expect(ReadabilityScoring.scoreNode(try doc.select("span").first()).score == 0)
    }
}
