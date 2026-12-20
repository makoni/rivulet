import Foundation
import Testing
@testable import RivuletCore

/// `Scraper.scrape` read directly — a stub server and the fetcher, no pipeline — on the whole strings
/// the reference answers: how the rules path writes each selected element (`goquery`'s `OuterHtml`,
/// which pretty-prints nothing), what readability answers for a page the rules do not cover, and what
/// either path answers when the reference's parser refuses the page.
///
/// What these tests can fail on, checked by patching each rule and reverting: the rules path writing
/// with `ReadabilityRender.outerHTML` rather than SwiftSoup's pretty-printing `outerHtml()`, the rules
/// path parsing with `ScraperDocument.parse` rather than `SwiftSoup.parse` (the `pre` case is what
/// pins that rule), the base URL the head gives readability, and the rule that an extraction the
/// parser refuses answers the page with an empty content, as `ScrapeWebsite` drops that error, rather
/// than throwing.
///
/// What these tests cannot fail on: the predefined table, because the stub listens on a port and the
/// reference's lookup key is the host with its port, so no table entry can match a stub URL — the
/// table itself is `ScraperRulesTests`. Nothing here sleeps or polls. Every expected value is the
/// reference's own output, read from `internal/reader/scraper/scraper.go` and
/// `internal/reader/readability/readability.go` at commit `c4d54f87`, not this implementation's.
@Suite struct RefreshScraperDirectTests {
    /// The page readability reads when the rules do not cover it: the base URL from the head, the
    /// blacklisted `div` removed, the article kept with its two scored paragraphs and its image.
    private let readabilityPage =
        "<html><head><base href=\"https://cdn.example.org/assets/\"><title>T</title></head><body>"
        + "<div class=\"sidebar\"><p>Sidebar links, many, many, many of them here.</p></div><article>"
        + "<p>The article body is long enough to be scored, with commas, and more text to pass the threshold.</p>"
        + "<img src=\"image.png\"><p>A second paragraph, also long enough to be read as content by the scoring pass.</p>"
        + "</article></body></html>"

    @Test func theRulesPathWritesEverySelectedElementAsGoqueryRendersThem() async throws {
        // The `pre` is what pins the parser: the reference drops the newline the start tag's line ends
        // with, and the renderer writes a second one in front of a `pre` whose first text starts with a
        // newline. `void` elements are closed with `/>`, and no rule here pretty-prints.
        let page = "<html><body><div class=\"post\"><p>a &amp; b<br>c</p><pre>\n\nx</pre></div>"
            + "<p>between</p><div class=\"post\"><img src=\"i.png\" alt=\"\" title=\"t\"></div></body></html>"
        try await withScrape(page, rules: "div.post") { scraped, url in
            #expect(scraped.content == "<div class=\"post\"><p>a &amp; b<br/>c</p><pre>\n\nx</pre></div>"
                + "<div class=\"post\"><img src=\"i.png\" alt=\"\" title=\"t\"/></div>",
                "\(scraped.content)")
            #expect(scraped.baseURL == url)
        }
    }

    @Test func theReadabilityPathAnswersTheReferenceOutputByteForByte() async throws {
        try await withScrape(readabilityPage, rules: "") { scraped, _ in
            #expect(scraped.baseURL == "https://cdn.example.org/assets/")
            #expect(scraped.content == "<div><div><p>The article body is long enough to be scored, "
                + "with commas, and more text to pass the threshold.</p><img src=\"image.png\"/>"
                + "<p>A second paragraph, also long enough to be read as content by the scoring pass.</p>"
                + "</div></div>", "\(scraped.content)")
        }
    }

    @Test func aPagePastTheOpenElementLimitAnswersThePageWithNothingFromBothPaths() async throws {
        // `html: open stack of elements exceeds 512 nodes` is the error the reference's parser answers
        // for this page, and `ScrapeWebsite` drops it: the base URL is the page and the content is
        // empty, which is what keeps the entry content the feed carried. The body limit is raised past
        // the page so the pin reaches the parse, not the fetcher's own failure.
        let page = "<html><body>" + String(repeating: "<div>", count: 511) + "x</body></html>"
        for rules in ["", "div"] {
            try await withScrape(page, rules: rules, maxBodySize: 4096) { scraped, url in
                #expect(scraped.content.isEmpty, "\(rules): \(scraped.content)")
                #expect(scraped.baseURL == url, "\(rules)")
            }
        }
    }

    // MARK: - Helpers

    /// Reads one page through one scrape, answering the page URL the fetcher reports as the page.
    private func withScrape(_ html: String, rules: String, maxBodySize: Int = 1024,
        _ check: ((baseURL: String, content: String), String) async throws -> Void) async throws {
        let options = FetchTestSupport.options(maxBodySize: maxBodySize)
        try await FetchTestSupport.withServer(behaviors: ["/page": StubFeedServer.Behavior(
            headers: ["Content-Type": "text/html"], body: Data(html.utf8))]) { server in
            try await FetchTestSupport.withFetcher(options: options) { fetcher in
                let page = server.url("/page").absoluteString
                try await check(try await Scraper(fetcher: fetcher, options: options)
                    .scrape(pageURL: page, rules: rules), page)
            }
        }
    }
}
