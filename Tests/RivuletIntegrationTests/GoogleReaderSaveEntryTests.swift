// The save-entry trigger on the Google Reader path: what `edit-tag` sends after it writes.
//
// What these pins can fail on, each checked by patching the rule and reverting: that only the rows the
// request newly starred are sent — a patch that sent every row it read fails on the row that was already
// starred, and a patch that sent for a read-only change fails on the pin that marks without starring; that
// exactly one request reached the stub, which a patch that sent the same row twice fails on; that the
// document carries the state the handler read, which a conversion that read the row after the
// handler's own write fails on — the pin reads the row back as starred while the document says false; the
// flag rule, which a patch that sent without reading the flag fails on; that this path's caller asks for no
// attachments, which a patch that passed the reading flag as true fails on — the pin seeds an attachment on
// the row the request stars and reads the empty list in the body, while `FeverSaveEntryTests` reads the same
// row's attachment through the Fever caller, so the two pins go red when the two values are swapped; and that
// the handler answers
// before the send finishes, which a patch that awaited the send inside the handler fails on because the
// stub holds that answer back while the pin reads when the response came back; and the two halves of the
// settings read, which a patch that swallowed its failure or that read the settings for a request that
// starred nothing fails on.
//
// The application's own wiring is what these pins read: a patch that stopped passing the dispatcher to this
// path's route registers, or the configured private-network value to the client, answers nothing here, which
// is the pin that names the flag.
//
// What these pins cannot show: that the send reads the rows on the same connection the handler read
// them on, which the pins read only as the document the send carried; and that a row whose feed the read
// does not have is skipped, which cannot happen at all (see `docs/parity.md`).
//
// The failing settings read is pinned here too, which the reference answers as a 500 after its own write
// while this port answers it before the write — the deviation `docs/parity.md` records — and the pin that
// makes only that read fail drops the `integrations` table, as the other suites that pin it do.
import FluentKit
import Foundation
import Testing
@testable import RivuletCore

@Suite struct GoogleReaderSaveEntryTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private static let storedHash = "$2a$10$hOrIpoEkDKAMFrOt2/k1yeyHBaZKOwK8zEg9JVchReOAtQZ5mEeFu"
    private static let hookPath = "/hook"
    private static let tagPath = "/reader/api/0/edit-tag"

    @Test func onlyTheRowsTheRequestNewlyStarredAreSentAndTheDocumentCarriesTheStateBeforeTheWrite()
        async throws {
        try await withCase { storage, requests, server, token, ids, header in
            // `newID` is unstarred, so the request stars it and sends it; `knownID` was already starred,
            // so the reference's filter drops it from the send.
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/starred",
                    "i=\(ids.newID)", "i=\(ids.knownID)"]), header: header)
            #expect(response.status == .ok, "the endpoint answers text")
            #expect(try requests.body(of: response) == "OK")

            let bodies = await receivedBodies(from: server, path: Self.hookPath, expecting: 1)
            #expect(bodies.count == 1, "only the row the request newly starred")
            #expect(bodies[0].contains("\"hash\":\"h-new\""))

            // The body helper answers as soon as one send arrives, so the number of arrivals is read as an
            // absence through its bounded window: a patch that sent the same row twice answers two here.
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 1,
                "one send, for the one row the request newly starred")

            // The handler's own write is committed by now, so the two states can be read apart.
            try await storage.withConnection { connection in
                let row = try await EntryRepository(connection).fetch(id: ids.newID)
                #expect(try #require(row?.starred as Bool?), "the write the handler ran")
            }
            #expect(bodies[0].contains("\"starred\":false"),
                "the state the handler read, not the state it wrote")
        }
    }

    @Test func aReadOnlyChangeSendsNothing() async throws {
        try await withCase { storage, requests, server, token, ids, header in
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/read",
                    "i=\(ids.newID)"]), header: header)
            #expect(response.status == .ok)

            // The reference's send list is the rows it newly starred, and this request starred none.
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0)
        }
    }

    @Test func theFlagOffSendsNothingForAStarredRow() async throws {
        try await withCase(webhookEnabled: false) { storage, requests, server, token, ids, header in
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/starred",
                    "i=\(ids.newID)"]), header: header)
            #expect(response.status == .ok)
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0)
        }
    }

    @Test func theAnswerComesBackBeforeTheSendFinishes() async throws {
        // The stub holds the webhook answer back for three seconds, so the pin can read whether the handler
        // answered before the send finished. A patch that awaited the send inside the handler fails here.
        let held = Duration.seconds(3)
        try await withCase(behaviors: [Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8),
            delay: held)]) { storage, requests, server, token, ids, header in
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/starred",
                    "i=\(ids.newID)"]), header: header)
            let returnedAt = ContinuousClock.now

            #expect(response.status == .ok)

            // The send is still in flight when the handler answers, so the pin lets it finish before the
            // helper shuts the client down: a client closed while a request is in flight trips
            // AsyncHTTPClient's deinit assertion instead of reporting the pin.
            // The positive half reads through the body helper, which answers as soon as the send arrives:
            // the send is fire-and-forget, so a fixed window here would be a race rather than a rule.
            #expect(await receivedBodies(from: server, path: Self.hookPath, expecting: 1).count == 1)
            let request = try #require(server.received(for: Self.hookPath).first)
            #expect(returnedAt < request.arrivedAt + held, "the caller must return before the webhook replies")
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    @Test func thePrivateNetworkFlagTheApplicationBuildsTheClientWithIsTheConfiguredOne() async throws {
        // The application builds its integration client from `INTEGRATION_ALLOW_PRIVATE_NETWORKS`, so a
        // request to this suite's loopback stub is refused when the variable is not set: the flag-off half
        // answers nothing, and the pins above that read an arrival are the flag-on half. A patch that passed
        // the value as a constant fails on one of the two halves.
        try await withCase(environment: [:]) { storage, requests, server, token, ids, header in
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/starred",
                    "i=\(ids.newID)"]), header: header)
            #expect(response.status == .ok)
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0,
                "the loopback target is refused with the flag off, which is the configuration default")
        }
    }

    @Test func aFailingSettingsReadAnswersTheServerErrorBeforeTheWriteAndLeavesTheRowUnstarred()
        async throws {
        // The table is dropped after the settings row is written, so only the settings read can fail:
        // the token read and the row read still work, because nothing else touches that table. This port
        // answers the failure before its own write, so the row is left unstarred — a patch that swallowed
        // the failure, or that read the settings after the write as the reference does, leaves the row
        // starred here.
        try await withCase(droppedSettingsTable: true) { storage, requests, server, token, ids, header in
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/starred",
                    "i=\(ids.newID)"]), header: header)
            #expect(response.status == .internalServerError, "the handler reports the read failure")
            #expect(try requests.body(of: response).contains("integrations"),
                "the error names the read that failed")

            try await storage.withConnection { connection in
                let row = try await EntryRepository(connection).fetch(id: ids.newID)
                #expect(try #require(row?.starred as Bool?) == false, "the write never ran")
            }
        }
    }

    @Test func aReadOnlyRequestAnswersOKWithTheSettingsTableGoneBecauseNothingWasNewlyStarred()
        async throws {
        // The reference reads the settings only for the rows its request newly starred, so a request that
        // marks without starring never reaches that read: the answer is still 200 and the write still
        // runs, with the table gone. A patch that read the settings before checking the list answers the
        // 500 here. The last expectation is an absence, so it reads through the bounded helper.
        try await withCase(droppedSettingsTable: true) { storage, requests, server, token, ids, header in
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/read",
                    "i=\(ids.newID)"]), header: header)
            #expect(response.status == .ok)
            #expect(try requests.body(of: response) == "OK", "the endpoint answers text")

            try await storage.withConnection { connection in
                let row = try await EntryRepository(connection).fetch(id: ids.newID)
                #expect(row?.status == .read, "the write the handler ran")
            }
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0,
                "nothing was newly starred, so nothing was sent")
        }
    }

    @Test func theDocumentCarriesAnEmptyAttachmentListBecauseThisPathsReadDoesNotLoadThem() async throws {
        // The reference's `editTagHandler` reads the rows through the query builder without
        // `WithEnclosures()`, so every row it builds carries an empty list whatever the storage has for it.
        // A patch that passed the reading flag as true to this path's caller fails here; `FeverSaveEntryTests`
        // fails on the patch that swaps the two values the other way, because its caller reads them.
        try await withCase { storage, requests, server, token, ids, header in
            let response = try await requests.post(Self.tagPath,
                raw: requests.body(token: token, pairs: ["a=user/-/state/com.google/starred",
                    "i=\(ids.newID)"]), header: header)
            #expect(response.status == .ok)

            let bodies = await receivedBodies(from: server, path: Self.hookPath, expecting: 1)
            #expect(bodies.count == 1, "the row the request starred has an attachment in the storage")
            #expect(bodies[0].contains("\"enclosures\":[]"),
                "the document carries the empty list, as the reference's does")
            #expect(!bodies[0].contains("media-new"), "nothing was read for that attachment")
        }
    }

    // MARK: - Helpers

    private struct IDs {
        let newID: Int
        let knownID: Int
    }

    /// Seeds the graph and runs `body`. `droppedSettingsTable` removes the table after the settings row
    /// is written, so only the settings read can fail: the token read and the row reads still work.
    private func withCase(behaviors: [String: StubFeedServer.Behavior] = [
        Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
    ], environment: [String: String] = ["INTEGRATION_ALLOW_PRIVATE_NETWORKS": "1"],
        webhookEnabled: Bool = true, droppedSettingsTable: Bool = false,
        _ body: (SQLiteStorage, GoogleReaderRequests, StubFeedServer, String, IDs, String) async throws -> Void
    ) async throws {
        try await FetchTestSupport.withServer(behaviors: behaviors) { server in
            try await withServedApp(environment: environment) { storage, app, base in
                let requests = GoogleReaderRequests(app, base)
                let userID = try await requests.seedIntegrationUser(storage, name: "alice",
                    storedHash: Self.storedHash)
                let token = GoogleReaderToken.derive(username: "alice", storedHash: Self.storedHash)
                let header = "GoogleLogin auth=\(token)"

                let ids = try await storage.withConnection { connection in
                    let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
                    let feedID = try await seedFeed(connection, userID: userID, categoryID: categoryID,
                        url: "https://example.com/feed.xml")

                    var settings = IntegrationSettings.defaults
                    settings.webhookEnabled = webhookEnabled
                    settings.webhookURL = server.url(Self.hookPath).absoluteString
                    settings.webhookSecret = "s3cret"
                    try await IntegrationRepository(connection).save(settings, userID: userID)

                    if droppedSettingsTable {
                        try await sqlDatabase(connection).raw("DROP TABLE integrations").run()
                    }

                    let newID = try await seedEntry(connection, userID: userID, feedID: feedID,
                        hash: "h-new", title: "New", url: "https://example.com/new")
                    // An attachment for the row the request stars, so the pins can tell a read that loaded
                    // it from the empty list this path's caller asks for.
                    try await sqlDatabase(connection).raw("""
                        INSERT INTO enclosures (entry_id, url, mime_type, size)
                        VALUES (\(bind: newID), \(bind: "https://example.com/media-new"),
                            \(bind: "image/png"), \(bind: 128))
                        """).run()
                    let knownID = try await seedEntry(connection, userID: userID, feedID: feedID,
                        hash: "h-known", title: "Known", url: "https://example.com/known", starred: true)
                    return IDs(newID: newID, knownID: knownID)
                }

                try await body(storage, requests, server, token, ids, header)
            }
        }
    }
}
