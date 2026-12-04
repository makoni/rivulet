// Ported from Miniflux internal/reader/readability/readability_test.go (Apache-2.0); adapted for
// Swift/SQLite. Every case keeps the reference's input and its expected value, and names the Go test
// it ports. Where the reference reads `doc.Html()` of the whole document, this reads
// `ReadabilityRender.innerHTML(of: document)`, which is goquery's `Html()` for the same tree.

import Testing
import SwiftSoup
@testable import RivuletCore

/// `Readability.removeUnlikelyCandidates`, read case by case against the reference:
/// `TestRemoveUnlikelyCandidates`, `TestRemoveUnlikelyCandidatesShouldRemoveFunction` and
/// `TestRemoveUnlikelyCandidatesPreservation`.
@Suite struct ReadabilityCandidatesTests {
    private static let removalRows: [(name: String, html: String, expected: String)] = [
        (
            "removes elements with popupbody class",
            #"<html><body><div class="popupbody">popup content</div><div class="content">good content</div></body></html>"#,
            #"<html><head></head><body><div class="content">good content</div></body></html>"#
        ),
        (
            "removes elements with -ad in class",
            #"<html><body><div class="super-ad">ad content</div><div class="content">good content</div></body></html>"#,
            #"<html><head></head><body><div class="content">good content</div></body></html>"#
        ),
        (
            "removes elements with g-plus in class",
            #"<html><body><div class="g-plus-share">social content</div><div class="content">good content</div></body></html>"#,
            #"<html><head></head><body><div class="content">good content</div></body></html>"#
        ),
        (
            "removes elements with unlikely candidates in class",
            #"<html><body><div class="banner">banner</div><div class="sidebar">sidebar</div><div class="content">good content</div></body></html>"#,
            #"<html><head></head><body><div class="content">good content</div></body></html>"#
        ),
        (
            "preserves elements with unlikely candidates but also good candidates in class",
            #"<html><body><div class="banner article">mixed content</div><div class="content">good content</div></body></html>"#,
            #"<html><head></head><body><div class="banner article">mixed content</div><div class="content">good content</div></body></html>"#
        ),
        (
            "removes elements with unlikely candidates in id",
            #"<html><body><div id="banner">banner</div><div id="main-content">good content</div></body></html>"#,
            #"<html><head></head><body><div id="main-content">good content</div></body></html>"#
        ),
        (
            "preserves elements with unlikely candidates but also good candidates in id",
            #"<html><body><div id="comment-article">mixed content</div><div id="main">good content</div></body></html>"#,
            #"<html><head></head><body><div id="comment-article">mixed content</div><div id="main">good content</div></body></html>"#
        ),
        (
            "preserves html and body tags",
            #"<html class="banner"><body class="sidebar"><div class="banner">content</div></body></html>"#,
            #"<html class="banner"><head></head><body class="sidebar"></body></html>"#
        ),
        (
            "preserves elements within code blocks",
            #"<html><body><pre><code><span class="banner">code content</span></code></pre><div class="banner">remove this</div></body></html>"#,
            #"<html><head></head><body><pre><code><span class="banner">code content</span></code></pre></body></html>"#
        ),
        (
            "preserves elements within pre tags",
            #"<html><body><pre><div class="sidebar">preformatted content</div></pre><div class="sidebar">remove this</div></body></html>"#,
            #"<html><head></head><body><pre><div class="sidebar">preformatted content</div></pre></body></html>"#
        ),
        (
            "case insensitive matching",
            #"<html><body><div class="BANNER">uppercase banner</div><div class="Banner">mixed case banner</div><div class="content">good content</div></body></html>"#,
            #"<html><head></head><body><div class="content">good content</div></body></html>"#
        ),
        (
            "multiple unlikely patterns in single class",
            #"<html><body><div class="banner sidebar footer">multiple bad</div><div class="content">good content</div></body></html>"#,
            #"<html><head></head><body><div class="content">good content</div></body></html>"#
        ),
        (
            "elements without class or id are preserved",
            #"<html><body><div>no attributes</div><p>paragraph</p></body></html>"#,
            #"<html><head></head><body><div>no attributes</div><p>paragraph</p></body></html>"#
        ),
        (
            "removes nested unlikely elements",
            #"<html><body><div class="main"><div class="banner">nested banner</div><p>good content</p></div></body></html>"#,
            #"<html><head></head><body><div class="main"><p>good content</p></div></body></html>"#
        ),
        (
            "comprehensive unlikely candidates test",
            #"<html><body><div class="breadcrumbs">breadcrumbs</div><div class="combx">combx</div><div class="comment">comment</div><div class="community">community</div><div class="cover-wrap">cover-wrap</div><div class="disqus">disqus</div><div class="extra">extra</div><div class="foot">foot</div><div class="header">header</div><div class="legends">legends</div><div class="menu">menu</div><div class="modal">modal</div><div class="related">related</div><div class="remark">remark</div><div class="replies">replies</div><div class="rss">rss</div><div class="shoutbox">shoutbox</div><div class="skyscraper">skyscraper</div><div class="social">social</div><div class="sponsor">sponsor</div><div class="supplemental">supplemental</div><div class="ad-break">ad-break</div><div class="agegate">agegate</div><div class="pagination">pagination</div><div class="pager">pager</div><div class="popup">popup</div><div class="yom-remote">yom-remote</div><div class="article">good content</div></body></html>"#,
            #"<html><head></head><body><div class="article">good content</div></body></html>"#
        ),
        (
            "preserves good candidates that contain unlikely words",
            #"<html><body><div class="banner article">should be preserved</div><div class="comment main">should be preserved</div><div class="sidebar body">should be preserved</div><div class="footer column">should be preserved</div><div class="header and">should be preserved</div><div class="menu shadow">should be preserved</div><div class="pure-banner">should be removed</div></body></html>"#,
            #"<html><head></head><body><div class="banner article">should be preserved</div><div class="comment main">should be preserved</div><div class="sidebar body">should be preserved</div><div class="footer column">should be preserved</div><div class="header and">should be preserved</div><div class="menu shadow">should be preserved</div></body></html>"#
        ),
    ]

