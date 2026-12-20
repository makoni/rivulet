// The refresh trigger: what `RefreshPipeline` does with the dispatcher after one refresh.
//
// What these pins can fail on, each checked by patching the rule and reverting: that the trigger runs at
// all — a patch that dropped the call leaves nothing at the stub; that it passes only the hashes this
// refresh inserted, which a patch that also passed the hashes it updated fails on on the pin whose refresh
// inserted nothing; that it passes them in the order the refresh reported them, which a patch that sorted
// them fails on; and that the caller does not wait for the send, which a patch that awaited the dispatcher
// inside `refresh` fails on because the stub holds that answer back for three seconds while the pin reads
// when `refresh` came back.
//
// What these pins cannot show: that nothing is sent when the pipeline has no dispatcher — every patch that
// kept the rule would send nothing, so the guard is stated in the code rather than pinned; that the trigger
// runs after the transaction committed, since the pin reads the request and not the commit; that the
// settings read happens inside the dispatcher rather than in the pipeline, which the pin reads only through
// the request the flag allows; and that the send reads the hashes in the order it was given them rather
// than in the order the rows came out, which this fixture cannot separate — that rule is pinned by
// `EntryRepositoryHashesTests` and `IntegrationDispatcherTests`.
import Foundation
import Logging
import Testing
@testable import RivuletCore

