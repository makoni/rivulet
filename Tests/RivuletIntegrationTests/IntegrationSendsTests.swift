// The tracked sends: what `IntegrationSends` does with the sends the dispatcher starts, read through the
// dispatcher's public methods with the webhook-enabled account and the stub server, as
// `IntegrationDispatcherTests` does.
//
// What these pins can fail on, each checked by patching the rule and reverting: that a start after
// `shutdown()` is dropped — a patch whose `start` ran whatever `closed` said answers an arrival here;
// that a send in flight is cut short by cancellation — a patch whose `shutdown()` awaited without
// cancelling returns only after the stub's three-second hold, past the two-second limit the pin reads;
// and that `shutdown()` returns only after the running send finished — a patch that cancelled without
// awaiting reads the log while the send is still running, before its failure line is written.
//
// The helper closes the client after the body, which is safe here because every send the pins start is
// finished before the body returns: the rule this suite pins is that no send outlives `shutdown()`, so
// no client is closed while a request of a dropped or cut-short send is still in flight. The cut-short
// pins rely on the fetcher cancelling the request when its task is cancelled, which
// `FetcherClientCacheTests` pins on its own; they still wait out the stub's hold before the helper
// returns, as the other fire-and-forget pins do, so the stub is not torn down under a held answer.
import Foundation
import Testing
@testable import RivuletCore

@Suite struct IntegrationSendsTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private static let hookPath = "/hook"

    private struct IDs {
        let userID: Int
        let feedID: Int
    }

    @Test func aStartAfterShutdownSendsNothing() async throws {
        try await withCase { server, dispatcher, ids, log in
            await dispatcher.shutdown()
            await dispatcher.startPush(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])

            // The expectation is an absence, so it reads through the bounded helper. A patch whose
            // `start` ignored `closed` answers an arrival here.
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0,
                "a send that would start after the shutdown is dropped")
            #expect(log.lines().isEmpty, "the dropped send never ran, so it logged nothing")
        }
    }

    @Test func aSendInFlightIsCutShortByShutdownAndItsFailureIsLogged() async throws {
        // The stub holds the webhook answer back for three seconds, so the pin can read whether
        // `shutdown()` returned by the cancellation or only at the end of the hold. A patch that awaited
        // without cancelling fails on the elapsed expectation.
        let held = Duration.seconds(3)
        try await withCase(behaviors: [Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8),
            delay: held)]) { server, dispatcher, ids, log in
            await dispatcher.startPush(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(await server.waitForArrival(for: Self.hookPath), "the send reached the stub")

            let started = ContinuousClock.now
            await dispatcher.shutdown()
            let elapsed = ContinuousClock.now - started

            #expect(elapsed < .seconds(2),
                "the send is cut short by the cancellation, not awaited through the hold")
            let failure = try #require(log.lines().first { $0.message
                == "Unable to send new entries to Webhook" })
            #expect(failure.level == .warning, "the cancelled send is logged like any failed send")

            // The stub is still holding its answer for the cancelled request, so the pin waits out the
            // hold before the helpers tear the stub down, as the other fire-and-forget pins do.
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    @Test func shutdownReturnsOnlyAfterTheRunningSendFinishedAndItsFailureIsAlreadyLogged() async throws {
        // The failure line is written by the send itself, so reading the log with no extra wait straight
        // after `shutdown()` returns is what pins that it awaited the running send: a patch that cancelled
        // without awaiting reads a log that does not have the line yet, because the cancelled send writes
        // it later.
        let held = Duration.seconds(3)
        try await withCase(behaviors: [Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8),
            delay: held)]) { server, dispatcher, ids, log in
            await dispatcher.startPush(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(await server.waitForArrival(for: Self.hookPath), "the send reached the stub")

            await dispatcher.shutdown()

            let failure = try #require(log.lines().first { $0.message
                == "Unable to send new entries to Webhook" })
            #expect(failure.level == .warning, "the cancelled send is logged like any failed send")

            // The same trailing wait as the pin above.
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    // MARK: - Helpers

    /// Seeds the graph with a webhook-enabled account and one entry, and runs `body` with the dispatcher
    /// and the recorder its logger writes into.
    private func withCase(behaviors: [String: StubFeedServer.Behavior] = [
        Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
    ], _ body: (StubFeedServer, IntegrationDispatcher, IDs, RecordingLogHandler) async throws -> Void
    ) async throws {
        try await withMigratedStorage { _, storage in
            try await FetchTestSupport.withServer(behaviors: behaviors) { server in
                try await IntegrationTestSupport.withClient { client in
                    let ids = try await storage.withConnection { connection in
                        let userID = try await seedUser(connection)
                        let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
                        let feedID = try await seedFeed(connection, userID: userID, categoryID: categoryID,
                            url: "https://example.com/feed.xml")

                        var settings = IntegrationSettings.defaults
                        settings.webhookEnabled = true
                        settings.webhookURL = server.url(Self.hookPath).absoluteString
                        settings.webhookSecret = "s3cret"
                        try await IntegrationRepository(connection).save(settings, userID: userID)

                        try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h1",
                            title: "T-h1", url: "https://example.com/h1")
                        return IDs(userID: userID, feedID: feedID)
                    }

                    let recorder = RecordingLogHandler()
                    let dispatcher = IntegrationDispatcher(storage: storage, client: client,
                        logger: recorder.logger())
                    try await body(server, dispatcher, ids, recorder)
                }
            }
        }
    }
}