    /// `TestRemoveUnlikelyCandidates`
    @Test func removesUnlikelyCandidatesFromEveryRow() throws {
        for row in Self.removalRows {
            let document = try ScraperDocument.parse(row.html)
            try Readability.removeUnlikelyCandidates(document)
            // The reference compares both sides after `strings.TrimSpace`.
            #expect(UnicodeSpace.trim(ReadabilityRender.innerHTML(of: document))
                == UnicodeSpace.trim(row.expected), "\(row.name)")
        }
    }

    /// `candidates` reads the parent as an element node only. A node written straight on the document —
    /// the tree a programmatic build produces, which the parser itself never makes — has the `Document`
    /// as its parent, so it is not scored at all.
    @Test func contentWrittenOnTheDocumentRootIsNotScored() throws {
        let document = try ScraperDocument.parse("<html><body></body></html>")
        try document.append("<p>This paragraph is long enough to be scored on its own.</p>")

        let candidates = try Readability.candidates(document)
        #expect(candidates[document] == nil)
        #expect(candidates.isEmpty)
    }

    /// The order the candidates are stored in is the order `select(defaultTagsToScore)` matched them,
    /// which is document order, so a tie in `topCandidate` is settled by that order. The reference reads
    /// a Go map, whose order is random, so this pins the port's choice, not the reference's.
    @Test func candidatesAreStoredInDocumentOrder() throws {
        let document = try ScraperDocument.parse(
            "<html><body><section><p>\(text)</p></section><div><p>\(text)</p></div></body></html>")
        let candidates = try Readability.candidates(document)

        #expect(candidates.ordered.map { $0.element?.tagName() } == ["body", "html", "section", "div"])
    }

    /// The order is the order the elements were matched, not the order the tags are listed in
    /// `defaultTagsToScore`: here `p` is read before `section` by the input and after it by the list, and the
    /// two have different parents, so the pins below read the matching order on its own.
    @Test func candidatesIgnoreTheOrderOfTheTagList() throws {
        let document = try ScraperDocument.parse(
            "<html><body><main><p>\(text)</p></main><section>\(text)</section></body></html>")
        let candidates = try Readability.candidates(document)

        #expect(candidates.ordered.map { $0.element?.tagName() } == ["main", "body", "html"])
    }

    /// Two candidates of the same score: the first one stored wins, the first `div`.
    @Test func topCandidateKeepsTheFirstOfTwoEqualScores() throws {
        let document = try ScraperDocument.parse(
            "<html><body><div><p>\(text)</p></div><div><p>\(text)</p></div></body></html>")
        let candidates = try Readability.candidates(document)

        let divs = try document.select("div").array()
        let first = try #require(divs.first)
        let second = divs[1]
        #expect(candidates[first]?.score == candidates[second]?.score)
        #expect(try Readability.topCandidate(document, candidates).element === first)
    }

    /// A document with no scored candidate and no `body` element — a frameset document — is the case the
    /// fallback answers. SwiftSoup's `body()` and `select("body").first()` agree here, both nothing, so
    /// this pins the fallback's answer rather than a difference.
    @Test func topCandidateWithoutCandidatesAnswersNoElement() throws {
        let document = try ScraperDocument.parse("<html><frameset><frame src=\"x\"></frame></frameset></html>")
        let candidates = try Readability.candidates(document)

        #expect(candidates.isEmpty)
        let top = try Readability.topCandidate(document, candidates)
        #expect(top.element == nil)
        #expect(top.score == 0)
    }

    /// Text long enough to be scored (`textLength` of at least 25), with no commas or links, so the
    /// content score is the same for every element that holds it.
    private let text = "aaaaaaaaaaaaaaaaaaaaaaaaaa"

    private static let shouldRemoveRows: [(name: String, attribute: String, attributeType: String,
        expectedRemoved: Bool)] = [
        // The reference's special hardcoded cases.
        ("popupbody in class", "popupbody", "class", true),
        ("contains popupbody in class", "main-popupbody-content", "class", true),
        ("ad suffix in class", "super-ad", "class", true),
        ("ad in middle of class", "pre-ad-post", "class", true),
        ("g-plus in class", "g-plus-share", "class", true),
        ("contains g-plus in class", "social-g-plus-button", "class", true),

        // Unlikely candidates.
        ("banner class", "banner", "class", true),
        ("breadcrumbs class", "breadcrumbs", "class", true),
        ("comment class", "comment", "class", true),
        ("sidebar class", "sidebar", "class", true),
        ("footer class", "footer", "class", true),

        // Unlikely candidates with good candidates (should not be removed).
        ("banner with article", "banner article", "class", false),
        ("comment with main", "comment main", "class", false),
        ("sidebar with body", "sidebar body", "class", false),
        ("footer with column", "footer column", "class", false),
        ("menu with shadow", "menu shadow", "class", false),

        // Case insensitive.
        ("uppercase banner", "BANNER", "class", true),
        ("mixed case comment", "Comment", "class", true),
        ("uppercase with good", "BANNER ARTICLE", "class", false),

        // ID attributes.
        ("banner id", "banner", "id", true),
        ("comment id", "comment", "id", true),
        ("banner with article id", "banner article", "id", false),

        // Good candidates only.
        ("article class", "article", "class", false),
        ("main class", "main", "class", false),
        ("content class", "content", "class", false),
        ("body class", "body", "class", false),

        // No matches.
        ("random class", "random-class", "class", false),
        ("normal content", "normal-content", "class", false),
        ("empty string", "", "class", false),
    ]

    /// `TestRemoveUnlikelyCandidatesShouldRemoveFunction`: whether the div is removed reads the
    /// `shouldRemoveCandidate` answer for the attribute, through the removal pass.
    @Test func removalFollowsShouldRemoveCandidateForEveryAttribute() throws {
        for row in Self.shouldRemoveRows {
            let html = row.attributeType == "class"
                ? #"<html><body><div class="X">content</div></body></html>"#.replacingOccurrences(of: "X", with: row.attribute)
                : #"<html><body><div id="X">content</div></body></html>"#.replacingOccurrences(of: "X", with: row.attribute)

            let document = try ScraperDocument.parse(html)
            let beforeCount = try document.select("div").array().count

            try Readability.removeUnlikelyCandidates(document)

            let afterCount = try document.select("div").array().count
            #expect((beforeCount > afterCount) == row.expectedRemoved, "\(row.name)")
        }
    }

    private static let preservationRows: [(name: String, html: String, checksContentInCodeBlock: Bool)] = [
        ("preserves html tag", #"<html class="banner sidebar footer"><body><div>content</div></body></html>"#, false),
        ("preserves body tag", #"<html><body class="banner sidebar footer"><div>content</div></body></html>"#, false),
        ("preserves elements in pre tags", #"<html><body><pre><span class="banner">code</span></pre></body></html>"#, true),
        ("preserves elements in code tags", #"<html><body><code><span class="sidebar">code</span></code></body></html>"#, true),
        ("preserves nested elements in code blocks", #"<html><body><pre><code><div class="comment"><span class="banner">nested</span></div></code></pre></body></html>"#, true),
        ("preserves elements in mixed code scenarios", #"<html><body><div class="main"><pre><span class="sidebar">code</span></pre><code><div class="banner">more code</div></code></div></body></html>"#, false),
    ]

    /// `TestRemoveUnlikelyCandidatesPreservation`: the `html`, `body`, `pre` and `code` elements are
    /// never removed, and the elements inside code blocks survive.
    @Test func neverRemovesHtmlBodyPreOrCode() throws {
        for row in Self.preservationRows {
            let document = try ScraperDocument.parse(row.html)

            func counts() throws -> [String: Int] {
                var counts: [String: Int] = [:]
                for tag in ["html", "body", "pre", "code"] {
                    counts[tag] = try document.select(tag).array().count
                }
                return counts
            }

            let before = try counts()
            try Readability.removeUnlikelyCandidates(document)
            let after = try counts()

            for tag in ["html", "body", "pre", "code"] {
                #expect(before[tag] == after[tag], "\(row.name): \(tag)")
            }

            if row.checksContentInCodeBlock {
                #expect(try document.select("pre span, code span, pre div, code div").array().count > 0,
                    "\(row.name)")
            }
        }
    }
}