@Suite struct RefreshNotificationTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private let hookPath = "/hook"
    private let feedPath = "/feed"
    private let clock = FixedClock(now: 1_700_000_000)
    private let policy = NextCheckPolicy()

    @Test func refreshSendsTheHashesItReportedAndTheCallerDoesNotWaitForTheSend() async throws {
        // The stub holds the webhook answer back for three seconds (`held`), so the pin can read whether
        // `refresh` came back before the send finished. A patch that awaited the send inside `refresh`
        // fails here because it returns after the stub releases the response.
        let held = Duration.seconds(3)
        try await withCase(behaviors: [
            feedPath: StubFeedServer.Behavior(body: Data(rss([("c1", "https://example.com/1"),
                ("c2", "https://example.com/2")]).utf8)),
            hookPath: StubFeedServer.Behavior(body: Data("ok".utf8), delay: held),
        ]) { server, pipeline, userID, feedID in
            let outcome = try await pipeline.refresh(userID: userID, feedID: feedID)
            let returnedAt = ContinuousClock.now

            #expect(outcome.newEntryHashes.count == 2, "both rows were inserted")

            let bodies = await receivedBodies(from: server, path: hookPath, expecting: 1)
            try #require(bodies.count == 1, "the trigger ran for the refresh that inserted rows")
            let request = try #require(server.received(for: hookPath).first)
            #expect(returnedAt < request.arrivedAt + held, "the caller must return before the webhook replies")
            #expect(bodies[0].contains("\"event_type\":\"new_entries\""))
            for hash in outcome.newEntryHashes {
                #expect(bodies[0].contains("\"hash\":\"\(hash)\""), "the hashes the refresh reported")
            }

            // The send is still in flight when `refresh` came back, so the pin lets it finish before the
            // helper shuts the client down: a client closed while a request is in flight trips
            // AsyncHTTPClient's deinit assertion instead of reporting the pin.
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    @Test func aRefreshThatUpdatedRowsRatherThanInsertedAnySendsNothing() async throws {
        // The rows are put in by the pin's own first refresh, so the forced second refresh reports the
        // rows as updated: the reference's caller (`len(newEntries) > 0`) never reaches the dispatcher.
        // A patch that passed the updated hashes as well answers an arrival here.
        try await withCase(behaviors: [
            feedPath: StubFeedServer.Behavior(body: Data(rss([("c1", "https://example.com/1")]).utf8)),
            hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server, pipeline, userID, feedID in
            _ = try await pipeline.refresh(userID: userID, feedID: feedID)
            // The positive half reads through the body helper, which answers as soon as the send arrives:
            // the send is fire-and-forget, so a fixed window here would be a race rather than a rule.
            #expect(await receivedBodies(from: server, path: hookPath, expecting: 1).count == 1,
                "the first refresh inserted a row")

            let forced = try await pipeline.refresh(userID: userID, feedID: feedID, forceRefresh: true)
            #expect(forced.newEntryHashes.isEmpty)
            #expect(forced.updatedEntryHashes.count == 1, "the row is known, so the forced path updates it")

            #expect(await arrivalCount(from: server, path: hookPath) == 1,
                "the send list is the hashes this refresh inserted, not the ones it updated")
        }
    }

    @Test func theHashesReachTheBodyInTheOrderTheRefreshReportedThem() async throws {
        // Here the order the refresh reported is the reverse of the order the document declared, and the
        // expectation below shows it is not the sorted order either, so this pin rules those two out. It
        // cannot rule out a read ordered by the rows, because the rows were inserted in the order the
        // refresh reported them: such a patch answers the same order here. The ordering rule of that read
        // is pinned by `EntryRepositoryHashesTests` and by
        // `IntegrationDispatcherTests.theEntriesReachTheBodyInTheOrderOfTheHashes`.
        try await withCase(behaviors: [
            feedPath: StubFeedServer.Behavior(body: Data(rss([("c-a", "https://example.com/a"),
                ("c-b", "https://example.com/b")]).utf8)),
            hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server, pipeline, userID, feedID in
            let outcome = try await pipeline.refresh(userID: userID, feedID: feedID)
            #expect(outcome.newEntryHashes.count == 2)

            let bodies = await receivedBodies(from: server, path: hookPath, expecting: 1)
            #expect(bodies.count == 1)
            let body = bodies[0]
            let order = outcome.newEntryHashes
            let first = try #require(body.range(of: "\"hash\":\"\(order[0])\""))
            let second = try #require(body.range(of: "\"hash\":\"\(order[1])\""))
            #expect(first.lowerBound < second.lowerBound,
                "the order the refresh reported, which is neither the sorted order nor the document order")
            #expect(order[0] != order.sorted()[0],
                "the two orders are different here, which is what makes the pin read one of them")
        }
    }

    // MARK: - Helpers

    /// One RSS document, with the entries as the pins name them.
    private func rss(_ entries: [(content: String, url: String)]) -> String {
        let items = entries.map { entry in
            "<item><title>T-\(entry.content)</title><link>\(entry.url)</link>"
                + "<description>\(entry.content)</description></item>"
        }.joined()
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <rss version="2.0"><channel><title>F</title><link>https://example.com</link>
            \(items)</channel></rss>
            """
    }

    private func withCase(behaviors: [String: StubFeedServer.Behavior],
        _ body: (StubFeedServer, RefreshPipeline, Int, Int) async throws -> Void) async throws {
        let options = FetchTestSupport.options()
        try await withMigratedStorage { _, storage in
            try await FetchTestSupport.withServer(behaviors: behaviors) { server in
                try await FetchTestSupport.withFetcher(options: options) { fetcher in
                    try await IntegrationTestSupport.withClient { client in
                        let ids = try await storage.withConnection { connection in
                            let userID = try await seedUser(connection)
                            let categoryID = try await seedCategory(connection, userID: userID,
                                title: "Tech")
                            let feedID = try await seedFeed(connection, userID: userID,
                                categoryID: categoryID, url: server.url(feedPath).absoluteString)

                            var settings = IntegrationSettings.defaults
                            settings.webhookEnabled = true
                            settings.webhookURL = server.url(hookPath).absoluteString
                            settings.webhookSecret = "s3cret"
                            try await IntegrationRepository(connection).save(settings, userID: userID)

                            return (userID, feedID)
                        }

                        let pipeline = RefreshPipeline(storage: storage, fetcher: fetcher,
                            options: options, nextCheck: policy, clock: clock,
                            dispatcher: IntegrationDispatcher(storage: storage, client: client,
                                logger: Logger(label: "rivulet.test")))
                        try await body(server, pipeline, ids.0, ids.1)
                    }
                }
            }
        }
    }
}
