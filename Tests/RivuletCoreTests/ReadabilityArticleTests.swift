// Ported from Miniflux internal/reader/readability/readability_test.go (Apache-2.0); adapted for
// Swift/SQLite. Every case keeps the reference's input and its expected value, and names the Go test
// it ports.

import Testing
import SwiftSoup
@testable import RivuletCore

/// `Readability.article`, read case by case against the reference: `TestGetArticle`,
/// `TestGetArticleWithSpecificScoring`, `TestGetArticleSiblingScoreThreshold`,
/// `TestGetArticleParagraphSpecificLogic`, `TestGetArticleLinkDensityThresholds`,
/// `TestGetArticleTagWrapping` and `TestGetArticleEmptyAndEdgeCases`.
@Suite struct ReadabilityArticleTests {
    /// The reference's pipeline for one document: `getCandidates`, `getTopCandidate`, `getArticle`.
    private static func article(of html: String) throws -> String {
        let document = try ScraperDocument.parse(html)
        let candidates = try Readability.candidates(document)
        let top = try Readability.topCandidate(document, candidates)
        return try Readability.article(top, candidates)
    }

    private static let articleRows: [(name: String, html: String, expected: String)] = [
        ("single top candidate",
            ##"<html><body><div id="main"><p>This is the main content.</p></div></body></html>"##,
            ##"<div><div><p>This is the main content.</p></div></div>"##),
        ("top candidate with high-scoring sibling",
            ##"<html><body><div id="content"><p>Main content here.</p></div><div id="related"><p>Related content with good score.</p></div></body></html>"##,
            ##"<div><div><div id="content"><p>Main content here.</p></div><div id="related"><p>Related content with good score.</p></div></div></div>"##),
        ("top candidate with low-scoring sibling",
            ##"<html><body><div id="content"><p>Main content here.</p></div><div id="sidebar"><p>Sidebar content.</p></div></body></html>"##,
            ##"<div><div><div id="content"><p>Main content here.</p></div><div id="sidebar"><p>Sidebar content.</p></div></div></div>"##),
        ("paragraph with high link density",
            ##"<html><body><div id="main"><p>This is content.</p></div><p>Some text with <a href="#">many</a> <a href="#">different</a> <a href="#">links</a> here.</p></body></html>"##,
            ##"<div><div><div id="main"><p>This is content.</p></div><p>Some text with <a href="#">many</a> <a href="#">different</a> <a href="#">links</a> here.</p></div></div>"##),
        ("paragraph with low link density and long content",
            ##"<html><body><div id="main"><p>This is content.</p></div><p>This is a very long paragraph with substantial content that should be included because it has enough text and minimal links. This paragraph contains meaningful information that readers would want to see. The content is substantial and valuable.</p></body></html>"##,
            ##"<div><div><div id="main"><p>This is content.</p></div><p>This is a very long paragraph with substantial content that should be included because it has enough text and minimal links. This paragraph contains meaningful information that readers would want to see. The content is substantial and valuable.</p></div></div>"##),
        ("short paragraph with no links and sentence",
            ##"<html><body><div id="main"><p>This is content.</p></div><p>Short sentence.</p></body></html>"##,
            ##"<div><div><div id="main"><p>This is content.</p></div><p>Short sentence.</p></div></div>"##),
        ("short paragraph with no links but no sentence",
            ##"<html><body><div id="main"><p>This is content.</p></div><p>Short fragment</p></body></html>"##,
            ##"<div><div><div id="main"><p>This is content.</p></div><p>Short fragment</p></div></div>"##),
        ("mixed content with various elements",
            ##"<html><body><div id="main"><p>Main content.</p></div><p>Good long content with enough text to be included based on length criteria and low link density.</p><p>Bad content with <a href="#">too</a> <a href="#">many</a> <a href="#">links</a> relative to text.</p><p>Good short.</p><div>Non-paragraph content.</div></body></html>"##,
            ##"<div><div><div id="main"><p>Main content.</p></div><p>Good long content with enough text to be included based on length criteria and low link density.</p><p>Bad content with <a href="#">too</a> <a href="#">many</a> <a href="#">links</a> relative to text.</p><p>Good short.</p><div>Non-paragraph content.</div></div></div>"##),
        ("nested content structure",
            ##"<html><body><div id="article"><div><p>Nested paragraph content.</p><span>Nested span.</span></div></div><p>Sibling paragraph.</p></body></html>"##,
            ##"<div><p>Sibling paragraph.</p><div><div><p>Nested paragraph content.</p><span>Nested span.</span></div></div></div>"##),
        ("empty top candidate",
            ##"<html><body><div id="empty"></div><p>Some content here.</p></body></html>"##,
            ##"<div><div><div id="empty"></div><p>Some content here.</p></div></div>"##),
    ]

    /// `TestGetArticle`
    @Test func articleWrapsTheTopCandidateAfterItsSiblings() throws {
        for row in Self.articleRows {
            #expect(try Self.article(of: row.html) == row.expected, "\(row.name)")
        }
    }

    /// `TestGetArticleWithSpecificScoring`. The reference checks the paragraphs it expects inside the
    /// reparsed result; here the checks read the same paragraphs through `ReadabilityScoring.text(of:)`,
    /// which is goquery's `Text()` for the same tree.
    @Test func specificScoringIncludesTheRightParagraphs() throws {
        let html = ##"""
            <html><body>
                <div id="main-content" class="article">
                    <p>This is the main article content with substantial text.</p>
                </div>
                <div id="high-score" class="content">
                    <p>This sibling has high score due to good class name.</p>
                </div>
                <div id="low-score" class="sidebar">
                    <p>This sibling has low score due to bad class name.</p>
                </div>
                <p>This is a standalone paragraph with enough content to be included based on length and should be appended.</p>
                <p>Short.</p>
                <p>This has <a href="#">too many</a> <a href="#">links</a> for its <a href="#">size</a>.</p>
            </body></html>
            """##
        let result = try Self.article(of: html)

        // The reference parses the result and finds `p:contains(...)`; every checked paragraph is a
        // `p` in the result, so the check reads as a substring test on the paragraph texts here. The
        // paragraphs are trimmed as the rest of the suite trims them, because `innerHTML` keeps the
        // whitespace around them.
        let paragraphs = try Self.paragraphsOf(result)
        #expect(Self.holdsNeedle(paragraphs, "main article content"))
        #expect(Self.holdsNeedle(paragraphs, "high score"))
        #expect(Self.holdsNeedle(paragraphs, "standalone paragraph"))
        #expect(Self.holdsNeedle(paragraphs, "Short."))
        #expect(!Self.holdsNeedle(paragraphs, "low score"))
        #expect(!Self.holdsNeedle(paragraphs, "too many"))
    }

    /// Whether any of the paragraph texts holds the reference's `p:contains(...)` needle.
    private static func holdsNeedle(_ paragraphs: [String], _ needle: String) -> Bool {
        paragraphs.contains { $0.contains(needle) }
    }

    private static func paragraphsOf(_ result: String) throws -> [String] {
        try ScraperDocument.parse(result).select("p").array()
            .map { UnicodeSpace.trim(ReadabilityScoring.text(of: $0)) }
    }

    private static let thresholdRows: [(name: String, topScore: Float, expectedThreshold: Float)] = [
        ("high score candidate", 100, 20),
        ("medium score candidate", 50, 10), // max(10, 50/5) = max(10, 10) = 10
        ("low score candidate", 30, 10), // max(10, 30/5) = max(10, 6) = 10
        ("very low score candidate", 5, 10), // max(10, 5/5) = max(10, 1) = 10
    ]

    /// `TestGetArticleSiblingScoreThreshold`: a sibling at the threshold is included, one just below
    /// it is not, with the candidates built by the test as the reference does.
    @Test func siblingsAtTheThresholdAreIncludedAndBelowAreNot() throws {
        for row in Self.thresholdRows {
            let document = try ScraperDocument.parse(
                ##"<html><body><div id="main"><p>Main content</p></div><div id="sibling"><p>Sibling content</p></div></body></html>"##)
            let main = try #require(document.select("#main").first(), "\(row.name)")
            let sibling = try #require(document.select("#sibling").first(), "\(row.name)")

            var candidates = ReadabilityCandidates()
            let top = candidates.candidate(for: main)
            top.score = row.topScore
            let siblingCandidate = candidates.candidate(for: sibling)
            siblingCandidate.score = row.expectedThreshold // Set exactly at the threshold.

            let result = try Readability.article(top, candidates)
            #expect(result.contains("Sibling content"),
                "sibling with score \(row.expectedThreshold) should be included with threshold \(row.expectedThreshold)")

            // The same test with the score just below the threshold.
            siblingCandidate.score = row.expectedThreshold - 0.1
            let result2 = try Readability.article(top, candidates)
            #expect(!result2.contains("Sibling content"),
                "sibling with score \(row.expectedThreshold - 0.1) should not be included with threshold \(row.expectedThreshold)")
        }
    }

    private static let paragraphRows: [(name: String, html: String, checkParagraph: String,
        shouldInclude: Bool, reason: String)] = [
        (
            "long paragraph with high link density should be excluded",
            ##"<html><body><div id="main"><p>Main content</p></div><p>This is a paragraph with lots of <a href="#">links</a> <a href="#">that</a> <a href="#">should</a> <a href="#">make</a> <a href="#">it</a> <a href="#">excluded</a> based on density.</p></body></html>"##,
            "This is a paragraph with lots of", false,
            "Long paragraph with >= 25% link density should be excluded"
        ),
        (
            "long paragraph with low link density should be included",
            ##"<html><body><div id="main"><p>Main content</p></div><p>This is a very long paragraph with substantial content that has more than eighty characters and contains only <a href="#">one link</a> so the link density is very low.</p></body></html>"##,
            "This is a very long paragraph", true,
            "Long paragraph with < 25% link density should be included"
        ),
        (
            "short paragraph with no links and sentence should be included",
            ##"<html><body><div id="main"><p>Main content</p></div><p>Short sentence.</p></body></html>"##,
            "Short sentence.", true,
            "Short paragraph with 0% link density and sentence should be included"
        ),
        (
            "short paragraph with no links but no sentence should be excluded",
            ##"<html><body><div id="main"><p>Main content</p></div><p>fragment</p></body></html>"##,
            "fragment", false,
            "Short paragraph with 0% link density but no sentence should be excluded"
        ),
        (
            // Raw text keeps the newline, so there is no `". "` and no sentence. SwiftSoup's `text()`
            // would collapse the run to one space and read a sentence, so this row pins the walk.
            "short paragraph whose sentence needs the raw text, not the collapsed text",
            "<html><body><div id=\"main\"><p>Main content</p></div><p>Hi.\nthere</p></body></html>",
            "Hi.\nthere", false,
            "Short paragraph with 0% link density whose raw text holds no sentence"
        ),
        (
            "short paragraph with links should be excluded",
            ##"<html><body><div id="main"><p>Main content</p></div><p>Short with <a href="#">link</a>.</p></body></html>"##,
            "Short with", false,
            "Short paragraph with any links should be excluded"
        ),
    ]

    /// `TestGetArticleParagraphSpecificLogic`: the paragraph rules apply to siblings that are not
    /// themselves candidates, with the candidates built as the reference's test builds them — only
    /// the main div, so the test paragraphs reach the paragraph branch.
    @Test func paragraphRulesApplyToSiblingsThatAreNotCandidates() throws {
        for row in Self.paragraphRows {
            let document = try ScraperDocument.parse(row.html)
            let main = try #require(document.select("#main").first(), "\(row.name)")

            var candidates = ReadabilityCandidates()
            let top = candidates.candidate(for: main)
            top.score = 50

            let result = try Readability.article(top, candidates)
            #expect(result.contains(row.checkParagraph) == row.shouldInclude,
                "\(row.name): \(row.reason)")
        }
    }

    private static let densityRows: [(name: String, content: String, expectIncluded: Bool)] = [
        ("long content with no links",
            "This is a very long paragraph with substantial content that should definitely be included because it has more than 80 characters and no links at all.",
            true),
        ("long content with acceptable link density",
            "This is a very long paragraph with substantial content and <a href='#'>one small link</a> that should be included because the link density is well below 25%.",
            true),
        // Included because it is processed as a sibling, not only through the paragraph rules.
        ("long content with high link density",
            "Short text with <a href='#'>many</a> <a href='#'>different</a> <a href='#'>links</a> here and <a href='#'>more</a> <a href='#'>links</a>.",
            true),
        ("short content with no links and sentence", "This is a sentence.", true),
        // The algorithm includes all candidates' paragraphs, so the paragraph rules are additional.
        ("short content with no links but no sentence", "Just a fragment", true),
        ("short content with links", "Text with <a href='#'>link</a>.", true),
        ("edge case: exactly 80 characters no links",
            "This paragraph has exactly eighty characters and should be included ok.", true),
        ("edge case: 79 characters no links with sentence",
            "This paragraph has seventy-nine characters and should be included.", true),
        ("sentence with period at end", "Sentence ending with period.", true),
        ("sentence with period in middle", "Sentence with period. And more", true),
    ]

    /// `TestGetArticleLinkDensityThresholds`.
    @Test func paragraphsPassOnTheirOwnLengthAndLinkDensity() throws {
        for row in Self.densityRows {
            let html = "<html><body>\n<div id=\"main\"><p>Main content</p></div>\n<p>\(row.content)</p>\n</body></html>"
            let result = try Self.article(of: html)
            let included = result.contains(row.content)
                || result.contains(row.content.replacing("'", with: "\""))
            #expect(included == row.expectIncluded, "\(row.name): included=\(included)")
        }
    }

    /// `TestGetArticleTagWrapping`: a paragraph keeps its tag and every other appended node is wrapped
    /// in `div`, as the reference checks through the reparsed result.
    @Test func paragraphsKeepTheirTagAndOtherNodesBecomeDivs() throws {
        let html = ##"""
            <html><body>
                <div id="main"><p>Main content</p></div>
                <p>Paragraph content that should stay as p tag.</p>
                <div>Div content that should become div tag.</div>
                <span>Span content that should become div tag.</span>
                <section>Section content that should become div tag.</section>
            </body></html>
            """##
        let result = try Self.article(of: html)
        let resultDoc = try ScraperDocument.parse(result)

        #expect(try resultDoc.select("p").array()
            .contains { ReadabilityScoring.text(of: $0).contains("Paragraph content") })
        let divs = try resultDoc.select("div").array()
        #expect(divs.contains { ReadabilityScoring.text(of: $0).contains("Div content") })
        #expect(divs.contains { ReadabilityScoring.text(of: $0).contains("Span content") })
        #expect(divs.contains { ReadabilityScoring.text(of: $0).contains("Section content") })
        #expect(result.hasPrefix("<div>") && result.hasSuffix("</div>"))
    }

    private static let edgeRows: [(name: String, html: String, expected: String)] = [
        // `getTopCandidate` answers the body, and the body has no inner HTML.
        ("empty body", #"<html><body></body></html>"#, #"<div><div></div></div>"#),
        // The body is the top candidate and includes the inner div.
        ("only whitespace content",
            ##"<html><body><div id="main">   </div></body></html>"##,
            ##"<div><div><div id="main">   </div></div></div>"##),
        ("self-closing elements",
            ##"<html><body><div id="main"><p>Content</p><br><img src="test.jpg"></div></body></html>"##,
            ##"<div><div><div id="main"><p>Content</p><br/><img src="test.jpg"/></div></div></div>"##),
        ("nested structure with no text",
            ##"<html><body><div id="main"><div><div></div></div></div></body></html>"##,
            ##"<div><div><div id="main"><div><div></div></div></div></div></div>"##),
        // The `#main` div is selected as the top candidate, not the body.
        ("complex nesting with mixed content",
            ##"<html><body><div id="main"><div class="inner"><span>Nested content</span><p>Paragraph in nested structure.</p></div></div></body></html>"##,
            ##"<div><div><div class="inner"><span>Nested content</span><p>Paragraph in nested structure.</p></div></div></div>"##),
    ]

    /// `TestGetArticleEmptyAndEdgeCases`
    @Test func emptyDocumentsAndSimpleBodiesStillProduceWrappedContent() throws {
        for row in Self.edgeRows {
            #expect(try Self.article(of: row.html) == row.expected, "\(row.name)")
        }
    }
}
