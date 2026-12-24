import Foundation
import Testing
@testable import RivuletCore

/// Refresh the same subscription through HTTP and SQLite across a failure and a retry.
@Suite struct RefreshRecoveryTests {
    private let now = 1_700_000_000
    private let modified = "Fri, 16 Oct 2026 09:00:00 GMT"

    private func response(_ title: String, etag: String) -> StubFeedServer.Behavior {
        let body = """
            <rss><channel><ttl>90</ttl><item><guid isPermaLink="false">same</guid>
            <title>\(title)</title><link>https://example.org/post</link></item></channel></rss>
            """
        return .init(headers: ["ETag": etag, "Last-Modified": modified], body: Data(body.utf8))
    }

    @Test(arguments: ["rss", "atom", "rdf", "json", "type", "oversized", "nested"])
    func failedDocumentPreservesStateAndSchedulesRetry(format: String) async throws {
        let broken: String
        switch format {
        case "rss": broken = "<rss><channel><item><title>Partial</title></item><item>"
        case "atom": broken = "<feed><entry><id>partial</id></entry><entry>"
        case "rdf": broken = "<rdf:RDF xmlns:rdf='http://www.w3.org/1999/02/22-rdf-syntax-ns#'><item>"
        case "json": broken = #"{"items":[{"id":"partial"},"#
        case "type": broken = #"{"items":[{"id":"partial"},{"id":9}]}"#
        case "oversized": broken = "<rss>" + String(repeating: "x", count: 1024) + "</rss>"
        default: broken = "<rss>" + String(repeating: "<x>", count: 128)
            + String(repeating: "</x>", count: 128) + "</rss>"
        }
        try await withPipeline { server, storage, user, feed, pipeline in
            let first = try await pipeline.refresh(userID: user, feedID: feed)
            #expect(first.nextCheckAt == now + 5400)
            let hash = try #require(first.newEntryHashes.first)
            let id = try await storage.withTransaction { connection in
                let entries = EntryRepository(connection)
                let ids = try await entries.listIDs(EntryQuery(userID: user))
                let id = try #require(ids.first)
                try await entries.setStatus(userID: user, entryIDs: [id], status: .read)
                try await entries.setStarred(userID: user, entryIDs: [id], starred: true)
                return id
            }

            server.setBehavior("/feed", .init(headers: ["ETag": "bad", "Cache-Control": "max-age=7200"],
                body: Data(broken.utf8)))
            do {
                _ = try await pipeline.refresh(userID: user, feedID: feed)
                Issue.record("Expected the invalid document to fail")
            } catch {
                if format == "oversized" {
                    #expect(error as? FetchError == .bodyTooLarge(1024))
                } else if format == "json" || format == "type" {
                    #expect(error is JSONError)
                } else {
                    #expect(error is XMLError)
                }
            }
            try await storage.withConnection { connection in
                let stored = try #require(await FeedRepository(connection).fetch(userID: user, id: feed))
                #expect(stored.parsingErrorCount == 1)
                #expect(!stored.parsingErrorMessage.isEmpty)
                #expect(stored.refreshRevision == 2)
                #expect(stored.nextCheckAt == now + 3600)
                #expect(stored.etag == "initial")
                #expect(stored.lastModified == modified)
                #expect(try await entryCount(connection) == 1)
                #expect(try await searchCount(connection, term: "Original") == 1)
            }

            server.setBehavior("/feed", response("Revised", etag: "updated"))
            let previousRequests = server.received(for: "/feed").count
            let retry = try await pipeline.refresh(userID: user, feedID: feed)
            #expect(retry.newEntryHashes.isEmpty)
            #expect(retry.updatedEntryHashes == [hash])
            // Icon discovery can issue another request to the same path after the refresh.
            let sent = try #require(server.received(for: "/feed").dropFirst(previousRequests).first)
            #expect(sent.headers["If-None-Match"] == "initial")
            #expect(sent.headers["If-Modified-Since"] == modified)
            let recovered = try await storage.withConnection { connection in
                try await FeedRepository(connection).fetch(userID: user, id: feed)
            }
            #expect(recovered?.parsingErrorCount == 0)
            #expect(recovered?.parsingErrorMessage == "")
            #expect(recovered?.etag == "updated")
            server.setBehavior("/feed", .init(status: 304))
            let unchanged = try await pipeline.refresh(userID: user, feedID: feed)
            #expect(unchanged.conditionalHit)
            try await storage.withConnection { connection in
                let stored = try #require(await FeedRepository(connection).fetch(userID: user, id: feed))
                #expect(stored.parsingErrorCount == 0)
                #expect(stored.etag == "updated")
                #expect(try await entryCount(connection) == 1)
                let entry = try #require(await EntryRepository(connection).fetch(id: id))
                #expect(entry.starred && entry.status == .read)
                #expect(entry.title == "Revised")
                #expect(try await searchCount(connection, term: "Original") == 0)
                #expect(try await searchCount(connection, term: "Revised") == 1)
            }
        }
    }

