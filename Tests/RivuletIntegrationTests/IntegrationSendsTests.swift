// The tracked sends: what `IntegrationSends` does with the sends the dispatcher starts, read through the
// dispatcher's public methods with the webhook-enabled account and the stub server, as
// `IntegrationDispatcherTests` does.
//
// What these pins can fail on, each checked by patching the rule and reverting: that a start after
// `shutdown()` is dropped — a patch whose `start` ran whatever `closed` said answers an arrival here;
// that a send in flight is cut short by cancellation — a patch whose `shutdown()` awaited without
// cancelling returns only after the stub's three-second hold, past the two-second limit the pin reads;
// that `shutdown()` returns only after the running send finished — a patch that cancelled without
// awaiting reads the log while the send is still running, before its failure line is written; and that
// a cut-short send stops — a patch that let a push go on to its next branch writes Apprise's lines, and
// one that kept the save-entry loop going writes a failure line for each later event. Telegram's loop
// stops the same way but cannot be pinned here: its endpoint is the reference's constant, so its send
// cannot be held at the stub. The pins that wait for an arrival carry a `timeLimit`, because that wait
// has no bound of its own.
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

    @Test(.timeLimit(.minutes(1)))
    func aSendInFlightIsCutShortByShutdownAndItsFailureIsLogged() async throws {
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

    @Test(.timeLimit(.minutes(1)))
    func shutdownReturnsOnlyAfterTheRunningSendFinishedAndItsFailureIsAlreadyLogged() async throws {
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

    @Test(.timeLimit(.minutes(1)))
    func aCutShortPushRunsNoLaterBranch() async throws {
        // Webhook is the first branch and Apprise a later one. The webhook send is held, so `shutdown()`
        // cancels the push while it is in the first branch; a patch that let the push go on to the next
        // branch writes Apprise's lines, because the cancelled send fails at once and is logged.
        let held = Duration.seconds(3)
        try await withCase(behaviors: [
            Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8), delay: held),
            Self.apprisePath: StubFeedServer.Behavior(body: Data("ok".utf8)),
        ], apprise: true) { server, dispatcher, ids, log in
            await dispatcher.startPush(userID: ids.userID, feedID: ids.feedID, entryHashes: ["h1"])
            #expect(await server.waitForArrival(for: Self.hookPath), "the send reached the stub")

            await dispatcher.shutdown()

            #expect(!log.lines().contains { $0.message.description.contains("Apprise") },
                "the branch after the cut-short one did not run")
            #expect(server.received(for: Self.apprisePath).isEmpty)

            // The same trailing wait as the pins above.
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aCutShortSaveEntrySendStopsBeforeItsNextEvent() async throws {
        // Three events go to the held stub one after another. `shutdown()` cancels the send during the
        // first, so the first is logged as failed and the other two are neither sent nor logged; a patch
        // that kept looping writes a failure line for each of them.
        let held = Duration.seconds(3)
        try await withCase(behaviors: [Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8),
            delay: held)]) { server, dispatcher, ids, log in
            let url = server.url(Self.hookPath).absoluteString
            await dispatcher.startSaveEntries((1...3).map { event(id: $0, userID: ids.userID,
                feedID: ids.feedID, webhookURL: url) })
            #expect(await server.waitForArrival(for: Self.hookPath), "the first event reached the stub")

            await dispatcher.shutdown()

            let lines = log.lines().map { "\($0.level)|\($0.message)" }
            #expect(lines == ["debug|Sending entry to Webhook", "error|Unable to send entry to Webhook"],
                "the first event was sent and failed; the loop stopped before the second")

            // The same trailing wait as the pins above.
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    // MARK: - Helpers

    private static let apprisePath = "/apprise/notify"

    /// One save-entry event for the account the case seeded, sent to `webhookURL`.
    private func event(id: Int, userID: Int, feedID: Int, webhookURL: String) -> PreparedSaveEntry {
        PreparedSaveEntry(webhookURL: webhookURL, webhookSecret: "s3cret",
            entry: NotificationEntry(id: id, userID: userID, feedID: feedID, status: "unread",
                hash: "h\(id)", title: "T-\(id)", url: "https://example.com/\(id)", publishedAt: 0,
                createdAt: 0, changedAt: 0, content: "", author: "", starred: false, readingTime: 0,
                enclosures: []),
            feed: NotificationFeed(id: feedID, userID: userID, categoryID: 1, categoryTitle: "Tech",
                feedURL: "https://example.com/feed.xml", siteURL: "https://example.com", title: "F",
                checkedAt: 0))
    }

    /// Seeds the graph with a webhook-enabled account and one entry, and runs `body` with the dispatcher
    /// and the recorder its logger writes into.
    private func withCase(behaviors: [String: StubFeedServer.Behavior] = [
        Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
    ], apprise: Bool = false,
        _ body: (StubFeedServer, IntegrationDispatcher, IDs, RecordingLogHandler) async throws -> Void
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
                        if apprise {
                            settings.appriseEnabled = true
                            settings.appriseURL = server.url("/apprise").absoluteString
                            settings.appriseServicesURL = "service"
                        }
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
