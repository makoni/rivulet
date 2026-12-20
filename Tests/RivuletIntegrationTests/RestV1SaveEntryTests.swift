// The save route on this path: `saveEntryHandler`, read over a real socket.
//
// What these pins can fail on, each checked by patching the rule and reverting: that the segment is
// read before the rule and the row read, which a patch that moved the segment guard or that parsed the
// segment loosely fires on; that the rule this port has for the save path answers its own 400 rather than
// the row's 404, which a patch that skipped the rule fires on — which flags the rule reads is pinned by
// `RestV1IntegrationsStatusTests`, and these pins read the rule through the answer it gives; and the
// answer the reference's `HasSaveEntry` keeps for a scan that fails, which a patch that let that scan's
// failure reach the handler fires on — the pin drops the `integrations` table so only that read can fail;
// that the rule runs before the row read, which a patch that read the row first fires on; that the row
// read is scoped to the account, which a patch that took the account condition out of the read fires on;
// the status, the content type and the empty body of the accepted answer, which one patch that changed
// all three writes of the accepted builder fires on; that this caller asks for the attachments, which a
// patch that passed the reading flag as false fires on — the pin seeds an attachment for the row and reads
// its url in the body, as the reference's `GetEntry` read would carry it, unrewritten by the media proxy,
// which a patch that rewrote the url at the point the send document is built fires on; that exactly one
// event reaches the stub, which a patch that sent the same row twice fires on, and the name that event
// carries, which a patch that wrote the new-entries name fires on; that Apprise counts for the rule but
// sends nothing, which a patch that sent for the Apprise flag fires on; that the handler answers before
// the send finishes, which a patch that awaited the send inside the handler fires on because the stub
// holds that answer back while the pin reads when the response came back; and the method the pattern
// registers, which a patch that registered the same path for GET fires on.
//
// The application's own wiring is what these pins read: a patch that stopped passing the dispatcher to
// this path's route registers, or the configured private-network value to the client, answers nothing at
// the stub, which is what the pins that read an arrival read.
//
// The 500 is pinned through the attachment read, which the reference's `GetEntry` runs with the row: the
// pin drops that table so only that read can fail, and a patch that answered its failure as anything else
// fires on it.
//
// What these pins cannot show: the settings read that the reference answers as a 500 cannot fail here
// without failing the rule's own read first, because both read the same row and the rule keeps its own
// answer for its failure; and that the rule read, the row read and the settings read run on one
// connection, which the pins read only through the answers they give.
import FluentKit
import Foundation
import NIOCore
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

@Suite struct RestV1SaveEntryTests: RestV1Suite {
    init() {
        TestLogging.bootstrapOnce()
    }

    private static let storedHash = "$2a$10$hOrIpoEkDKAMFrOt2/k1yeyHBaZKOwK8zEg9JVchReOAtQZ5mEeFu"
    private static let hookPath = "/hook"
    private static let savePath = "/v1/entries"

    let token = "key-for-alice"

