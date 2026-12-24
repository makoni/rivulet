// `IntegrationDispatcher.prepareSaveEntries` and `sendSaveEntries` against the stub server: the flag
// rule, the per-feed webhook url, the order the caller read the rows in, the state the document
// carries, the headers, and the failure isolation.
//
// What these pins can fail on, each checked by patching the rule and reverting: the flag rule — one
// event per row when the webhook flag is on, and nothing prepared, sent or logged when it is off; the
// url rule, which a patch that always read the account's setting fails on and whose empty case a patch
// that always read the feed's row fails on; the order, which a patch that sorted the events by the
// storage's own order fails on — the fixture seeds the hashes so the storage order and the list the
// caller passes differ; the state, which a conversion that read the row after the caller's own write
// fails on — the pin stars the row between the two halves and expects the document to say `false`; the
// enclosures, which a conversion that read them for one row or for none fails on, and the flag that says
// whether they are read at all, which a conversion that read them whatever the caller asked for fails on and
// which a conversion that never read them fails on; the headers and the
// signature, which an uppercase hex or a signature computed from the settings instead of the body fails
// on; and the failure isolation, which a patch that stopped at the first failing send fails on, and whose
// recorded line a patch that wrote another level or another key set fails on; and that the settings read
// is not reached for an empty list, which a patch that read it before the list was checked fails on — the
// pin drops the `integrations` table so only that read can fail, as the other suites that pin a failing
// settings read do.
//
// What these pins cannot show: that a row whose feed the read does not have is skipped, which cannot
// happen at all (see `docs/parity.md`), and which at the stub would look the same as the flag rule
// because nothing is sent for it; that the two halves run on one checkout, which the pins read only as
// the rows the caller passed; and that the send is not awaited, which is the caller's rule and is pinned
// by `RefreshNotificationTests`.
import Crypto
import FluentKit
import Foundation
import Testing
@testable import RivuletCore

@Suite struct IntegrationDispatcherSaveEntryTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private let hookPath = "/hook"
    private let feedHookPath = "/feed-hook"

    /// One case: the case's own checkout, the dispatcher that reads through it, and the recorder its
    /// logger writes into.
    private struct Case: Sendable {
        let server: StubFeedServer
        let dispatcher: IntegrationDispatcher
        let connection: any Database
        let userID: Int
        let log: RecordingLogHandler
    }

    // MARK: - The flag rule

    @Test func theFlagDecidesWhetherAnythingIsPreparedAndSent() async throws {
        try await withCase(on: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: rows, readsEnclosures: true)
            #expect(prepared.count == 2, "one event per row when the flag is on")

            await c.dispatcher.sendSaveEntries(prepared)
            #expect(c.server.received(for: hookPath).count == 2)
            #expect(c.log.lines().map(\.message) == ["Sending entry to Webhook",
                "Sending entry to Webhook"], "the reference logs each send before it sends")
            #expect(c.log.lines().map(\.level) == [.debug, .debug], "at Debug")
        }

        try await withCase(on: false) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: rows, readsEnclosures: true)
            #expect(prepared.isEmpty, "the flag is off, so nothing is prepared")

            await c.dispatcher.sendSaveEntries(prepared)
            #expect(c.server.received(for: hookPath).isEmpty)
            #expect(c.log.lines().isEmpty, "no branch ran, so the reference logged nothing")
        }
    }

    // MARK: - The url

    @Test func theFeedsWebhookURLWinsAndTheAccountsAppliesWhenTheFeedHasNone() async throws {
        // The feed's row names another path, so the pin reads which path was answered.
        try await withCase(on: true, feedWebhookURL: self.feedHookPath) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: rows, readsEnclosures: true)
            #expect(prepared.map(\.webhookURL) == [c.server.url(feedHookPath).absoluteString,
                c.server.url(feedHookPath).absoluteString], "the feed's url wins for both rows")

            await c.dispatcher.sendSaveEntries(prepared)
            #expect(c.server.received(for: feedHookPath).count == 2)
            #expect(c.server.received(for: hookPath).isEmpty)
        }

        try await withCase(on: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: rows, readsEnclosures: true)
            #expect(prepared.map(\.webhookURL)
                == [c.server.url(hookPath).absoluteString, c.server.url(hookPath).absoluteString],
                "the account's url applies when the feed has none")
        }
    }

    // MARK: - Order, state, enclosures

    @Test func theEventsKeepTheOrderTheCallerReadTheRowsIn() async throws {
        try await withCase(on: true) { c, rows in
            // The rows were seeded h1 then h2; the caller's list is the other way round.
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: [rows[1], rows[0]], readsEnclosures: true)
            await c.dispatcher.sendSaveEntries(prepared)

            let bodies = receivedBodies(c)
            #expect(bodies.count == 2, "one request per event, in the order they were prepared")
            #expect(bodies[0].contains("\"hash\":\"h2\""), "the first event is the first row prepared")
            #expect(bodies[1].contains("\"hash\":\"h1\""))
        }
    }

    @Test func preparationSkipsForeignEntriesAndPreservesRepeatedRows() async throws {
        try await withCase(on: true) { c, rows in
            // A mismatched entry must never use this account's webhook, even with a local feed ID.
            rows[0].userID = c.userID + 1
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: [rows[1], Entry(), rows[0], rows[1]], readsEnclosures: true)
            #expect(prepared.map(\.entry.hash) == ["h2", "h2"])
            #expect(prepared.map(\.entry.enclosures.count) == [1, 1])
        }
    }

    @Test func interleavedFeedsKeepTheirOwnWebhookAndCategory() async throws {
        try await withCase(on: true) { c, rows in
            let categoryID = try await seedCategory(c.connection, userID: c.userID, title: "Other")
            let feedID = try await seedFeed(c.connection, userID: c.userID, categoryID: categoryID,
                url: "https://example.org/other")
            let feed = try #require(await FeedRepository(c.connection).fetch(id: feedID))
            feed.webhookURL = c.server.url(feedHookPath).absoluteString
            try await feed.update(on: c.connection)
            let entryID = try await seedEntry(c.connection, userID: c.userID, feedID: feedID,
                hash: "other", title: "Other feed")
            let entry = try #require(await EntryRepository(c.connection).fetch(id: entryID))
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: [rows[1], entry, rows[0]], readsEnclosures: true)
            #expect(prepared.map(\.feed.categoryTitle) == ["Tech", "Other", "Tech"])
            let expected = [hookPath, feedHookPath, hookPath].map { c.server.url($0).absoluteString }
            #expect(prepared.map(\.webhookURL) == expected)
            #expect(prepared.map(\.entry.enclosures.count) == [1, 0, 1])
        }
    }

    @Test func theDocumentCarriesTheStateBeforeTheCallersOwnWrite() async throws {
        try await withCase(on: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: [rows[0]], readsEnclosures: true)

            // The caller's write happens between the two halves, and the event still says false.
            let rowID = try #require(rows[0].id)
            try await sqlDatabase(c.connection).raw("""
                UPDATE entries SET starred = 1 WHERE id = \(bind: rowID)
                """).run()

            await c.dispatcher.sendSaveEntries(prepared)
            #expect(receivedBodies(c).first?.contains("\"starred\":false") == true,
                "the state the caller read, not the state the caller wrote")
        }
    }

    @Test func eachRowsEnclosuresReachItsDocument() async throws {
        try await withCase(on: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: rows, readsEnclosures: true)
            await c.dispatcher.sendSaveEntries(prepared)

            let bodies = receivedBodies(c)
            #expect(bodies.count == 2)
            #expect(bodies[0].contains("\"url\":\"https://example.com/media-h1\""),
                "the attachment read for the first row")
            #expect(bodies[1].contains("\"url\":\"https://example.com/media-h2\""),
                "and the attachment read for the second")
        }
    }

    @Test func theCallerThatDoesNotReadAttachmentsGetsAnEmptyListForARowThatHasOne() async throws {
        // The reference's Google Reader caller reads the rows without its enclosures, so a caller that says
        // so gets the empty list whatever the row has. A conversion that read the attachments whatever the
        // flag said fails here, and the pin above fails for a conversion that never read them.
        try await withCase(on: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: [rows[0]], readsEnclosures: false)
            await c.dispatcher.sendSaveEntries(prepared)

            let bodies = receivedBodies(c)
            #expect(bodies.count == 1)
            #expect(bodies[0].contains("\"enclosures\":[]"),
                "the row has an attachment, but nothing was read for it")
            #expect(!bodies[0].contains("media-h1"), "the attachment itself is not in the document")
        }
    }

    // MARK: - Headers and failures

    @Test func theHeadersAndTheSignatureReachTheStubForEveryEvent() async throws {
        try await withCase(on: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: rows, readsEnclosures: true)
            await c.dispatcher.sendSaveEntries(prepared)

            for sent in c.server.received(for: hookPath) {
                #expect(sent.method == "POST")
                #expect(sent.headers["X-Miniflux-Event-Type"] == "save_entry")
                #expect(sent.headers["X-Miniflux-Signature"] == signature(body: sent.body),
                    "the lowercase hex digest of the body with the secret")
            }
        }
    }

    @Test func aFailingEventDoesNotStopTheNextAndItsFailureIsLogged() async throws {
        // `failingSends` points the path at a behavior that answers 500, so every send fails rather
        // than only the first one; the pin reads that both events ran and both failures were logged.
        try await withCase(on: true, failingSends: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: rows, readsEnclosures: true)
            await c.dispatcher.sendSaveEntries(prepared)

            #expect(c.server.received(for: hookPath).count == 2, "both events ran")
            let lines = c.log.lines()
            #expect(lines.map(\.message) == [
                "Sending entry to Webhook", "Unable to send entry to Webhook",
                "Sending entry to Webhook", "Unable to send entry to Webhook",
            ], "the failure is logged, and the loop goes on")
            #expect(lines.map(\.level) == [.debug, .error, .debug, .error],
                "Debug for the send, Error for the failure")
            #expect(lines.allSatisfy { $0.metadata.keys.sorted() == keys })
        }
    }

    private let keys = ["entry_id", "user_id"]

    // MARK: - A settings read that cannot work

    @Test func anEmptyListAnswersBeforeTheSettingsReadAndAListWithARowReportsIt() async throws {
        // The table is dropped after the settings row is written, so only the settings read can fail:
        // nothing else this read touches is in that table, so the feed, the rows and the attachments are
        // still read. The reference's caller reads the settings only for the rows the request newly
        // starred, so an empty list answers empty before the read is made — a patch that read the
        // settings before checking the list fails on the first expectation here.
        try await withCase(on: true, droppedSettingsTable: true) { c, rows in
            let prepared = try await c.dispatcher.prepareSaveEntries(c.connection,
                userID: c.userID, entries: [], readsEnclosures: true)
            #expect(prepared.isEmpty, "nothing to send, so nothing is read")

            do {
                _ = try await c.dispatcher.prepareSaveEntries(c.connection,
                    userID: c.userID, entries: [rows[0]], readsEnclosures: true)
                Issue.record("the settings read should have failed for a row")
            } catch {
                #expect(String(describing: error).contains("integrations"),
                    "the failing statement is the settings read: \(error)")
            }
        }
    }

    // MARK: - Helpers

    private func signature(body: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: Data("s3cret".utf8))))
            .map { String(format: "%02x", $0) }.joined()
    }

    private func receivedBodies(_ c: Case) -> [String] {
        c.server.received(for: hookPath).map { String(decoding: $0.body, as: UTF8.self) }
    }

    /// Seeds the graph and runs `body` on one checkout, which is what the two halves share.
    ///
    /// `failingSends` makes the stub answer 500 for the path, so every send fails. `droppedSettingsTable`
    /// removes the table after the settings row is written, so only the settings read can fail while every
    /// other read of the dispatcher still works.
    private func withCase(on: Bool, feedWebhookURL: String = "", failingSends: Bool = false,
        droppedSettingsTable: Bool = false,
        _ body: @escaping @Sendable (Case, [Entry]) async throws -> Void) async throws {
        try await withMigratedStorage { _, storage in
            try await FetchTestSupport.withServer(behaviors: [
                hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
                feedHookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
            ]) { server in
                try await IntegrationTestSupport.withClient { client in
                    try await storage.withConnection { connection in
                        let userID = try await seedUser(connection)
                        let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
                        let feedID = try await seedFeed(connection, userID: userID,
                            categoryID: categoryID, url: "https://example.com/feed.xml")

                        var settings = IntegrationSettings.defaults
                        settings.webhookEnabled = on
                        settings.webhookURL = server.url(hookPath).absoluteString
                        settings.webhookSecret = "s3cret"
                        try await IntegrationRepository(connection).save(settings, userID: userID)

                        let feed = try #require(await FeedRepository(connection).fetch(id: feedID))
                        feed.webhookURL = feedWebhookURL.isEmpty ? ""
                            : server.url(feedWebhookURL).absoluteString
                        try await feed.update(on: connection)

                        for hash in ["h1", "h2"] {
                            let entryID = try await seedEntry(connection, userID: userID, feedID: feedID,
                                hash: hash, title: "T-\(hash)", url: "https://example.com/\(hash)")
                            try await sqlDatabase(connection).raw("""
                                INSERT INTO enclosures (entry_id, url, mime_type, size)
                                VALUES (\(bind: entryID), \(bind: "https://example.com/media-\(hash)"),
                                    \(bind: "image/png"), \(bind: 128))
                                """).run()
                        }

                        if failingSends {
                            server.setBehavior(hookPath,
                                StubFeedServer.Behavior(status: 500, body: Data("no".utf8)))
                        }

                        if droppedSettingsTable {
                            try await sqlDatabase(connection).raw("DROP TABLE integrations").run()
                        }

                        let rows = try await EntryRepository(connection)
                            .list(userID: userID, feedID: feedID, hashes: ["h1", "h2"])
                        let recorder = RecordingLogHandler()
                        let dispatcher = IntegrationDispatcher(storage: storage, client: client,
                            logger: recorder.logger())

                        try await body(Case(server: server, dispatcher: dispatcher,
                            connection: connection, userID: userID, log: recorder), rows)
                    }
                }
            }
        }
    }
}
