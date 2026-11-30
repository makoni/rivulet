import Fluent
import Foundation
import SQLKit
import Testing
@testable import RivuletCore

/// The scraper on the refresh path: the crawler flag, the selectors the feed row carries, and the
/// entry-update gate the flag decides. Every expected value is the reference's behavior, read from
/// `internal/reader/processor/processor.go`, `internal/reader/scraper/scraper.go` and
/// `internal/reader/handler/handler.go` at commit `c4d54f87`, not this implementation's.
///
/// What these tests can fail on, checked by patching each rule and reverting: the crawler gate on the
/// scrape and its new-entry-or-forced half, the user agent the scrape request carries, the content-type rule, the same-site rule, the
/// selectors applied to the document, the head's `<base href>` as the sanitizer base and the rule that
/// keeps only an absolute one, a selector that cannot be read selecting nothing, the scrape failure
/// that leaves the feed's content in place, and the entry-update gate.
///
/// What they cannot fail on: the predefined table on this path, because the stub listens on a port and
/// the reference's lookup key is the host with its port, so no table entry can match a stub URL — the
/// table itself is `ScraperRulesTests`; `ignore_entry_updates`, the half of the gate this schema does
/// not have; and the readability half of the scraper, which the port does not have, so the pins that
/// show a page the rules do not apply to read the deviation recorded in `docs/parity.md`. Nothing here
/// sleeps or polls.
@Suite struct RefreshScraperTests {
    private let now = 1_700_000_000

    /// The loopback address the fetcher pins for a name it is asked to resolve, for the case that
    /// reaches the same server through another host name.
    private let loopback = NetworkAddress.parse("127.0.0.1")!

    @Test func aCrawlerFeedStoresTheContentItsScraperRulesSelect() async throws {
        try await withCase { server in [
            "/feed": answer(rss([("<p>Feed content</p>", server.url("/article").absoluteString)])),
            "/article": html("<div class=\"nav\">menu</div><div class=\"post\"><p>Full text</p></div>"),
        ]} _: { _, storage, userID, feedID, pipeline in
            try await setScraperSettings(storage, feedID: feedID, crawler: true, rules: "div.post")
            _ = try await pipeline.refresh(userID: userID, feedID: feedID)

            // The entry content the scraper selects replaces the feed's own content, and the part of
            // the page the rules do not name is not stored.
            let row = try #require(await storedRows(storage, feedID: feedID).first)
            #expect(row.content.contains("Full text"))
            #expect(!row.content.contains("menu"))
        }
    }

    @Test func aFeedWithoutTheCrawlerFlagKeepsTheFeedsOwnContentAndRequestsNothing() async throws {
        try await withCase { server in [
            "/feed": answer(rss([("<p>Feed content</p>", server.url("/article").absoluteString)])),
            "/article": html("<div class=\"post\"><p>Full text</p></div>"),
        ]} _: { server, storage, userID, feedID, pipeline in
            // The flag is the gate on the scrape itself: a feed that does not ask for scraping is
            // stored with the content the document carried, and nothing is fetched for the entry.
            try await setScraperSettings(storage, feedID: feedID, crawler: false, rules: "div.post")
            _ = try await pipeline.refresh(userID: userID, feedID: feedID)

            #expect(server.received(for: "/article").isEmpty)
            let row = try #require(await storedRows(storage, feedID: feedID).first)
            #expect(row.content.contains("Feed content"))
            #expect(!row.content.contains("Full text"))
        }
    }

    @Test func theScrapeRequestCarriesTheUserAgentTheFeedRowCarries() async throws {
        try await withCase { server in [
            "/feed": answer(rss([("<p>Feed content</p>", server.url("/article").absoluteString)])),
            "/article": html("<div class=\"post\"><p>Full text</p></div>"),
        ]} _: { server, storage, userID, feedID, pipeline in
            // The reference's processor builds the scrape request with `WithUserAgent(feed.UserAgent,
            // ...)`, so the page is asked for as the feed is.
            try await setScraperSettings(storage, feedID: feedID, crawler: true, rules: "div.post",
                userAgent: "rivulet-scrape-pin")
            _ = try await pipeline.refresh(userID: userID, feedID: feedID)

            let sent = try #require(server.received(for: "/article").first)
            #expect(sent.headers["User-Agent"] == "rivulet-scrape-pin")
        }
    }

