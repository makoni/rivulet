// Ported from golang.org/x/net/html (`parse.go`) (BSD-3-Clause), the tree builder goquery builds its
// documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for Swift/SQLite. Every case
// says what the reference answers for the same input, read with Go's own libraries.

import Foundation
import Testing
@testable import RivuletCore

/// `ScraperFormattingGuard`, rule by rule. The guard counts the stack of open elements the reference builds
/// while it reads the tokens, so each case pins what `check` answers, and what `ScraperDocument.parse` answers
/// for the same page — the reference's error for the pages it refuses, and its tree for the pages it accepts.
@Suite struct ScraperFormattingGuardTests {
    /// golang.org/x/net/html v0.57.0 accepts these flat pages. A script or style
    /// restores the surrounding insertion mode, and each option closes the previous one.
    @Test(arguments: ["<script>x</script><div>two</div>", "<style></style><p>three</p>", "<option>x"])
    func flatSiblingsDoNotAccumulateOnTheStack(_ fragment: String) throws {
        let page = "<!doctype html><html><body>" + String(repeating: fragment, count: 600) + "</body></html>"
        try ScraperFormattingGuard.check(page)
        let body = try #require(ScraperDocument.parse(page).body())
        #expect(body.children().size() >= 600)
    }

    /// inBodyIM closes the preceding term or description on either start tag.
    @Test func definitionListWithOmittedEndTagsStaysFlat() throws {
        let input = "<dl>" + String(repeating: "<dt>term<dd>definition", count: 300) + "</dl>"
        try ScraperFormattingGuard.check(input)
        let document = try ScraperDocument.parse(input)
        #expect(try document.select("dl > dt").size() == 300)
        #expect(try document.select("dl > dd").size() == 300)
    }