    @Test func theSegmentIsReadBeforeTheRuleAndTheRowRead() async throws {
        try await withCase { _, app, base, _, ids in
            // The segment's guard answers first, before the rule and before anything is read against
            // the storage layer. A patch that ran the rule first turns both answers into the rule's 400,
            // and a patch that read the digits out of the segment turns the second into the row's answer.
            let zero = try await request(app, base, method: .POST, path: "/v1/entries/0/save")
            #expect(zero.status == .badRequest, "the guard's answer for the segment the read answers 0 for")
            #expect(try body(of: zero) == "{\"error_message\":\"invalid entry ID\"}")

            let trailing = try await request(app, base, method: .POST,
                path: "\(Self.savePath)/\(ids.entryID)x/save")
            #expect(trailing.status == .badRequest,
                "the read admits a sign and the digits and nothing else, so a letter after them answers 0")
            #expect(try body(of: trailing) == "{\"error_message\":\"invalid entry ID\"}")

            // `RouteInt64Param` answers 0 for a negative value, so the row's own digits with a minus sign
            // answer the guard's 400 rather than the rule's.
            let negative = try await request(app, base, method: .POST,
                path: "\(Self.savePath)/-\(ids.entryID)/save")
            #expect(negative.status == .badRequest, "the read answers 0 for a negative value")
            #expect(try body(of: negative) == "{\"error_message\":\"invalid entry ID\"}")
        }
    }

    @Test func theRuleAnswersItsOwn400ForAnAccountWithNothingOnItsRow() async throws {
        try await withCase { _, app, base, _, ids in
            // The row is there, so the only rule this request fails is the flags rule: the reference
            // answers its 400 for the rule, not the row's 404, which a patch that skipped the rule answers
            // here as the accepted answer. Which flags the rule reads is pinned by the status suite.
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/\(ids.entryID)/save")
            #expect(response.status == .badRequest, "the rule's own guard")
            #expect(try body(of: response) == "{\"error_message\":\"no third-party integration enabled\"}",
                "the reference's wording for the rule")
        }
    }

    @Test func aFailingScanKeepsTheAnswerTheReferenceKeepsForIt() async throws {
        // The table is dropped after the account, the key and the row are written, so only the flag scan
        // can fail. `HasSaveEntry` keeps `false` for a scan that reports a failure rather than passing the
        // failure up, so the route answers the same document as it does for an account with nothing on its
        // row — a patch that let the scan's failure reach the handler answers the 500 here.
        try await withCase(droppedTable: "integrations") { _, app, base, _, ids in
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/\(ids.entryID)/save")
            #expect(response.status == .badRequest, "the failing scan does not reach the handler")
            #expect(try body(of: response) == "{\"error_message\":\"no third-party integration enabled\"}",
                "the answer the reference keeps for a scan that fails")
        }
    }

    @Test func theRuleRunsBeforeTheRowReadForAnInputThatFailsBoth() async throws {
        // Nothing on the row and no row for the segment: the reference reads the flags before the row, so
        // the rule's answer is the answer for a request that fails both, which a patch that read the row
        // first answers as the 404.
        try await withCase { _, app, base, _, _ in
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/999999/save")
            #expect(response.status == .badRequest, "the rule runs before the row read")
            #expect(try body(of: response) == "{\"error_message\":\"no third-party integration enabled\"}",
                "so the rule's answer is the answer for an input that fails both")
        }
    }

    @Test func aFailingAttachmentReadAnswersTheServerErrorAndSendsNothing() async throws {
        // The reference's `GetEntry` loads the attachments with the row and answers its error as the 500.
        // The table is dropped after the row and its attachment are written, so the rule and the row read
        // pass and only the attachment read fails: a patch that answered the failure as anything else, or
        // that sent the row without its attachments, fails here.
        try await withCase(webhookEnabled: true, droppedTable: "enclosures") { _, app, base, server, ids in
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/\(ids.entryID)/save")
            #expect(response.status == .internalServerError, "the read's failure is the server error")
            #expect(try body(of: response).hasPrefix("{\"error_message\":"), "the error document's shape")
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0, "and nothing is sent")
        }
    }

    @Test func theRowTheReadDoesNotFindAnswersTheNotFoundShape() async throws {
        try await withCase(webhookEnabled: true) { _, app, base, _, _ in
            // With the rule passed, the read's own answer for no row is the shape the `entry` handler
            // answers with, which a patch that reordered the guards or changed this handler's answer for
            // no row fails on.
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/999999/save")
            #expect(response.status == .notFound, "the read finds no row")
            #expect(try body(of: response) == "{\"error_message\":\"resource not found\"}",
                "the shape this path answers for a row its read does not find")
        }
    }

    @Test func anotherUsersRowAnswersTheNotFoundShape() async throws {
        try await withCase(webhookEnabled: true) { _, app, base, _, ids in
            // Bob's row exists; the read is scoped to the account the guard hands the handler, so the
            // answer is the same shape, which a patch that took the account condition out of the read
            // answers as the accepted answer for bob's row.
            let response = try await request(app, base, method: .POST,
                path: "\(Self.savePath)/\(ids.bobEntryID)/save")
            #expect(response.status == .notFound, "the row belongs to another account")
            #expect(try body(of: response) == "{\"error_message\":\"resource not found\"}",
                "the same shape, not bob's row")
        }
    }

    @Test func theWebhookOnAnswersAcceptedAndSendsTheRowWithItsAttachments() async throws {
        try await withCase(webhookEnabled: true) { _, app, base, server, ids in
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/\(ids.entryID)/save")
            #expect(response.status == .accepted, "the accepted answer the reference's builder writes")
            #expect(response.headers.first(name: "Content-Type") == "application/json",
                "the content type the same builder writes, with no charset")
            #expect((response.body ?? ByteBuffer()).readableBytes == 0, "with no body")

            // The send is fire-and-forget, so the positive half reads through the bounded body helper:
            // the one event this request started, for the one row the handler read, with the attachment
            // the caller asked for read as the row holds it — this path does not rewrite it through the
            // media proxy, which the entry document path does.
            let bodies = await receivedBodies(from: server, path: Self.hookPath, expecting: 1)
            #expect(bodies.count == 1, "one event, for the row the request named")
            let event = try #require(bodies.first, "the send that never arrived")
            #expect(event.contains("\"event_type\":\"save_entry\""))
            #expect(event.contains("\"hash\":\"h-save\""), "the row the handler read")
            #expect(event.contains("\"url\":\"https://example.com/media-save\""),
                "the attachment this caller asks the dispatcher to read, as the row holds it")
            // The header is read on the arrival the body helper already confirmed, so this expectation does
            // not wait on its own.
            let arrival = try #require(server.received(for: Self.hookPath).first)
            #expect(arrival.headers["X-Miniflux-Event-Type"] == "save_entry",
                "the name the webhook client writes for this event")
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 1,
                "one send, not the same row twice")
        }
    }

    @Test func theAppriseOnlyRowAnswersAcceptedAndSendsNothing() async throws {
        // Of this port's providers the dispatcher's save branch has the webhook half only, so an account
        // with only Apprise on passes the rule — Apprise is one of the two flags the rule reads — and gets
        // the accepted answer with nothing sent, as the reference does for it. The settings carry both
        // Apprise values, so a patch that sent to Apprise on the save path would reach the stub at the
        // Apprise path. The absence is read through the bounded helper, and its window has passed by the
        // time the Apprise path is read.
        try await withCase(webhookEnabled: false, appriseEnabled: true) { _, app, base, server, ids in
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/\(ids.entryID)/save")
            #expect(response.status == .accepted, "Apprise alone passes the rule")
            #expect((response.body ?? ByteBuffer()).readableBytes == 0, "the same answer, with no body")
            #expect(await arrivalCount(from: server, path: Self.hookPath) == 0, "no webhook send")
            #expect(server.received(for: Self.hookPath + AppriseClient.apiPath).isEmpty,
                "and the reference's `SendEntry` has no Apprise branch")
        }
    }

    @Test func theAnswerComesBackBeforeTheSendFinishes() async throws {
        // The stub holds the webhook answer back for three seconds, so the pin can read whether the handler
        // answered before the send finished. A patch that awaited the send inside the handler fails here.
        let held = Duration.seconds(3)
        try await withCase(webhookEnabled: true,
            behaviors: [Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8), delay: held)]) {
            _, app, base, server, ids in
            let response = try await request(app, base, method: .POST, path: "\(Self.savePath)/\(ids.entryID)/save")
            let returnedAt = ContinuousClock.now

            #expect(response.status == .accepted)

            // The send is still in flight when the handler answers, so the pin lets it finish before the
            // helper shuts the client down: a client closed while a request is in flight trips
            // AsyncHTTPClient's deinit assertion instead of reporting the pin. The positive half reads
            // through the body helper, which answers as soon as the send arrives: the send is
            // fire-and-forget, so a fixed window here would be a race rather than a rule.
            #expect(await receivedBodies(from: server, path: Self.hookPath, expecting: 1).count == 1)
            let request = try #require(server.received(for: Self.hookPath).first)
            #expect(returnedAt < request.arrivedAt + held, "the caller must return before the webhook replies")
            try await Task.sleep(for: held + .milliseconds(300))
        }
    }

    @Test func theRouteTakesPostOnly() async throws {
        try await withCase(webhookEnabled: true) { _, app, base, _, ids in
            // The pattern registers the method it names, so another method reaches the router, which is
            // the divergence `docs/parity.md` records for a method mismatch. The two keys of the router's
            // answer are read on their own because their order was not fixed across runs.
            let response = try await request(app, base, method: .GET, path: "\(Self.savePath)/\(ids.entryID)/save")
            #expect(response.status == .notFound, "the pattern registers POST, so GET reaches the router")
            #expect(try body(of: response).contains("\"error\":true"), "the router's own shape")
            #expect(try body(of: response).contains("\"reason\":\"Not Found\""), "the other key of the same shape")
        }
    }

    // MARK: - Helpers

    private struct IDs {
        let entryID: Int
        let bobEntryID: Int
    }

    /// Seeds the graph and runs `body`. `droppedTable` names a table removed after everything is written, so
    /// only the read of that table can fail: `integrations` fails the flag scan alone, `enclosures` the
    /// attachment read alone, and the key read and the row read still work. The stub is the
    /// target the settings name, so the pins that read an arrival read the application's own client, with
    /// the configured private-network value.
    private func withCase(environment: [String: String] = ["INTEGRATION_ALLOW_PRIVATE_NETWORKS": "1"],
        webhookEnabled: Bool = false, appriseEnabled: Bool = false, droppedTable: String? = nil,
        behaviors: [String: StubFeedServer.Behavior] = [
            Self.hookPath: StubFeedServer.Behavior(body: Data("ok".utf8)),
        ],
        _ body: (SQLiteStorage, Application, String, StubFeedServer, IDs) async throws -> Void
    ) async throws {
        try await FetchTestSupport.withServer(behaviors: behaviors) { server in
            try await withServedApp(environment: environment) { storage, app, base in
                let ids = try await storage.withConnection { connection in
                    try await seedCase(connection, server: server, webhookEnabled: webhookEnabled,
                        appriseEnabled: appriseEnabled, droppedTable: droppedTable)
                }
                try await body(storage, app, base, server, ids)
            }
        }
    }

    /// The seeded case: the settings row, alice's graph with one attachment, and bob's row for the pins that
    /// read the account condition of the row read.
    private func seedCase(_ connection: any Database, server: StubFeedServer, webhookEnabled: Bool,
        appriseEnabled: Bool, droppedTable: String?) async throws -> IDs {
        let userID = try #require(try await UserRepository(connection)
            .create(username: "alice", passwordHash: Self.storedHash, isAdmin: false).id)
        try await insertKey(connection, userID: userID, token: token)

        var settings = IntegrationSettings.defaults
        settings.webhookEnabled = webhookEnabled
        settings.appriseEnabled = appriseEnabled
        settings.webhookURL = server.url(Self.hookPath).absoluteString
        settings.appriseURL = server.url(Self.hookPath).absoluteString
        settings.appriseServicesURL = "service"
        settings.webhookSecret = "s3cret"
        try await IntegrationRepository(connection).save(settings, userID: userID)

        let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
        let feedID = try await seedFeed(connection, userID: userID, categoryID: categoryID,
            url: "https://example.com/feed.xml")
        let entryID = try await seedEntry(connection, userID: userID, feedID: feedID,
            hash: "h-save", title: "Saved", url: "https://example.com/saved")
        // An attachment for the row, so the pin can read the url the send carried: the reference's
        // `GetEntry` loads the attachments, so this caller asks for them.
        try await sqlDatabase(connection).raw("""
            INSERT INTO enclosures (entry_id, url, mime_type, size)
            VALUES (\(bind: entryID), \(bind: "https://example.com/media-save"),
                \(bind: "image/png"), \(bind: 128))
            """).run()

        let bob = try #require(try await UserRepository(connection)
            .create(username: "bob", passwordHash: Self.storedHash, isAdmin: false).id)
        let bobCategoryID = try await seedCategory(connection, userID: bob, title: "Other")
        let bobFeedID = try await seedFeed(connection, userID: bob, categoryID: bobCategoryID,
            url: "https://example.com/other-feed.xml")
        let bobEntryID = try await seedEntry(connection, userID: bob, feedID: bobFeedID,
            hash: "h-bob", title: "Bob", url: "https://example.com/bob")

        if let droppedTable {
            try await sqlDatabase(connection).raw("DROP TABLE \(unsafeRaw: droppedTable)").run()
        }
        return IDs(entryID: entryID, bobEntryID: bobEntryID)
    }
}