    @Test func aScrapeAnsweringANonHTMLContentTypeKeepsTheFeedContent() async throws {
        try await withCase { server in [
            "/feed": answer(rss([("<p>Feed content</p>", server.url("/article").absoluteString)])),
            "/article": StubFeedServer.Behavior(
                headers: ["Content-Type": "text/plain"],
                body: Data("<div class=\"post\"><p>Full text</p></div>".utf8)
            ),
        ]} _: { server, storage, userID, feedID, pipeline in
            // The content-type rule is checked before the document is read, and the failure it reports
            // is not an entry failure: the pipeline keeps the content the feed carried.
            try await setScraperSettings(storage, feedID: feedID, crawler: true, rules: "div.post")
            _ = try await pipeline.refresh(userID: userID, feedID: feedID)

            #expect(server.received(for: "/article").count == 1)
            let row = try #require(await storedRows(storage, feedID: feedID).first)
            #expect(row.content.contains("Feed content"))
            #expect(!row.content.contains("Full text"))
        }
    }

    @Test func aRedirectToAnotherHostDoesNotApplyTheRulesAndKeepsTheFeedContent() async throws {
        // Readability is not ported, so a page the rules do not apply to is answered with nothing,
        // which the pipeline reads as "keep the feed's content". The redirect names the same server
        // through another host name: `localhost` against the `127.0.0.1` the entry link carries, which
        // is not the same site.
        try await withCase(resolver: SeededResolver(answers: ["localhost": [loopback]])) { server in [
            "/feed": answer(rss([("<p>Feed content</p>", server.url("/article").absoluteString)])),
            "/article": StubFeedServer.Behavior(status: 302, headers: [
                "Location": "http://localhost:\(server.port)/page",
            ]),
            "/page": html("<div class=\"post\"><p>Full text</p></div>"),
        ]} _: { server, storage, userID, feedID, pipeline in
            try await setScraperSettings(storage, feedID: feedID, crawler: true, rules: "div.post")
            _ = try await pipeline.refresh(userID: userID, feedID: feedID)

            // The page is fetched — the entry is new and the flag is on — but its content is not
            // selected with the rules, so what is stored is the feed's own content.
            #expect(server.received(for: "/page").count == 1)
            let row = try #require(await storedRows(storage, feedID: feedID).first)
            #expect(row.content.contains("Feed content"))
            #expect(!row.content.contains("Full text"))
        }
    }

    @Test func anAbsoluteBaseHrefIsTheBaseTheSelectedContentIsResolvedAgainst() async throws {
        // `findContentUsingCustomRules` keeps the head's `<base href>` only when it is absolute, and
        // the processor sanitizes against it; otherwise the base is the page URL.
        let cases: [(base: String, expected: (StubFeedServer) -> String)] = [
            ("https://cdn.example.org/assets/", { _ in "https://cdn.example.org/assets/image.png" }),
            ("/relative/", { server in server.url("/image.png").absoluteString }),
        ]
        for (base, expected) in cases {
            try await withCase { server in [
                "/feed": answer(rss([("<p>Feed content</p>", server.url("/article").absoluteString)])),
                "/article": html("<html><head><base href=\"\(base)\"></head><body>"
                    + "<div class=\"post\"><img src=\"image.png\"></div></body></html>"),
            ]} _: { server, storage, userID, feedID, pipeline in
                try await setScraperSettings(storage, feedID: feedID, crawler: true, rules: "div.post")
                _ = try await pipeline.refresh(userID: userID, feedID: feedID)

                let row = try #require(await storedRows(storage, feedID: feedID).first)
                #expect(row.content.contains("src=\"\(expected(server))\""), "\(base): \(row.content)")
            }
        }
    }

