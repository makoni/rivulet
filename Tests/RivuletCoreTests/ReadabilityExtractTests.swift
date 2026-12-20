// Ported from Miniflux internal/reader/readability/readability_test.go (Apache-2.0); adapted for
// Swift/SQLite. Every case keeps the reference's input and its expected value, and names the Go test
// it ports.

import Foundation
import Testing
import SwiftSoup
@testable import RivuletCore

/// `Readability.extractContent`, case by case, plus the two fixture pages read end to end against
/// `Fixtures/readability/golden/`.
///
/// Two groups of upstream tests are not ported here. `TestExtractContentWithBrokenReader`: the
/// reference reads an `io.Reader` whose read can fail, and the port reads a `String`, so there is no
/// reader that can fail. `TestCandidateString`, `TestCandidateListString` and
/// `TestCandidateStringEdgeCases`: the reference uses those string forms only in a debug log line,
/// `RivuletCore` has no logging layer, so the port has no string form.
@Suite struct ReadabilityExtractTests {
    /// The reference's normalization for the content assertions that read the extracted content
    /// without its layout.
    private static func withoutLayoutWhitespace(_ content: String) -> String {
        content.replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
    }

    /// `TestBaseURL`
    @Test func absoluteBaseURLIsTrimmedAndKept() throws {
        let html = #"""
            <html>
                <head>
                    <base href="https://example.org/ ">
                </head>
                <body>
                    <article>
                        Some content
                    </article>
                </body>
            </html>
            """#
        let (baseURL, _) = try Readability.extractContent(html)
        #expect(baseURL == "https://example.org/")
    }

    /// `TestMultipleBaseURL`: the first `head base` wins.
    @Test func firstBaseElementIsTheOneRead() throws {
        let html = #"""
            <html>
                <head>
                    <base href="https://example.org/ ">
                    <base href="https://example.com/ ">
                </head>
                <body>
                    <article>
                        Some content
                    </article>
                </body>
            </html>
            """#
        let (baseURL, _) = try Readability.extractContent(html)
        #expect(baseURL == "https://example.org/")
    }

    /// `TestRelativeBaseURL`: a relative href is not an absolute URL, so nothing is kept.
    @Test func relativeBaseURLIsKeptAsEmpty() throws {
        let html = #"""
            <html>
                <head>
                    <base href="/test/ ">
                </head>
                <body>
                    <article>
                        Some content
                    </article>
                </body>
            </html>
            """#
        let (baseURL, _) = try Readability.extractContent(html)
        #expect(baseURL == "")
    }

    /// `TestWithoutBaseURL`
    @Test func missingBaseElementKeepsTheBaseURLEmpty() throws {
        let html = #"""
            <html>
                <head>
                    <title>Test</title>
                </head>
                <body>
                    <article>
                        Some content
                    </article>
                </body>
            </html>
            """#
        let (baseURL, _) = try Readability.extractContent(html)
        #expect(baseURL == "")
    }

    /// `TestRemoveStyleScript`
    @Test func scriptAndStyleElementsAreRemovedBeforeTheExtraction() throws {
        let html = #"""
            <html>
                <head>
                    <title>Test</title>
                        <script src="tololo.js"></script>
                </head>
                <body>
                    <script src="tololo.js"></script>
                    <style>
                        h1 {color:red;}
                        p {color:blue;}
                    </style>
                    <article>Some content</article>
                </body>
            </html>
            """#
        let (_, content) = try Readability.extractContent(html)
        #expect(Self.withoutLayoutWhitespace(content) ==
            #"<div><div><article>Somecontent</article></div></div>"#)
    }

    /// `TestRemoveBlacklist`
    @Test func blacklistedClassesAreRemovedAndTheLegitOneSurvives() throws {
        let html = #"""
            <html>
                <head>
                    <title>Test</title>
                </head>
                <body>
                    <article class="super-ad">Some content</article>
                    <article class="g-plus-crap">Some other thing</article>
                    <article class="stuff popupbody">And more</article>
                    <article class="legit">Valid!</article>
                </body>
            </html>
            """#
        let (_, content) = try Readability.extractContent(html)
        #expect(Self.withoutLayoutWhitespace(content) ==
            #"<div><div><articleclass="legit">Valid!</article></div></div>"#)
    }

    /// `TestNestedSpanInCodeBlock`
    @Test func codeBlockContentSurvivesTheRemovalPass() throws {
        let html = #"""
            <html>
                <head>
                    <title>Test</title>
                </head>
                <body>
                    <article><p>Some content</p><pre><code class="hljs-built_in">Code block with <span class="hljs-built_in">nested span</span> <span class="hljs-comment"># exit 1</span></code></pre></article>
                </body>
            </html>
            """#
        let (_, content) = try Readability.extractContent(html)
        #expect(content == #"<div><div><p>Some content</p><pre><code class="hljs-built_in">Code block with <span class="hljs-built_in">nested span</span> <span class="hljs-comment"># exit 1</span></code></pre></div></div>"#)
    }

    /// The reference's `ExtractContent` output for `Fixtures/readability/miniflux_github.html`, byte for
    /// byte. The reference answers the base URL `""` for it.
    ///
    /// The page's octicon `svg` has a `viewBox` attribute: the reference keeps the case the SVG table gives
    /// it inside foreign content, where SwiftSoup lowercases it, so the parse rule for foreign content is
    /// what makes the two outputs agree here.
    @Test func githubPageExtractsToItsGolden() throws {
        let page = Fixtures.utf8(try Fixtures.data("readability/miniflux_github.html"))
        let (baseURL, content) = try Readability.extractContent(page)
        #expect(baseURL == "")
        let golden = try Fixtures.data("readability/golden/miniflux_github.html.golden")
        #expect(Data(content.utf8) == golden)
    }

    /// The reference's `ExtractContent` output for `Fixtures/readability/miniflux_wikipedia.html`, byte for
    /// byte with one difference, which the case reads as it is.
    ///
    /// The attributes of the 12 `a` tags the extraction keeps are written sorted, as the reference writes
    /// them (`addFormattingElement`). The one difference is the tracking pixel inside `noscript`:
    /// Go reads `noscript` as raw text, so it writes the `img` as the page wrote it, while SwiftSoup parses
    /// it as an element and the port's renderer closes a void element with `/>`. One byte, and the golden
    /// holds that `noscript` exactly once.
    @Test func wikipediaPageExtractsToItsGolden() throws {
        let page = Fixtures.utf8(try Fixtures.data("readability/miniflux_wikipedia.html"))
        let (baseURL, content) = try Readability.extractContent(page)
        #expect(baseURL == "")

        let golden = try Fixtures.data("readability/golden/miniflux_wikipedia.html.golden")
        let goldenText = try #require(String(validating: golden, as: UTF8.self))
        #expect(goldenText.components(separatedBy: Self.noscriptPixel).count - 1 == 1)
        // Bytes, not `String` equality, which reads canonically equivalent text as equal.
        let expected = goldenText.replacingOccurrences(of: Self.noscriptPixel,
            with: Self.noscriptPixelAsThePortWritesIt)
        #expect(Data(content.utf8) == Data(expected.utf8))
    }

    /// `ExtractContent` answers the parse failure for a page nested past the open-element limit, which is
    /// what a hostile page reaches: `goquery.NewDocumentFromReader` answers `html: open stack of elements
    /// exceeds 512 nodes`, and the reference returns that error from `ExtractContent`.
    @Test func aPagePastTheOpenElementLimitAnswersTheParseFailure() throws {
        let html = "<html><body>" + String(repeating: "<div>", count: 511) + "x</body></html>"
        #expect(throws: ScraperDocument.TooDeep()) { try Readability.extractContent(html) }
    }

    /// The tracking pixel as the reference writes it, inside a `noscript` it reads as raw text.
    private static let noscriptPixel = #"<noscript><img src="https://login.wikimedia.org/wiki/Special:CentralAutoLogin/start?type=1x1" alt="" width="1" height="1" style="border: none; position: absolute;"></noscript>"#

    /// The same pixel as the port writes it: SwiftSoup parsed the `img` as an element, so the renderer
    /// closes it with `/>`.
    private static let noscriptPixelAsThePortWritesIt = #"<noscript><img src="https://login.wikimedia.org/wiki/Special:CentralAutoLogin/start?type=1x1" alt="" width="1" height="1" style="border: none; position: absolute;"/></noscript>"#

    /// A case the reference's table does not have, read with Go's own libraries for the same page: the class
    /// is read with Go's lowercase mapping and on bytes, so both of these divs are removed.
    @Test func keywordChecksRemoveTheDivForTheValuesGoMatches() throws {
        let sentence = "Lorem ipsum, dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua, ut enim."
        for name in ["foot\u{301}er", "s\u{130}debar"] {
            let html = "<html><body><div class=\"\(name)\"><p>\(sentence)</p></div><p>Short one.</p></body></html>"
            let (base, content) = try Readability.extractContent(html)
            #expect(base == "")
            #expect(content == "<div><div><p>Short one.</p></div></div>", "\(name)")
        }
    }
}