    /// Go pops each self-closing foreign element immediately, including a
    /// foreign root. Ordinary HTML start tags still ignore the slash.
    @Test(arguments: [("svg", "path"), ("math", "mspace")])
    func selfClosingForeignSiblingsRemainFlat(root: String, name: String) throws {
        let group = "<\(root)>" + String(repeating: "<\(name)/>", count: 600) + "</\(root)>"
        let page = "<body>" + group + String(repeating: "<\(root)/>", count: 600) + "<p>Story</p>"
        let document = try ScraperDocument.parse(page)
        #expect(try document.select("\(root) > \(name)").size() == 600)
        #expect(try document.select("body > p").text() == "Story")
        #expect(throws: ScraperDocument.TooDeep()) {
            try ScraperFormattingGuard.check(String(repeating: "<div/>", count: 600))
        }
    }

    /// A table does not create a formatting marker. Markers created by
    /// objects end when their element closes. Both leave earlier entries active.
    @Test(arguments: ["table", "object", "applet", "marquee"])
    func closedElementsDoNotHideEarlierFormatting(_ name: String) {
        let input = (1...510).map { id in
            let start = "<p><b id=\(id)>x"
            if name == "table" { return start + "</p><table></table>" }
            return start + "<\(name)>y</\(name)></p>"
        }.joined()
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperFormattingGuard.check(input) }
    }

    /// 508 inactive entries would exceed the limit if reconstructed on the
    /// six-element stack of the cell. The cell's marker keeps them out.
    @Test func cellMarkerSeparatesActiveFormatting() throws {
        let entries = (1...508).map { "<b id=\($0)>" }.joined()
        try ScraperFormattingGuard.check("<p>" + entries + "x</p><table><tr><td>y</td></tr></table>")
    }

    /// The reference refuses 600 formatting elements that are reopened onto its stack rather than closed, so
    /// the guard reads 600 entries. SwiftSoup's work on the same input is quadratic, which is why the guard
    /// reads the page before the parse: the reference's own answer is its error.
    @Test func reopenedFormattingElementsPastTheLimitThrowTooDeep() throws {
        let input = "<html><body>" + (1...600).map { "<b id=\($0)>" }.joined() + "x</body></html>"
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperFormattingGuard.check(input) }

        let clock = ContinuousClock()
        let start = clock.now
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperDocument.parse(input) }
        #expect(clock.now - start < .seconds(2), "the parse took \(clock.now - start)")
    }

    /// Each `p` here reopens every `b` the list still holds, so the reference is cubic on this input and refuses
    /// it once the stack passes the limit. The tree is only a few levels deep, so this is the guard reading the
    /// entries, not the depth.
    @Test func theReopenedParagraphCaseThrowsPastTheLimit() throws {
        let input = "<html><body>" + (1...2000).map { "<p><b id=\($0)>x</p>" }.joined() + "</body></html>"
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperFormattingGuard.check(input) }

        let clock = ContinuousClock()
        let start = clock.now
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperDocument.parse(input) }
        #expect(clock.now - start < .seconds(2), "the parse took \(clock.now - start)")
    }

    /// Closed at every start tag, the stack holds one entry, so the page parses and the tree is the
    /// reference's.
    @Test func formattingElementsClosedEachTimeParse() throws {
        let input = "<html><body>" + String(repeating: "<b>x</b>", count: 600) + "</body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(input) }

        let body = try #require(ScraperDocument.parse(input).body())
        #expect(ReadabilityRender.innerHTML(of: body) == String(repeating: "<b>x</b>", count: 600))
    }

    /// The Noah's Ark clause: three per family, so the 600 identical entries here never reach the limit and the
    /// reference accepts the page. Without the clause the same page counts 600 entries, which is the red this
    /// case is written to show. The tree it accepts is the reference's, read on six of the same entries.
    @Test func threeIdenticalEntriesPerFamilyAreWhatTheCountCarries() throws {
        let repeated = "<html><body>" + String(repeating: "<p><b class=\"c\">x</p>", count: 600) + "</body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(repeated) }

        // Go: `<p><b class="c">x</b></p>` then one more level of `b` at each `p`, three of them kept.
        let small = "<html><body>" + String(repeating: "<p><b class=\"c\">x</p>", count: 6) + "</body></html>"
        let body = try #require(ScraperDocument.parse(small).body())
        #expect(ReadabilityRender.innerHTML(of: body) == "<p><b class=\"c\">x</b></p>"
            + "<p><b class=\"c\"><b class=\"c\">x</b></b></p>"
            + "<p><b class=\"c\"><b class=\"c\"><b class=\"c\">x</b></b></b></p>"
            + "<p><b class=\"c\"><b class=\"c\"><b class=\"c\"><b class=\"c\">x</b></b></b></b></p>"
            + "<p><b class=\"c\"><b class=\"c\"><b class=\"c\"><b class=\"c\">x</b></b></b></b></p>"
            + "<p><b class=\"c\"><b class=\"c\"><b class=\"c\"><b class=\"c\">x</b></b></b></b></p>")
    }

    /// The `a` rule: every start tag takes the last `a` out of the list and closes it, so 600 of them keep one
    /// entry and the page parses, as the reference says it does.
    @Test func everyOpenTagTakesTheLastOfItsNameOutOfTheList() throws {
        let input = "<html><body>" + (0..<600).map { "<a href=\"\($0)\">" }.joined() + "x</body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(input) }

        let body = try #require(ScraperDocument.parse(input).body())
        #expect(ReadabilityRender.innerHTML(of: body)
            == (0..<599).map { "<a href=\"\($0)\"></a>" }.joined() + "<a href=\"599\">x</a>")
    }

    /// The marker a cell appends, and the end tag of the cell clears back to it: 600 cells each with its own
    /// entry never reach the limit, and the reference accepts the page.
    @Test func theMarkerEachCellAppendsEndsAtTheCellEndTag() throws {
        let cells = (1...600).map { "<td><b id=\($0)>x</td>" }.joined()
        let input = "<html><body><table><tr>" + cells + "</tr></table></body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(input) }

        let body = try #require(ScraperDocument.parse(input).body())
        #expect(ReadabilityRender.innerHTML(of: body)
            == "<table><tbody><tr>" + (1...600).map { "<td><b id=\"\($0)\">x</b></td>" }.joined()
                + "</tr></tbody></table>")
    }

    /// A marker that is never cleared: the entries after the last marker are what the limit counts, so the same
    /// 600 entries inside one cell are refused, as the reference refuses them.
    @Test func theEntriesAfterTheLastMarkerAreWhatTheLimitCounts() throws {
        let input = "<html><body><table><tr><td>"
            + (1...600).map { "<b id=\($0)>x" }.joined() + "</td></tr></table></body></html>"
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperFormattingGuard.check(input) }
    }

    /// The walk stops at the marker the cell appends: the `b` entry is still in the list but was taken off the
    /// stack by `</p>`, so it is not reconstructed for the text inside the cell, and the cell's content is not
    /// put inside the `b`. Without the marker the walk reaches back to the entry, which is the red this case shows.
    @Test func theReconstructWalkStopsAtTheMarkerTheCellAppends() throws {
        let input = "<html><body><p><b id=1>x</p><table><tr><td>y</td></tr></table></body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(input) }

        let body = try #require(ScraperDocument.parse(input).body())
        #expect(ReadabilityRender.innerHTML(of: body)
            == "<p><b id=\"1\">x</b></p><table><tbody><tr><td>y</td></tr></tbody></table>")
    }

    /// Closed formatting elements before the table leave the cell unformatted.
    @Test func closedFormattingBeforeATableStaysClosed() throws {
        let input = "<html><body>" + String(repeating: "<b>x</b>", count: 600)
            + "<table><tr><td>y</td></tr></table></body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(input) }

        let body = try #require(ScraperDocument.parse(input).body())
        #expect(ReadabilityRender.innerHTML(of: body) == String(repeating: "<b>x</b>", count: 600)
            + "<table><tbody><tr><td>y</td></tr></tbody></table>")
    }

    /// The limit is read at exactly `maxOpenElements`, as the reference reads it: 509 entries inside the two of
    /// `html` and `body` reach 512 and parse, one more is refused. The page that parses is the reference's tree,
    /// read on six of the same entries.
    @Test func theLimitIsReadAtExactlyTheLimit() throws {
        func page(_ count: Int) -> String {
            "<html><body>" + (1...count).map { "<p><b id=\($0)>x</p>" }.joined() + "</body></html>"
        }
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(page(509)) }
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperFormattingGuard.check(page(510)) }

        // Go: one `p` per entry, each holding every `b` the list had reconstructed before it.
        let small = page(6)
        let body = try #require(ScraperDocument.parse(small).body())
        #expect(ReadabilityRender.innerHTML(of: body)
            == (1...6).map { i in "<p>" + (1...i).map { "<b id=\"\($0)\">" }.joined() + "x"
                + String(repeating: "</b>", count: i) + "</p>" }.joined())
    }

    /// `inBodyIM` reads an `image` start tag as `img`, which is void, so the reference pops it at once and the
    /// stack stays at `html body`: 600 of them are accepted. Without the mapping the guard keeps each `image`
    /// open, which is the red this case shows. The tree is the reference's, read on six of the same tags.
    @Test func anImageStartTagIsReadAsImgByTheGuard() throws {
        let repeated = "<html><body>" + String(repeating: "<image>", count: 600) + "</body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(repeated) }

        // Go: `<img/>` for each, on the same stack.
        let small = "<html><body>" + String(repeating: "<image>", count: 6) + "</body></html>"
        let body = try #require(ScraperDocument.parse(small).body())
        #expect(ReadabilityRender.innerHTML(of: body) == String(repeating: "<img/>", count: 6))
    }

    /// The stack exceeds its limit before the textarea opens.
    @Test func nestedFormattingExceedsTheLimitBeforeRawText() throws {
        let entries = (1...514).map { "<b id=\($0)>" }.joined()
        let input = "<html><body>" + entries + "<textarea> \n<table><tr><td>z</td></tr></table></body></html>"
        #expect(throws: ScraperDocument.TooDeep()) { try ScraperFormattingGuard.check(input) }
    }

    /// The textarea consumes the rest as text. The apparent table adds
    /// no elements, including when the textarea itself reaches the limit.
    @Test func unclosedTextareaConsumesTheRemainingMarkup() throws {
        let entries = (1...6).map { "<b id=\($0)>" }.joined()
        let input = "<html><body>" + entries + "<textarea> \n<table><tr><td>z</td></tr></table></body></html>"
        #expect(throws: Never.self) { try ScraperFormattingGuard.check(input) }
        let nested = String(repeating: "<div>", count: 509)
        try ScraperFormattingGuard.check(nested + "<textarea> \n<table><tr><td>z</td></tr></table>")
    }
}