    @Test func aSelectorThatCannotBeReadSelectsNothing() async throws {
        // goquery's `Find` answers an empty selection for a selector it cannot compile, so the scrape
        // succeeds with no content rather than failing.
        let options = FetchTestSupport.options()
        try await FetchTestSupport.withServer(behaviors: [
            "/page": html("<div class=\"post\"><p>Full text</p></div>"),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: options) { fetcher in
                let page = server.url("/page").absoluteString
                let scraped = try await Scraper(fetcher: fetcher, options: options)
                    .scrape(pageURL: page, rules: "div[")
                #expect(scraped.content.isEmpty)
                #expect(scraped.baseURL == page)
            }
        }
    }

    @Test func aForcedRefreshScrapesAKnownEntryAgainAndUpdatesIt() async throws {
        // The scrape gate is `entryIsNew || forceRefresh`, and the forced path opens the entry-update
        // gate too, so a known entry of a crawler feed is scraped again and its row refreshed. The
        // second document is the same entry with other content, so only a scrape can put the page
        // text back.
        try await withCase { server in [
            "/feed": answer(rss([("<p>First content</p>",
                server.url("/article").absoluteString)]), headers: [:]),
            "/changed": answer(rss([("<p>Changed content</p>",
                server.url("/article").absoluteString)]), headers: [:]),
            "/article": html("<div class=\"post\"><p>Full text</p></div>"),
        ]} _: { server, storage, userID, feedID, pipeline in
            try await setScraperSettings(storage, feedID: feedID, crawler: true, rules: "div.post")
            _ = try await pipeline.refresh(userID: userID, feedID: feedID)
            let stored = try #require(await storedRows(storage, feedID: feedID).first)

            try await pointFeedAt(storage, feedID: feedID, url: server.url("/changed").absoluteString)
            let forced = try await pipeline.refresh(userID: userID, feedID: feedID, forceRefresh: true)

            #expect(server.received(for: "/article").count == 2)
            #expect(forced.updatedEntryHashes == [stored.hash])
            let after = try #require(await storedRows(storage, feedID: feedID).first)
            #expect(after.content.contains("Full text"))
            #expect(!after.content.contains("Changed content"))
        }
    }

    @Test func theEntryUpdateGateIsClosedForACrawlerFeedAndOpenForAFeedWithoutIt() async throws {
        // The behavior table answers one path with one body, so the changed content of the second
        // refresh comes from a second path the feed row is moved to between the refreshes. Both
        // documents declare the same entry, and neither answer carries validators, so the modified
        // branch runs on the second refresh too.
        for crawler in [true, false] {
            try await withCase { server in [
                "/feed": answer(rss([("<p>First content</p>",
                    server.url("/article").absoluteString)]), headers: [:]),
                "/changed": answer(rss([("<p>Changed content</p>",
                    server.url("/article").absoluteString)]), headers: [:]),
                "/article": html("<div class=\"post\"><p>Full text</p></div>"),
            ]} _: { server, storage, userID, feedID, pipeline in
                try await setScraperSettings(storage, feedID: feedID, crawler: crawler,
                    rules: "div.post")

                _ = try await pipeline.refresh(userID: userID, feedID: feedID)
                let stored = try #require(await storedRows(storage, feedID: feedID).first)
                // A crawler feed takes the page content for a new entry; without the flag it keeps the
                // document's own content.
                #expect(stored.content.contains(crawler ? "Full text" : "First content"), "\(crawler)")

                try await pointFeedAt(storage, feedID: feedID,
                    url: server.url("/changed").absoluteString)
                let second = try await pipeline.refresh(userID: userID, feedID: feedID)
                let after = try #require(await storedRows(storage, feedID: feedID).first)

                if crawler {
                    // The entry is known, so the scraper is not run and the gate leaves the row alone.
                    #expect(second.updatedEntryHashes.isEmpty, "\(crawler)")
                    #expect(after.content.contains("Full text"), "\(crawler)")
                    #expect(!after.content.contains("Changed content"), "\(crawler)")
                } else {
                    #expect(second.updatedEntryHashes == [stored.hash], "\(crawler)")
                    #expect(after.content.contains("Changed content"), "\(crawler)")
                }
            }
        }
    }

