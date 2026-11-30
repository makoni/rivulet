// Ported from golang.org/x/net/html (`render.go`) (BSD-3-Clause); adapted for Swift/SQLite.

import Testing
@testable import RivuletCore

/// The renderer rules the media proxy rewrite writes a document with, read on documents that carry
/// no media link, so only the renderer changes the bytes. The expected values are what goquery's
/// `Html()` writes for the body of the same input.
@Suite struct HTMLRenderTests {
    private func rendered(_ document: String) throws -> String {
        let body = try HTMLFragmentTree(HTMLTokenizer("<body>" + document + "</body>")).build()
        return HTMLRender.innerHTML(of: body)
    }

    @Test func textAndAttributeValuesAreEscapedWithTheSixCharacters() throws {
        #expect(try rendered(#"<p title="a&quot;b'c&lt;">x &amp; y &lt; z &gt; "q" 'a'</p>"#)
            == #"<p title="a&#34;b&#39;c&lt;">x &amp; y &lt; z &gt; &#34;q&#34; &#39;a&#39;</p>"#)
    }

    @Test func aVoidElementIsClosedWithASlash() throws {
        #expect(try rendered("<p>a<br>b</p><hr>") == "<p>a<br/>b</p><hr/>")
    }

    @Test func theTextOfALiteralElementIsWrittenAsItIs() throws {
        #expect(try rendered("<p><iframe>a &amp; <b></iframe></p>") == "<p><iframe>a &amp; <b></iframe></p>")
    }

    @Test func aPreWhoseTextStartsWithANewlineGetsASecondOne() throws {
        // The parser drops the first newline of a `pre`, so the renderer writes one back in front of
        // a text that still starts with one.
        #expect(try rendered("<pre>\n\nx</pre>") == "<pre>\n\nx</pre>")
        #expect(try rendered("<pre>x\n</pre>") == "<pre>x\n</pre>")
    }
}
