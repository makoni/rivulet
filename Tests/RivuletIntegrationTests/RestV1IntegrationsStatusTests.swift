import FluentKit
import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

/// The one integrations path this stage registers, read over a real socket.
///
/// What each pin can fail on, with the patch its probe names:
/// - the path and the method the pattern registers — a patch that moved the registration to another
///   path fires on the pin that reads the answer;
/// - the one key of the document and the status the path carries, which a patch that answered the status
///   the write paths carry fires on;
/// - the value the read answers for an account, which a patch that answered the credential columns of the
///   account row instead of the rule this port has fires on, and a patch that kept the constant answer
///   fires on the pin that turns a flag on;
/// - which flags the rule reads: a patch that read the ntfy, Pushover or Telegram flags as part of the
///   rule fires on the pin that turns one of those on and expects false, and a patch that read only the
///   webhook flag fires on the pin that turns Apprise on alone;
/// - the answer the reference's `HasSaveEntry` keeps for a scan that fails, which a patch that let the
///   scan's failure reach the handler fires on — the pin drops the `integrations` table so only that scan
///   can fail, while the account read still works.
///
/// What these pins cannot show: the reference's rule reads twenty-four flags of the `integrations` table,
/// of which this port stores only the webhook and Apprise ones, so the reference's side of the rule — the
/// save integrations that have no flags here — has nothing to pin on this port; and the 404 branch the
/// handler has for a row its read does not find, which no request this suite can build reaches because the
/// read that hands the handler the id read the same row.
@Suite struct RestV1IntegrationsStatusTests: RestV1Suite {
    init() {
        TestLogging.bootstrapOnce()
    }

    private let storedHash = "$2a$10$hOrIpoEkDKAMFrOt2/k1yeyHBaZKOwK8zEg9JVchReOAtQZ5mEeFu"
    let token = "key-for-alice"

    @Test func thePathAnswersTheOneKeyDocumentTheResponseStructDeclares() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
            }

            let response = try await request(app, base, method: .GET, path: "/v1/integrations/status")
            #expect(response.status == .ok, "the registered path answers the read")
            #expect(try body(of: response) == "{\"has_integrations\":false}",
                "the one key the response struct declares, for an account with nothing on its row")
        }
    }

    @Test func theAnswerIsTheSameForAnAccountThatCarriesACredentialPair() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                // The port's own form of an integration: a credential pair on the account row. The
                // reference's rule reads the save-integration flags, not the credentials, so the answer
                // is the same here as for an account with nothing on its row. The patch that fires reads
                // the credential columns as the rule.
                try await RawSQL.sql(on: connection).raw("""
                    UPDATE users SET fever_username = \(bind: "fever-name") WHERE id = \(bind: 1)
                    """).run()
            }

            let response = try await request(app, base, method: .GET, path: "/v1/integrations/status")
            #expect(try body(of: response) == "{\"has_integrations\":false}",
                "the rule this port has, which is not the credential pair the row carries")
        }
    }

    @Test func eachOfTheTwoFlagsTheRuleReadsAnswersTrueOnItsOwn() async throws {
        for name in ["webhook", "apprise"] {
            try await withServedApp { storage, app, base in
                try await storage.withConnection { connection in
                    let alice = try #require(try await UserRepository(connection)
                        .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                    try await insertKey(connection, userID: alice, token: token)

                    var settings = IntegrationSettings.defaults
                    if name == "webhook" {
                        settings.webhookEnabled = true
                    } else {
                        settings.appriseEnabled = true
                    }
                    try await IntegrationRepository(connection).save(settings, userID: alice)
                }

                let response = try await request(app, base, method: .GET, path: "/v1/integrations/status")
                #expect(try body(of: response) == "{\"has_integrations\":true}",
                    "\(name): the reference's rule reads the two save flags, either one on its own")
            }
        }
    }

    @Test func theFlagsOutsideTheRuleAnswerFalse() async throws {
        for name in ["ntfy", "pushover", "telegram"] {
            try await withServedApp { storage, app, base in
                try await storage.withConnection { connection in
                    let alice = try #require(try await UserRepository(connection)
                        .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                    try await insertKey(connection, userID: alice, token: token)

                    // The reference's twenty-four names have no ntfy, Pushover or Telegram flag, so a
                    // patch that read this port's five provider flags as one rule answers true here.
                    var settings = IntegrationSettings.defaults
                    switch name {
                    case "ntfy": settings.ntfyEnabled = true
                    case "pushover": settings.pushoverEnabled = true
                    default: settings.telegramBotEnabled = true
                    }
                    try await IntegrationRepository(connection).save(settings, userID: alice)
                }

                let response = try await request(app, base, method: .GET, path: "/v1/integrations/status")
                #expect(try body(of: response) == "{\"has_integrations\":false}",
                    "\(name): not one of the flags the reference's rule reads")
            }
        }
    }

    @Test func aFailingScanKeepsTheAnswerTheReferenceKeepsForIt() async throws {
        // The table is dropped after the account and the key are written, so only the flag scan can fail:
        // the account read that hands the handler the id still works. `HasSaveEntry` keeps `false` for a
        // scan that reports a failure rather than passing the failure up, so the route answers the same
        // document as it does for an account with nothing on its row — a patch that let the scan's failure
        // reach the handler answers the 500 here.
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                try await RawSQL.sql(on: connection).raw("DROP TABLE integrations").run()
            }

            let response = try await request(app, base, method: .GET, path: "/v1/integrations/status")
            #expect(response.status == .ok, "the failing scan does not reach the handler")
            #expect(try body(of: response) == "{\"has_integrations\":false}",
                "the answer the reference keeps for a scan that fails")
        }
    }
}