    // MARK: - Helpers

    /// One case: the behaviors are read after the server starts, because the document's item link
    /// names the port the server was given; the feed row points at `/feed`. The server and the
    /// database are started for this test only, and no connection is held across `refresh`, which
    /// opens its own write transaction.
    private func withCase(
        resolver: any AddressResolver = SystemAddressResolver(),
        _ behaviors: (StubFeedServer) -> [String: StubFeedServer.Behavior],
        _ body: (StubFeedServer, SQLiteStorage, Int, Int, RefreshPipeline) async throws -> Void
    ) async throws {
        let options = FetchTestSupport.options()
        try await withMigratedStorage { _, storage in
            try await FetchTestSupport.withServer(behaviors: [:]) { server in
                for (path, behavior) in behaviors(server) {
                    server.setBehavior(path, behavior)
                }
                try await FetchTestSupport.withFetcher(options: options, resolver: resolver) { fetcher in
                    let (userID, _, feedID) = try await storage.withConnection { connection in
                        try await seedFeed(connection, feedURL: server.url("/feed").absoluteString)
                    }
                    let pipeline = RefreshPipeline(storage: storage, fetcher: fetcher,
                        options: options, nextCheck: NextCheckPolicy(), clock: FixedClock(now: now))
                    try await body(server, storage, userID, feedID, pipeline)
                }
            }
        }
    }

    /// One HTML page the stub answers with.
    private func html(_ body: String) -> StubFeedServer.Behavior {
        StubFeedServer.Behavior(headers: ["Content-Type": "text/html"], body: Data(body.utf8))
    }

    /// One feed document the stub answers with.
    private func answer(_ body: String, headers: [String: String] = ["ETag": "\"stub-etag\""])
        -> StubFeedServer.Behavior {
        StubFeedServer.Behavior(headers: headers, body: Data(body.utf8))
    }

    /// One RSS document with the entries as the test names them; the entry text is written as escaped
    /// text, which is what the reference's reader reports as content.
    private func rss(_ entries: [(content: String, url: String)]) -> String {
        var document = "<rss version=\"2.0\"><channel><title>Parsed Title</title>"
            + "<link>https://example.org/</link>"
        for entry in entries {
            let text = entry.content.replacing("<", with: "&lt;").replacing(">", with: "&gt;")
            document += "<item><title>Entry</title><link>\(entry.url)</link>"
                + "<description>\(text)</description></item>"
        }
        return document + "</channel></rss>"
    }

    /// The scraper settings as the pin names them; `seedFeed` has no parameter for these columns.
    private func setScraperSettings(_ storage: SQLiteStorage, feedID: Int, crawler: Bool,
        rules: String, userAgent: String = "") async throws {
        try await storage.withConnection { connection in
            let feed = try #require(await FeedRepository(connection).fetch(id: feedID))
            feed.crawler = crawler
            feed.scraperRules = rules
            feed.userAgent = userAgent
            try await feed.update(on: connection)
        }
    }

    /// Moves the feed row to another URL, so a second refresh reads a document that differs from the
    /// first one.
    private func pointFeedAt(_ storage: SQLiteStorage, feedID: Int, url: String) async throws {
        try await storage.withConnection { connection in
            let feed = try #require(await FeedRepository(connection).fetch(id: feedID))
            feed.url = url
            try await feed.update(on: connection)
        }
    }

    private struct StoredRow {
        let hash: String
        let content: String
    }

    private func storedRows(_ storage: SQLiteStorage, feedID: Int) async throws -> [StoredRow] {
        try await storage.withConnection { connection in
            let rows = try await RawSQL.sql(on: connection).raw("""
                SELECT hash, content FROM entries WHERE feed_id = \(bind: feedID) ORDER BY id
                """).all()
            return try rows.map { row in
                StoredRow(hash: try row.decode(column: "hash", as: String.self),
                    content: try row.decode(column: "content", as: String.self))
            }
        }
    }
}
