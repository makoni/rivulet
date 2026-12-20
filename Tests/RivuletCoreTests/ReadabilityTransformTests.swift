// Ported from Miniflux internal/reader/readability/readability_test.go (Apache-2.0); adapted for
// Swift/SQLite. Every case keeps the reference's input and its expected value, and names the Go test
// it ports. The reference wraps every input in `<html><body>…</body></html>` and compares the body's
// `Html()` after trimming; this does the same, reading the body through
// `ReadabilityRender.innerHTML(of:)`.

import Testing
import SwiftSoup
@testable import RivuletCore

/// `Readability.transformMisusedDivsIntoParagraphs`, read case by case against the reference:
/// `TestTransformMisusedDivsIntoParagraphs` and `TestTransformMisusedDivsIntoParagraphsEdgeCases`.
///
/// One case of `TestTransformMisusedDivsIntoParagraphs` is left out because the two parsers disagree on
/// it: for `<div>Text <a/> more text</div>` the reference answers
/// `<div>Text <a> more text</a></div>`, because Go's tree builder does not close a self-closing start
/// tag for `a` and the anchor swallows the rest of the div, while SwiftSoup closes it at once and
/// answers `<div>Text <a></a> more text</div>`. The div keeps its name either way, so the rule the case
/// pins is not at issue.
@Suite struct ReadabilityTransformTests {
    private static let rows: [(name: String, input: String, expected: String)] = [
        ("div with only text should become paragraph",
            #"<div>Simple text content</div>"#, #"<p>Simple text content</p>"#),
        ("div with inline elements should become paragraph",
            #"<div>Text with <span>inline</span> and <em>emphasis</em></div>"#,
            #"<p>Text with <span>inline</span> and <em>emphasis</em></p>"#),
        ("div with strong and other inline elements",
            #"<div>Some <strong>bold</strong> and <i>italic</i> text</div>"#,
            #"<p>Some <strong>bold</strong> and <i>italic</i> text</p>"#),
        ("div with anchor tag should NOT become paragraph",
            ##"<div>Text with <a href="#">link</a></div>"##,
            ##"<div>Text with <a href="#">link</a></div>"##),
        ("div with paragraph should NOT become paragraph",
            #"<div><p>Nested paragraph</p></div>"#, #"<div><p>Nested paragraph</p></div>"#),
        ("div with blockquote should NOT become paragraph",
            #"<div><blockquote>Quote</blockquote></div>"#, #"<div><blockquote>Quote</blockquote></div>"#),
        // The outer div has a nested div, so it stays; the inner div has text only, so it is renamed.
        ("div with nested div should NOT become paragraph",
            #"<div><div>Nested div</div></div>"#, #"<div><p>Nested div</p></div>"#),
        ("div with img should NOT become paragraph",
            #"<div><img src="test.jpg" alt="test"></div>"#, #"<div><img src="test.jpg" alt="test"/></div>"#),
        ("div with ol should NOT become paragraph",
            #"<div><ol><li>Item</li></ol></div>"#, #"<div><ol><li>Item</li></ol></div>"#),
        ("div with ul should NOT become paragraph",
            #"<div><ul><li>Item</li></ul></div>"#, #"<div><ul><li>Item</li></ul></div>"#),
        ("div with pre should NOT become paragraph",
            #"<div><pre>Code block</pre></div>"#, #"<div><pre>Code block</pre></div>"#),
        // The tree builder inserts the implied tbody, as the reference notes.
        ("div with table should NOT become paragraph",
            #"<div><table><tr><td>Cell</td></tr></table></div>"#,
            #"<div><table><tbody><tr><td>Cell</td></tr></tbody></table></div>"#),
        ("div with dl should NOT become paragraph",
            #"<div><dl><dt>Term</dt><dd>Definition</dd></dl></div>"#,
            #"<div><dl><dt>Term</dt><dd>Definition</dd></dl></div>"#),
        ("empty div should become paragraph", #"<div></div>"#, #"<p></p>"#),
        ("div with only whitespace should become paragraph", #"<div>   </div>"#, #"<p>   </p>"#),
        ("case insensitive matching - uppercase A",
            ##"<div>Text with <A href="#">link</A></div>"##, ##"<div>Text with <a href="#">link</a></div>"##),
        ("case insensitive matching - uppercase IMG",
            #"<div><IMG src="test.jpg"></div>"#, #"<div><img src="test.jpg"/></div>"#),
        ("multiple divs transformation",
            #"<div>Text only</div><div><p>Has paragraph</p></div><div>More text</div>"#,
            #"<p>Text only</p><div><p>Has paragraph</p></div><p>More text</p>"#),
        ("nested divs where inner gets transformed",
            #"<div><div>Inner text only</div><p>Paragraph</p></div>"#,
            #"<div><p>Inner text only</p><p>Paragraph</p></div>"#),
    ]

    /// `TestTransformMisusedDivsIntoParagraphs`
    @Test func renamesMisusedDivsToParagraphs() throws {
        for row in Self.rows {
            let document = try ScraperDocument.parse("<html><body>\(row.input)</body></html>")
            try Readability.transformMisusedDivsIntoParagraphs(document)
            let body = try #require(document.body(), "\(row.name)")
            // The reference compares both sides after `strings.TrimSpace`.
            #expect(UnicodeSpace.trim(ReadabilityRender.innerHTML(of: body))
                == UnicodeSpace.trim(row.expected), "\(row.name)")
        }
    }

    /// `TestTransformMisusedDivsIntoParagraphsEdgeCases`: a document with no divs.
    @Test func documentWithoutDivsIsLeftAlone() throws {
        let document = try ScraperDocument.parse(
            #"<html><body><p>No divs here</p><span>Just other elements</span></body></html>"#)
        try Readability.transformMisusedDivsIntoParagraphs(document)
        #expect(UnicodeSpace.trim(ReadabilityRender.innerHTML(of: try #require(document.body())))
            == #"<p>No divs here</p><span>Just other elements</span>"#)
    }

    /// `TestTransformMisusedDivsIntoParagraphsEdgeCases`: an empty document.
    @Test func emptyDocumentSurvivesTheTransformation() throws {
        let document = try ScraperDocument.parse("<html><body></body></html>")
        try Readability.transformMisusedDivsIntoParagraphs(document)
        #expect(UnicodeSpace.trim(ReadabilityRender.innerHTML(of: try #require(document.body()))) == "")
    }

    /// `TestTransformMisusedDivsIntoParagraphsEdgeCases`: the outer divs hold divs, so they stay;
    /// only the innermost div, with text only, is renamed.
    @Test func deeplyNestedDivsTransformOnlyTheInnermost() throws {
        let document = try ScraperDocument.parse(
            #"<html><body><div><div><div>Deep text</div></div></div></body></html>"#)
        try Readability.transformMisusedDivsIntoParagraphs(document)
        #expect(UnicodeSpace.trim(ReadabilityRender.innerHTML(of: try #require(document.body())))
            == #"<div><div><p>Deep text</p></div></div>"#)
    }

    /// `TestTransformMisusedDivsIntoParagraphsEdgeCases`: complex mixed content — 3 paragraphs
    /// (the original `p` plus the two renamed divs) and 2 divs left standing.
    @Test func mixedContentCountsParagraphsAndDivsAfterTheTransformation() throws {
        let document = try ScraperDocument.parse(##"""
            <html><body>
                <div>Text only div</div>
                <div><a href="#">Link div</a></div>
                <div><span>Inline</span> text</div>
                <div><p>Block element</p></div>
            </body></html>
            """##)
        try Readability.transformMisusedDivsIntoParagraphs(document)
        #expect(try document.select("p").array().count == 3)
        #expect(try document.select("div").array().count == 2)
    }
}
