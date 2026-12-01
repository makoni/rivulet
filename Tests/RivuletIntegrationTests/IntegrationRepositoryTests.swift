// The reference creates the `integrations` row with the user, so a fresh account has one before the
// first write; this port creates the row on the first write, which `docs/parity.md` records. The
// settings are read through the repository and read back through SQL, so a pin is not satisfied by the
// write it is testing.
//
// What these pins can fail on, each checked by patching the rule and reverting: that an account with
// no row answers the column defaults rather than an empty struct; that the write names every column —
// the fields are given distinct non-default values, so a patch that omitted one from the statement
// answers another value for that column; that the second run updates the row rather than inserting a
// second one, which a patch that dropped the conflict clause fires on; that the nullable topic id is
// written as `NULL` when the settings carry `nil`, which a patch that wrote zero for it fires on; and
// that the account's row is deleted with the account, which a patch that dropped the cascade fires on.
import Foundation
import SQLKit
import Testing
@testable import RivuletCore

@Suite struct IntegrationRepositoryTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test func anAccountWithoutARowAnswersTheColumnDefaults() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let userID = try await seedUser(connection)
                let settings = try await IntegrationRepository(connection).settings(userID: userID)
                #expect(settings == IntegrationSettings.defaults, "the column defaults: \(settings)")
            }
        }
    }

    @Test func everyFieldRoundTripsThroughTheWrite() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let userID = try await seedUser(connection)
                let repository = IntegrationRepository(connection)

                // Every field carries a value the column default is not, so the pin names the field
                // a patch that left it out of the statement would answer differently for.
                let settings = IntegrationSettings(
                    webhookEnabled: true, webhookURL: "https://hooks.example.com/a",
                    webhookSecret: String(repeating: "s", count: 64),
                    ntfyEnabled: true, ntfyURL: "https://ntfy.example.com", ntfyTopic: "alerts",
                    ntfyAPIToken: "ntfy-token", ntfyUsername: "ntfy-user", ntfyPassword: "ntfy-pass",
                    ntfyIconURL: "https://example.com/icon.png", ntfyInternalLinks: true,
                    appriseEnabled: true, appriseURL: "https://apprise.example.com",
                    appriseServicesURL: "telpush://user:token@host",
                    pushoverEnabled: true, pushoverUser: "po-user", pushoverToken: "po-token",
                    pushoverDevice: "phone", pushoverPrefix: "https://pushover.example.com",
                    telegramBotEnabled: true, telegramBotToken: "tg-token",
                    telegramBotChatID: "-100123", telegramBotTopicID: 42,
                    telegramBotDisableWebPagePreview: true, telegramBotDisableNotification: true,
                    telegramBotDisableButtons: true)
                try await repository.save(settings, userID: userID)

                let stored = try await repository.settings(userID: userID)
                #expect(stored == settings, "the row as the write left it: \(stored)")

                // The second run updates rather than inserting: the pin reads the row count.
                var updated = settings
                updated.ntfyTopic = "digests"
                updated.telegramBotTopicID = nil
                try await repository.save(updated, userID: userID)
                #expect(try await repository.settings(userID: userID) == updated,
                    "the second write updated the row, and the cleared topic id reads back nil")
                let rows = try await sqlDatabase(connection).raw("""
                    SELECT COUNT(*) AS count FROM integrations WHERE user_id = \(bind: userID)
                    """).first()
                #expect(try rows?.decode(column: "count", as: Int.self) == 1,
                    "the conflict clause updates the one row the account has")

                // The row belongs to the account the settings are read for: another account's row with
                // the same key cannot be reached through this read.
                let other = try await seedUser(connection, username: "bob")
                #expect(try await repository.settings(userID: other) == IntegrationSettings.defaults,
                    "the read answers this account's row, not the other account's")
            }
        }
    }

    @Test func theRowIsDeletedWithTheAccount() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let userID = try await seedUser(connection)
                let repository = IntegrationRepository(connection)
                try await repository.save(IntegrationSettings(ntfyTopic: "keep-me"), userID: userID)

                try await sqlDatabase(connection).raw("DELETE FROM users WHERE id = \(bind: userID)").run()
                let rows = try await sqlDatabase(connection).raw("""
                    SELECT COUNT(*) AS count FROM integrations WHERE user_id = \(bind: userID)
                    """).first()
                #expect(try rows?.decode(column: "count", as: Int.self) == 0,
                    "the cascade took the row with the account")
            }
        }
    }
}