    /// A transport failure and a rate limit are two separate failed checks. The next
    /// conditional hit must repair the stored error state without replacing the entry.
    @Test func aConditionalHitRecoversAfterAnInterruptedDownloadAndARateLimit() async throws {
        try await withPipeline { server, storage, user, feed, pipeline in
            _ = try await pipeline.refresh(userID: user, feedID: feed)
            var interrupted = response("Incomplete", etag: "partial")
            interrupted.truncateBody = true
            server.setBehavior("/feed", interrupted)
            do {
                _ = try await pipeline.refresh(userID: user, feedID: feed)
                Issue.record("A short HTTP body was accepted as a complete document")
            } catch FetchError.network {}

            server.setBehavior("/feed", .init(status: 429, headers: ["Retry-After": "7200", "ETag": "busy"]))
            await #expect(throws: FetchError.status(429)) {
                try await pipeline.refresh(userID: user, feedID: feed)
            }
            try await storage.withConnection { connection in
                let stored = try #require(await FeedRepository(connection).fetch(userID: user, id: feed))
                #expect(stored.parsingErrorCount == 2)
                #expect(!stored.parsingErrorMessage.isEmpty)
                #expect(stored.nextCheckAt == now + 7200)
                #expect(stored.refreshRevision == 3)
            }

            server.setBehavior("/feed", .init(status: 304))
            let result = try await pipeline.refresh(userID: user, feedID: feed)
            #expect(result.conditionalHit)
            #expect(result.newEntryHashes.isEmpty && result.updatedEntryHashes.isEmpty)
            let sent = try #require(server.received(for: "/feed").last)
            #expect(sent.headers["If-None-Match"] == "initial")
            #expect(sent.headers["If-Modified-Since"] == modified)
            try await storage.withConnection { connection in
                let stored = try #require(await FeedRepository(connection).fetch(userID: user, id: feed))
                #expect(stored.parsingErrorCount == 0)
                #expect(stored.parsingErrorMessage.isEmpty)
                #expect(stored.nextCheckAt == now + 3600)
                #expect(stored.refreshRevision == 4)
                #expect(try await entryCount(connection) == 1)
                #expect(try await searchCount(connection, term: "Original") == 1)
                #expect(try await searchCount(connection, term: "Incomplete") == 0)
            }
        }
    }

    private func withPipeline(
        _ body: (StubFeedServer, SQLiteStorage, Int, Int, RefreshPipeline) async throws -> Void
    ) async throws {
        let options = FetchTestSupport.options(maxBodySize: 1024)
        try await withMigratedStorage { _, storage in
            let initial = response("Original", etag: "initial")
            try await FetchTestSupport.withServer(behaviors: ["/feed": initial]) { server in
                try await FetchTestSupport.withFetcher(options: options) { fetcher in
                    let seed = try await storage.withConnection { connection in
                        try await seedFeed(connection, feedURL: server.url("/feed").absoluteString)
                    }
                    let pipeline = RefreshPipeline(storage: storage, fetcher: fetcher,
                        options: options, nextCheck: NextCheckPolicy(), clock: FixedClock(now: now))
                    try await body(server, storage, seed.userID, seed.feedID, pipeline)
                }
            }
        }
    }

    @Test func invalidOPMLCannotCommitAnEarlierOutline() async throws {
        try await withMigratedStorage { _, storage in
            let owner = try await storage.withConnection { connection in
                try await seedFeed(connection)
            }
            let handler = OPMLHandler(storage)
            let prefix = "<opml><body><outline text='First' xmlUrl='https://example.org/first'/>"
            for suffix in ["<outline", String(repeating: "<outline>", count: 127)
                + String(repeating: "</outline>", count: 127) + "</body></opml>"] {
                do {
                    try await handler.importFeeds(userID: owner.userID, data: Data((prefix + suffix).utf8))
                    Issue.record("Expected an invalid OPML document")
                } catch OPMLError.documentNotReadable {
                    // A malformed document fails before any per-subscription writes.
                }
                let feeds = try await storage.withConnection { try await count("feeds", on: $0) }
                #expect(feeds == 1)
            }
        }
    }

    @Test func discoveryRejectsAnOversizedPageBeforeProcessingItsLinks() async throws {
        let options = FetchTestSupport.options(maxBodySize: 128)
        let page = "<link rel='alternate' type='application/rss+xml' href='/rss'>" + String(repeating: " ", count: 128)
        try await FetchTestSupport.withServer(behaviors: ["/": .init(body: Data(page.utf8), chunked: true)]) { server in
            try await FetchTestSupport.withFetcher(options: options) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: options)
                await #expect(throws: FetchError.bodyTooLarge(128)) {
                    try await finder.findFeedURLs(from: server.url("/").absoluteString)
                }
                #expect(server.received(for: "/atom.xml").isEmpty)
            }
        }
    }
}
