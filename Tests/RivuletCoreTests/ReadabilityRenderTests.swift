// Pins the renderer the readability port writes its article through, rule by rule, read against the
// reference renderer's output for the same input.
//
// Each case parses the input through `ScraperDocument`, takes the body, and compares it with what
// goquery's `Html()` — `html.Render` from `golang.org/x/net/html` (BSD-3-Clause) — writes for the
// children of that body. The expected strings are the reference renderer's output, produced with Go's
// own libraries. Two of the cases read `ScraperDocument`'s steps rather than the renderer: the line
// endings the input preprocessing normalizes, and the first newline of `pre`, `listing` and
// `textarea`, which the tree builder drops and the renderer writes back.
//
// One case of the reference's output is not in the suite, because the tree SwiftSoup builds for it is
// not the tree Go's tree builder builds (`docs/parity.md`, "Scraper (stage 9)"): `<hr>` inside a `p`,
// where Go closes the `p` at `hr`, writes `<hr/>` and re-opens an empty `p`, while SwiftSoup keeps `hr`
// as a child of the `p`. The void-element case below has no `hr`, so it reads the renderer's rule (`/>`,
// and the empty value of the valueless `disabled`) on a tree both parsers build.

import Testing
import SwiftSoup
@testable import RivuletCore

@Suite struct ReadabilityRenderTests {
    private func rendered(_ input: String) throws -> String {
        let body = try #require(ScraperDocument.parse(input).body())
        return ReadabilityRender.innerHTML(of: body)
    }

    /// Text is escaped with the six characters `html.EscapeString` knows.
    @Test func textIsEscapedWithTheSixCharacters() throws {
        #expect(try rendered("<html><body><p>a &amp; b &lt; c &gt; d \"q\" 's' &#13; e</p></body></html>")
            == #"<p>a &amp; b &lt; c &gt; d &#34;q&#34; &#39;s&#39; &#13; e</p>"#)
    }

    /// An attribute value is escaped with the same six characters.
    @Test func attributeValuesAreEscapedWithTheSixCharacters() throws {
        #expect(try rendered(#"<html><body><a href="x?a=1&amp;b=&quot;2&quot;" title="it's <b>">l</a></body></html>"#)
            == #"<a href="x?a=1&amp;b=&#34;2&#34;" title="it&#39;s &lt;b&gt;">l</a>"#)
    }

    /// goquery's Html renders each child separately. A text node rendered
    /// by itself has no raw-text parent, even when it came from a script.
    @Test func innerHTMLRendersEachChildAsARoot() throws {
        let document = try ScraperDocument.parse("<script>a < b && c</script>")
        let script = try #require(document.select("script").first())
        #expect(ReadabilityRender.innerHTML(of: script) == "a &lt; b &amp;&amp; c")
        #expect(ReadabilityRender.outerHTML(of: script) == "<script>a < b && c</script>")
    }

    /// The text of `script` and `style` is written as it is: SwiftSoup keeps it as a data node.
    @Test func rawTextElementsAreWrittenAsTheyAre() throws {
        #expect(try rendered(#"<html><body><div><script>if (a < b && c) { x = "</p>" }</script><style>p > a { color: red }</style></div></body></html>"#)
            == #"<div><script>if (a < b && c) { x = "</p>" }</script><style>p > a { color: red }</style></div>"#)
    }

    /// A void element is closed with `/>`, and a valueless attribute is written with an empty value.
    @Test func voidElementsAreClosedWithASlash() throws {
        #expect(try rendered(#"<html><body><p>x<br>y<img src="a.png" alt=""><input type="checkbox" disabled></p></body></html>"#)
            == #"<p>x<br/>y<img src="a.png" alt=""/><input type="checkbox" disabled=""/></p>"#)
    }

