// The save-entry trigger on the Fever path: what `mark=item` sends after it writes.
//
// What these pins can fail on, each checked by patching the rule and reverting: that only the `saved`
// branch sends, which a patch that sent for `unsaved` or for the read branches fails on; that the
// document carries the state the handler read, which a conversion that read the row after the handler's
// own toggle fails on — the pin reads the row back as starred while the document says false; the flag
// rule, which a patch that sent without reading the flag fails on; and that the handler answers before
// the send finishes, which a patch that awaited the send inside the handler fails on because the stub
// holds that answer back while the pin reads when the response came back; and the settings read, which a
// patch that swallowed its failure or that read the settings after the toggle fails on.
//
// The application's own wiring is what these pins read: a patch that stopped passing the dispatcher to this
// path's route registers answers nothing here.
//
// What these pins cannot show: the `slog.Debug` line the reference writes before its toggle, which this
// port's handler does not have. The settings read failing is pinned here — the pin drops the
// `integrations` table so only that read can fail — and this port answers the failure before its own write
// where the reference answers it after, the deviation `docs/parity.md` records.
import Foundation
import Testing
@testable import RivuletCore

@Suite struct FeverSaveEntryTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private static let hookPath = "/hook"

    @Test func savedSendsTheRowAndTheDocumentCarriesTheStateBeforeTheToggle() async throws {
        try await withCase { storage, requests, server, token, entryID in
            let response = try await requests.get("api&api_key=\(token)&api&mark=item"
                + "&id=\(entryID)&as=saved")
            #expect(response.status == .ok)

            let body = String(decoding: try #require(await receivedBody(from: server, path: Self.hookPath)),
                as: UTF8.self)
            #expect(body.contains("\"event_type\":\"save_entry\""))
            #expect(body.contains("\"starred\":false"),
                "the state the handler read, not the state it wrote")

            try await storage.withConnection { connection in
                let row = try await EntryRepository(connection).fetch(id: entryID)
                #expect(try #require(row?.starred as Bool?), "the toggle the handler ran")
            }
        }
    }

    @Test func theOtherBranchesSendNothing() async throws {
        for state in ["unsaved", "read", "unread"] {
            try await withCase { storage, requests, server, token, entryID in
                let response = try await requests.get("api&api_key=\(token)&api&mark=item"
                    + "&id=\(entryID)&as=\(state)")
                #expect(response.status == .ok, "\(state): the branch still writes")
                #expect(await arrivalCount(from: server, path: Self.hookPath) == 0,
                    "\(state): the reference sends only for `saved`")
            }
        }
    }

    @Test func theFlagOffSendsNothingForASavedRow() async throws {
        try await withCase(webhookEnabled: false) { storage, requests, server, token, entryID in
            let response = try await requests.get("api&api_key=\(token)&api&mark=item"
                + "&id=\(entryID)&as=saved")
            #expect(response.status == .ok)
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0)
        }
    }

    @Test func theAnswerComesBackBeforeTheSendFinishes() async throws {
        // The stub holds the webhook answer back for three seconds, so the pin can read whether the handler
        // answered before the send finished.
        let held = Duration.seconds(3)
        try await withCase(behaviors: [Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8),
            delay: held)]) { storage, requests, server, token, entryID in
            let started = ContinuousClock.now
            let response = try await requests.get("api&api_key=\(token)&api&mark=item"
                + "&id=\(entryID)&as=saved")
            let elapsed = ContinuousClock.now - started

            #expect(response.status == .ok)
            #expect(elapsed < held, "the handler does not wait for the send, which is the reference's `go`")

            // The send is still in flight when the handler answers, so the pin lets it finish before the
            // helper shuts the client down: a client closed while a request is in flight trips
            // AsyncHTTPClient's deinit assertion instead of reporting the pin.
            // The positive half reads through the body helper, which answers as soon as the send arrives:
            // the send is fire-and-forget, so a fixed window here would be a race rather than a rule.
            #expect(await receivedBodies(from: server, path: Self.hookPath, expecting: 1).count == 1)
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    @Test func aFailingSettingsReadAnswersTheServerErrorBeforeTheToggleAndLeavesTheRowUnstarred()
        async throws {
        // The table is dropped after the settings row is written, so only the settings read can fail: the
        // token read and the row read still work, because nothing else touches that table. This port reads
        // the settings before its toggle, so the row is left unstarred — a patch that swallowed the
        // failure, or that read the settings after the toggle as the reference does, leaves the row starred
        // here.
        try await withCase(droppedSettingsTable: true) { storage, requests, server, token, entryID in
            let response = try await requests.get("api&api_key=\(token)&api&mark=item"
                + "&id=\(entryID)&as=saved")
            #expect(response.status == .internalServerError, "the handler reports the read failure")
            #expect(requests.body(of: response).contains("integrations"),
                "the error names the read that failed")

            try await storage.withConnection { connection in
                let row = try await EntryRepository(connection).fetch(id: entryID)
                #expect(try #require(row?.starred as Bool?) == false, "the toggle never ran")
            }
        }
    }

    @Test func theReadBranchStillWritesWithTheSettingsTableGoneBecauseItNeverReadsTheSettings()
        async throws {
        // Only the `saved` branch reads the settings, so with the table gone the read branch answers as it
        // did: the write runs and nothing is sent. The last expectation reads an absence, so it goes
        // through the bounded helper.
        try await withCase(droppedSettingsTable: true) { storage, requests, server, token, entryID in
            let response = try await requests.get("api&api_key=\(token)&api&mark=item"
                + "&id=\(entryID)&as=read")
            #expect(response.status == .ok, "the branch still writes")

            try await storage.withConnection { connection in
                let row = try await EntryRepository(connection).fetch(id: entryID)
                #expect(row?.status == .read, "the write the handler ran")
            }
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0,
                "the reference sends only for `saved`")
        }
    }

    // MARK: - Helpers

    private func receivedBody(from server: StubFeedServer, path: String) async -> Data? {
        for _ in 0..<250 {
            if let body = server.received(for: path).first?.body, !body.isEmpty {
                return body
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return server.received(for: path).first?.body
    }

    /// Seeds the graph and runs `body`. `droppedSettingsTable` removes the table after the settings row
    /// is written, so only the settings read can fail: the token read and the row read still work.
    private func withCase(behaviors: [String: StubFeedServer.Behavior] = [
        Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
    ], webhookEnabled: Bool = true, droppedSettingsTable: Bool = false,
        _ body: (SQLiteStorage, FeverRequests, StubFeedServer, String, Int) async throws -> Void
    ) async throws {
        try await FetchTestSupport.withServer(behaviors: behaviors) { server in
            try await withServedApp(
                environment: ["INTEGRATION_ALLOW_PRIVATE_NETWORKS": "1"]) { storage, app, base in
                let requests = FeverRequests(app, base)
                let (userID, token) = try await requests.seed(storage, name: "alice", password: "secret")

                let entryID = try await storage.withConnection { connection in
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

                    return try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h1",
                        title: "One", url: "https://example.com/one")
                }

                try await body(storage, requests, server, token, entryID)
            }
        }
    }
}