    /// The first newline of `pre`, `listing` and `textarea` is dropped by the tree builder and written
    /// back by the renderer, so a second newline in the input survives as one.
    @Test func theLeadingNewlineIsDroppedThenWrittenBack() throws {
        #expect(try rendered("<html><body><pre>\n\nx</pre><listing>\n\ny</listing></body></html>")
            == "<pre>\n\nx</pre><listing>\n\ny</listing>")
    }

    /// CR LF and a lone CR are one LF before anything is parsed, in text and in attribute values; a
    /// newline after a comment is not the element's first text and stays.
    @Test func lineEndingsAreNormalizedBeforeParsing() throws {
        #expect(try rendered("<html><body><p>a\r\nb\rc</p><pre>\r\nx</pre><pre><!--c-->\ny</pre><textarea>\n\nt</textarea><p title=\"a\r\nb\">z</p></body></html>")
            == "<p>a\nb\nc</p><pre>x</pre><pre><!--c-->\ny</pre><textarea>\n\nt</textarea><p title=\"a\nb\">z</p>")
    }

    /// A comment is written as `<!--data-->`.
    @Test func commentsAreWrittenAsComments() throws {
        #expect(try rendered("<html><body><p>before<!-- a comment -->after</p></body></html>")
            == "<p>before<!-- a comment -->after</p>")
    }

    /// The data is written through `escapeComment`, which knows two characters only: `&` is `&amp;`
    /// whatever it is, and `>` is `&gt;` only as the first byte of the data or after `!` or `-`. Each
    /// expected value is the reference's, produced with Go's own libraries for the same input.
    @Test func commentDataIsEscapedByTheReferencesEscapeComment() throws {
        #expect(try rendered("<html><body><p>a<!-- x & y > z --!> w -></p></body></html>")
            == "<p>a<!-- x &amp; y > z --> w -&gt;</p>")
        #expect(try rendered("<html><body><p><!--> a --></p></body></html>") == "<p><!----> a --&gt;</p>")
        #expect(try rendered("<html><body><p><!--a->b--></p></body></html>") == "<p><!--a-&gt;b--></p>")
        #expect(try rendered("<html><body><p><!--x!>y--></p></body></html>") == "<p><!--x!&gt;y--></p>")
        #expect(try rendered("<html><body><p><!-- a&b-> c--></p></body></html>")
            == "<p><!-- a&amp;b-&gt; c--></p>")
    }

    /// `noscript` is not one of the elements whose text is written as it is here. Go reads its content as
    /// raw text and does not decode it, so it writes what it read; SwiftSoup decodes the content, so
    /// writing that text as it is would turn escaped text into markup, and the text is escaped like any
    /// other. For the input below the two answers are the same bytes.
    @Test func noscriptTextIsEscapedLikeAnyOtherText() throws {
        #expect(try rendered("<html><body><noscript>&lt;img src=x&gt; &amp; y &gt;</noscript></body></html>")
            == "<noscript>&lt;img src=x&gt; &amp; y &gt;</noscript>")
    }

    /// The one case where the port's answer is not the reference's, because the two parsers keep different
    /// data: Go's raw text for `noscript` is the input as it read it, while SwiftSoup decodes the character
    /// references, so the escaped text here is what the port writes for the text it holds.
    @Test func noscriptTextDecodedBySwiftSoupIsEscapedBack() throws {
        #expect(try rendered("<html><body><noscript>&lt;img src=\"x\"&gt;</noscript></body></html>")
            == "<noscript>&lt;img src=&#34;x&#34;&gt;</noscript>")
        // Go's own answer for the same input, read with `cmd/render`, keeps the quote as it read it:
        // `<noscript>&lt;img src="x"&gt;</noscript>`.
    }

    /// `render1` stops after the children of a `plaintext` element and writes no end tag, so the element
    /// that holds it and its ancestors are written without their closing tags. Here the closing tags after
    /// the data are the data: `plaintext` content is read to the end of the input.
    @Test func plaintextEndsTheRenderingOfTheElementThatHoldsIt() throws {
        #expect(try rendered("<html><body><div><span><plaintext>x & y</span></div></body></html>")
            == "<div><span><plaintext>x & y</span></div></body></html>")

        let document = try ScraperDocument.parse("<html><body><div><span><plaintext>x & y</span></div></body></html>")
        let div = try #require(document.select("div").first())
        let span = try #require(document.select("span").first())
        #expect(ReadabilityRender.outerHTML(of: div) == "<div><span><plaintext>x & y</span></div></body></html>")
        #expect(ReadabilityRender.outerHTML(of: span) == "<span><plaintext>x & y</span></div></body></html>")
    }

    /// `render` turns the abort into success at the top of each call, so `innerHTML` goes on with the next
    /// child. A page cannot build such a tree — `plaintext` content runs to the end of the input — so this
    /// case builds it, and the expected value is what the reference's rule gives.
    @Test func innerHTMLGoesOnWithTheChildAfterThePlaintextOne() throws {
        let div = try #require(ScraperDocument.parse("<html><body><div></div></body></html>").select("div").first())
        try div.append("<plaintext>x")
        try div.append("<p>u</p>")
        #expect(ReadabilityRender.innerHTML(of: div) == "<plaintext>x<p>u</p>")
    }

    /// An entity is decoded once by the parser and is not re-encoded by the renderer, which knows
    /// only its six characters.
    @Test func entitiesAreDecodedOnce() throws {
        #expect(try rendered("<html><body><p>caf&eacute; &nbsp; &copy; &#x1F600;</p></body></html>")
            == "<p>caf\u{E9} \u{A0} \u{A9} \u{1F600}</p>")
    }

    /// The attributes are written in the order the input carried them.
    @Test func attributeOrderIsTheInputOrder() throws {
        #expect(try rendered(#"<html><body><div id="a" class="b c" data-x="1"><span>s</span>tail</div></body></html>"#)
            == #"<div id="a" class="b c" data-x="1"><span>s</span>tail</div>"#)
    }

    /// The elements the parser adds to a tree goquery would have built are part of the output.
    @Test func impliedElementsAreWritten() throws {
        #expect(try rendered("<html><body><table><tr><td>cell</td></tr></table><ul><li>one<li>two</ul></body></html>")
            == "<table><tbody><tr><td>cell</td></tr></tbody></table><ul><li>one</li><li>two</li></ul>")
    }

    /// A `p` is closed by the next `p`.
    @Test func pIsClosedByTheNextP() throws {
        #expect(try rendered("<html><body><p>one<p>two</body></html>") == "<p>one</p><p>two</p>")
    }
}
