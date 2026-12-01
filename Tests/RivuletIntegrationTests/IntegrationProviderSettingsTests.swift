// `rivulet integration-credentials --provider`: read one provider's fields from the console,
// resolve them against the stored settings, write the row, print what was written. The reference has
// this path only as its web form (`internal/ui/integration_update.go`), so the prompts, their order,
// and the wording of the lines and failures are the port's own; what is ported is what that handler
// does with the values it is given — the webhook rule (its lines 64-74). The reference's form posts
// every field, so a blank submission clears its column there; "blank keeps, dash clears" is the
// port's own, as the command line reads blank as "not given". What these pins can fail on, each checked by patching the rule and reverting: the
// field is written to the column its prompt names, which a patch that wrote one field to another
// column fails on, because every input carries a value the stored one is not; the order the prompts
// run in, read through the values they answer and through the flag of each read; the four fields the
// port reads as secure input (its own choice: the reference's form shows them as text fields) — the
// ntfy api token, the ntfy password, the Pushover token and the Telegram bot token — which a patch that read a name or a url as secure input fails on, because the
// console records the flag of every read; the webhook rule, which pins for each of its four branches
// fail on a patch that reads the flag alone: a run with no url turns the flag off and clears the
// secret, a run with a url and no stored secret writes a 64-character lowercase hex, an already-set
// secret is kept, and a disabled run clears the url and the secret; the rule that a blank read keeps
// what the row holds and a dash clears the text field, which a patch that wrote the blank read fails
// on, and the nullable topic id, which a patch that stored the blank read as the empty string rather
// than as null fails on; that an unparsable flag or topic id ends the run before anything is written,
// which a patch that wrote before it checked fails; that an unknown provider ends the run before any
// prompt, which a patch that prompts first fails on the recorded reads; and the two printed lines,
// which are the port's own wording pinned as written. The existing pins for the run without
// `--provider` are `IntegrationCredentialsTests`, which this command must not change.

import ConsoleKit
import Foundation
import SQLKit
import Testing
import RivuletApp
@testable import RivuletCore

@Suite struct IntegrationProviderSettingsTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    // MARK: - Pins

    @Test func anUnknownProviderEndsTheRunBeforeAnyPrompt() async throws {
        try await withRun(provider: "telegramx", inputs: ["bob"], seed: "bob") { outcome in
            #expect(outcome.failed, "a provider the command has no prompts for: \(outcome.output)")
            #expect(outcome.message == "unknown provider: telegramx (expected webhook, ntfy, apprise, pushover or telegram)",
                "the message: \(outcome.message)")
            #expect(outcome.secureReads.isEmpty, "the run ended before any prompt: \(outcome.secureReads)")
            #expect(outcome.settings == nil, "no row was written: \(outcome.settings)")
        }
    }

    @Test func theWebhookRunWritesTheValuesItReadAndGeneratesTheSecretWhenNoneIsStored() async throws {
        try await withRun(provider: "webhook", inputs: ["bob", "yes", "https://hooks.example.com/hook"],
            seed: "bob") { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings, "the row the command wrote")
            #expect(stored.webhookEnabled == true, "the flag as read: \(stored)")
            #expect(stored.webhookURL == "https://hooks.example.com/hook", "the url as read: \(stored)")
            // `isLowercase` is false for digits, so lowercase-hex is read as hex with no uppercase.
            #expect(stored.webhookSecret.count == 64 && stored.webhookSecret.allSatisfy(
                { $0.isHexDigit && !$0.isUppercase }), "the generated secret: \(stored.webhookSecret)")

            // The secret is not a prompt: three reads, none secure. A patch that prompted for the
            // secret and wrote what it read fails here on the count, and on the value.
            #expect(outcome.secureReads == [false, false, false], "the flag of each read: \(outcome.secureReads)")
            #expect(outcome.output.contains("Webhook secret: \(stored.webhookSecret)"),
                "the run prints the secret it generated: \(outcome.output)")
            #expect(outcome.output.contains("Saved webhook settings for bob."),
                "the run names what it saved: \(outcome.output)")
            let secretLine = try #require(outcome.output.range(of: "Webhook secret: "))
            let savedLine = try #require(outcome.output.range(of: "Saved webhook settings"))
            #expect(secretLine.lowerBound < savedLine.lowerBound,
                "the secret is printed before the saved line: \(outcome.output)")
        }
    }

    @Test func aProviderRunKeepsTheOtherProvidersSettings() async throws {
        // The run reads one provider's fields and writes the whole row, so every other provider's
        // values must come back as the row held them; a patch that wrote the others as their column
        // defaults answers the defaults here.
        let others = IntegrationSettings(ntfyEnabled: true, ntfyTopic: "kept-topic",
            ntfyPassword: "kept-password", appriseServicesURL: "mailto://kept",
            pushoverToken: "kept-token", telegramBotTopicID: 9)
        try await withRun(provider: "webhook", inputs: ["bob", "yes", "https://hooks.example.com/hook"],
            seed: "bob", seedSettings: others) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.ntfyEnabled == true && stored.ntfyTopic == "kept-topic"
                && stored.ntfyPassword == "kept-password", "the ntfy settings kept: \(stored)")
            #expect(stored.appriseServicesURL == "mailto://kept", "the Apprise settings kept: \(stored)")
            #expect(stored.pushoverToken == "kept-token", "the Pushover settings kept: \(stored)")
            #expect(stored.telegramBotTopicID == 9, "the Telegram settings kept: \(stored)")
        }
    }

    @Test func aBlankReadKeepsTheStoredTopicId() async throws {
        try await withRun(provider: "telegram", inputs: ["bob", "", "", "", ""], seed: "bob",
            seedSettings: IntegrationSettings(telegramBotTopicID: 7)) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.telegramBotTopicID == 7, "the blank read kept the stored topic id: \(stored)")
        }
    }

    @Test func anAlreadyStoredWebhookSecretIsKept() async throws {
        try await withRun(provider: "webhook", inputs: ["bob", "y", "https://hooks.example.com/hook"],
            seed: "bob", seedSettings: IntegrationSettings(webhookSecret: "kept-secret")) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.webhookSecret == "kept-secret",
                "the rule generates only when nothing is stored: \(stored)")
            #expect(outcome.output.contains("Webhook secret: kept-secret"),
                "the run prints what it stored: \(outcome.output)")
        }
    }

    @Test func anEnabledRunWithNoUrlTurnsTheFlagOffAndClearsTheSecret() async throws {
        // The reference's first branch: the flag was submitted on but no url was given, so the stored
        // row answers off and no secret. Every stored value here is one a patch that wrote the read
        // alone would answer differently.
        try await withRun(provider: "webhook", inputs: ["bob", "TRUE", ""], seed: "bob",
            seedSettings: IntegrationSettings(webhookEnabled: true, webhookSecret: "old-secret")) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.webhookEnabled == false, "the flag the rule turned off: \(stored)")
            #expect(stored.webhookURL == "", "the url stayed empty: \(stored)")
            #expect(stored.webhookSecret == "", "the rule cleared the stored secret: \(stored)")
        }
    }

    @Test func anEnabledRunThatClearsTheStoredUrlStoresNoUrl() async throws {
        // The reference merges the submitted (empty) url into the row before its rule reads it, so a
        // url cleared with the dash is gone from the row along with the flag and the secret.
        try await withRun(provider: "webhook", inputs: ["bob", "yes", "-"], seed: "bob",
            seedSettings: IntegrationSettings(webhookEnabled: true,
                webhookURL: "https://hooks.example.com/stored", webhookSecret: "old-secret")) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.webhookEnabled == false, "the flag the rule turned off: \(stored)")
            #expect(stored.webhookURL == "", "the cleared url: \(stored)")
            #expect(stored.webhookSecret == "", "the rule cleared the stored secret: \(stored)")
        }
    }

    @Test func aDisabledWebhookRunClearsTheUrlAndTheSecret() async throws {
        try await withRun(provider: "webhook", inputs: ["bob", "no", ""], seed: "bob",
            seedSettings: IntegrationSettings(webhookEnabled: true,
                webhookURL: "https://hooks.example.com/stored", webhookSecret: "old-secret")) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.webhookEnabled == false, "the flag as read: \(stored)")
            #expect(stored.webhookURL == "", "the rule cleared the stored url: \(stored)")
            #expect(stored.webhookSecret == "", "the rule cleared the stored secret: \(stored)")
        }
    }

    @Test func theNtfyRunWritesEachFieldToTheColumnItsPromptNames() async throws {
        try await withRun(provider: "ntfy", inputs: ["bob", "yes", "https://ntfy.example", "digests",
            "tok123", "user1", "pass2", "https://icon.example", "n"], seed: "bob") { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.ntfyEnabled == true, "the flag as read: \(stored)")
            #expect(stored.ntfyURL == "https://ntfy.example", "the url as read: \(stored)")
            #expect(stored.ntfyTopic == "digests", "the topic as read: \(stored)")
            #expect(stored.ntfyAPIToken == "tok123", "the api token as read: \(stored)")
            #expect(stored.ntfyUsername == "user1", "the username as read: \(stored)")
            #expect(stored.ntfyPassword == "pass2", "the password as read: \(stored)")
            #expect(stored.ntfyIconURL == "https://icon.example", "the icon url as read: \(stored)")
            #expect(stored.ntfyInternalLinks == false, "the flag as read: \(stored)")

            // The two secure reads are the api token and the password, at the positions the column
            // order puts them: a patch that read the topic as secure input fails on the pattern.
            #expect(outcome.secureReads == [false, false, false, false, true, false, true, false, false],
                "the flag of each read, in the order the command made them: \(outcome.secureReads)")
            #expect(outcome.output.contains("Saved ntfy settings for bob."),
                "the run names what it saved: \(outcome.output)")
        }
    }

    @Test func theAppriseRunWritesEachFieldToTheColumnItsPromptNames() async throws {
        try await withRun(provider: "apprise", inputs: ["bob", "1", "https://api.example",
            "telpush://user:token@host"], seed: "bob") { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.appriseEnabled == true, "the flag as read: \(stored)")
            #expect(stored.appriseURL == "https://api.example", "the url as read: \(stored)")
            #expect(stored.appriseServicesURL == "telpush://user:token@host", "the services as read: \(stored)")
            #expect(outcome.secureReads == [false, false, false, false],
                "no apprise field is read as secure input: \(outcome.secureReads)")
            #expect(outcome.output.contains("Saved apprise settings for bob."),
                "the run names what it saved: \(outcome.output)")
        }
    }

    @Test func thePushoverRunWritesEachFieldToTheColumnItsPromptNames() async throws {
        try await withRun(provider: "pushover", inputs: ["bob", "Y", "userkey", "tokenvalue", "all",
            "true"], seed: "bob") { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.pushoverEnabled == true, "the flag as read: \(stored)")
            #expect(stored.pushoverUser == "userkey", "the user as read: \(stored)")
            #expect(stored.pushoverToken == "tokenvalue", "the token as read: \(stored)")
            #expect(stored.pushoverDevice == "all", "the device as read: \(stored)")
            #expect(stored.pushoverPrefix == "true", "the prefix is a text field, not a flag: \(stored)")
            #expect(outcome.secureReads == [false, false, false, true, false, false],
                "the token is the only secure read: \(outcome.secureReads)")
            #expect(outcome.output.contains("Saved pushover settings for bob."),
                "the run names what it saved: \(outcome.output)")
        }
    }

    @Test func theTelegramRunWritesEachFieldToTheColumnItsPromptNames() async throws {
        try await withRun(provider: "telegram", inputs: ["bob", "True", "bottoken", "chat123", "42",
            "false", "1", "n"], seed: "bob") { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.telegramBotEnabled == true, "the flag as read: \(stored)")
            #expect(stored.telegramBotToken == "bottoken", "the token as read: \(stored)")
            #expect(stored.telegramBotChatID == "chat123", "the chat id as read: \(stored)")
            #expect(stored.telegramBotTopicID == 42, "the topic id as the integer it reads: \(stored)")
            #expect(stored.telegramBotDisableWebPagePreview == false, "the flag as read: \(stored)")
            #expect(stored.telegramBotDisableNotification == true, "the flag as read: \(stored)")
            #expect(stored.telegramBotDisableButtons == false, "the flag as read: \(stored)")
            #expect(outcome.secureReads == [false, false, true, false, false, false, false, false],
                "the bot token is the only secure read: \(outcome.secureReads)")
            #expect(outcome.output.contains("Saved telegram settings for bob."),
                "the run names what it saved: \(outcome.output)")
        }
    }

    @Test func aBlankReadKeepsWhatTheRowHoldsAndADashClearsTheTextField() async throws {
        // Every stored ntfy value is one the column default is not, so the kept values and the one
        // cleared by the dash are three answers a patch that wrote the blank reads cannot make equal.
        try await withRun(provider: "ntfy", inputs: ["bob", "", "-", "", "", "", "", ""], seed: "bob",
            seedSettings: IntegrationSettings(ntfyEnabled: true, ntfyURL: "https://ntfy.example",
                ntfyTopic: "digests", ntfyAPIToken: "tok123", ntfyPassword: "pass2",
                ntfyInternalLinks: true)) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.ntfyEnabled == true, "the blank flag kept the stored flag: \(stored)")
            #expect(stored.ntfyURL == "", "the dash cleared the url: \(stored)")
            #expect(stored.ntfyTopic == "digests", "the blank read kept the stored topic: \(stored)")
            #expect(stored.ntfyAPIToken == "tok123", "the blank read kept the stored token: \(stored)")
            #expect(stored.ntfyPassword == "pass2", "the blank read kept the stored password: \(stored)")
            #expect(stored.ntfyInternalLinks == true, "the blank flag kept the stored flag: \(stored)")
        }
    }

    @Test func aDashOnTheTopicIdStoresNull() async throws {
        try await withRun(provider: "telegram", inputs: ["bob", "", "", "", "-"], seed: "bob",
            seedSettings: IntegrationSettings(telegramBotTopicID: 7)) { outcome in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let stored = try #require(outcome.settings)
            #expect(stored.telegramBotTopicID == nil,
                "the dash clears the nullable field to null, not to the empty string: \(stored)")
        }
    }

    @Test func anUnparsableFlagEndsTheRunBeforeWriting() async throws {
        try await withRun(provider: "telegram", inputs: ["bob", "maybe", "", "", ""], seed: "bob",
            seedSettings: IntegrationSettings(telegramBotEnabled: true, telegramBotTopicID: 7)) { outcome in
            #expect(outcome.failed, "a flag the command cannot read: \(outcome.output)")
            let stored = try #require(outcome.settings, "the row the pin seeded")
            #expect(stored.telegramBotEnabled == true, "nothing was written: \(stored)")
            #expect(stored.telegramBotTopicID == 7, "nothing was written: \(stored)")
        }
    }

    @Test func anUnparsableTopicIdEndsTheRunBeforeWriting() async throws {
        try await withRun(provider: "telegram", inputs: ["bob", "y", "", "", "abc"], seed: "bob",
            seedSettings: IntegrationSettings(telegramBotTopicID: 7)) { outcome in
            #expect(outcome.failed, "a topic id the command cannot read: \(outcome.output)")
            let stored = try #require(outcome.settings, "the row the pin seeded")
            #expect(stored.telegramBotEnabled == false, "nothing was written: \(stored)")
            #expect(stored.telegramBotTopicID == 7, "nothing was written: \(stored)")
        }
    }

    // MARK: - Setup

    /// One provider's settings read back through SQL, so the pins read the stored values through a
    /// path the run did not write through.
    private struct StoredSettings: Sendable, Equatable {
        let webhookEnabled: Bool
        let webhookURL: String
        let webhookSecret: String
        let ntfyEnabled: Bool
        let ntfyURL: String
        let ntfyTopic: String
        let ntfyAPIToken: String
        let ntfyUsername: String
        let ntfyPassword: String
        let ntfyIconURL: String
        let ntfyInternalLinks: Bool
        let appriseEnabled: Bool
        let appriseURL: String
        let appriseServicesURL: String
        let pushoverEnabled: Bool
        let pushoverUser: String
        let pushoverToken: String
        let pushoverDevice: String
        let pushoverPrefix: String
        let telegramBotEnabled: Bool
        let telegramBotToken: String
        let telegramBotChatID: String
        let telegramBotTopicID: Int?
        let telegramBotDisableWebPagePreview: Bool
        let telegramBotDisableNotification: Bool
        let telegramBotDisableButtons: Bool
    }

    private struct RunOutcome: Sendable {
        let output: String
        let failed: Bool
        let message: String
        let secureReads: [Bool]
        let settings: StoredSettings?
    }

    /// Seeds the account, optionally a settings row put in the database through SQL, runs
    /// `rivulet integration-credentials --provider` with the inputs the pin names against the
    /// migrated file, and hands the pins the outcome read back after the run.
    ///
    /// The setup connection is not held across the run: the command builds its own application, which
    /// the single pooled connection of the test storage cannot serve from inside a checkout of its own.
    private func withRun(provider: String, inputs: [String], seed: String,
        seedSettings: IntegrationSettings? = nil,
        _ body: (RunOutcome) async throws -> Void) async throws {
        try await withMigratedStorage { database, storage in
            let userID = try await storage.withConnection { connection -> Int in
                let sql = try sqlDatabase(connection)
                let row = try await sql.raw("""
                    INSERT INTO users (username, password_hash, is_admin, created_at, updated_at)
                    VALUES (\(bind: seed), \(bind: "seed-hash"), \(bind: 0),
                        \(bind: 1_000_000_000), \(bind: 1_000_000_000)) RETURNING id
                    """).first()
                let id = try #require(try row?.decode(column: "id", as: Int.self))
                if let seedSettings {
                    try await sql.raw("""
                        INSERT INTO integrations (user_id,
                            webhook_enabled, webhook_url, webhook_secret,
                            ntfy_enabled, ntfy_url, ntfy_topic, ntfy_api_token, ntfy_username,
                            ntfy_password, ntfy_icon_url, ntfy_internal_links,
                            apprise_enabled, apprise_url, apprise_services_url,
                            pushover_enabled, pushover_user, pushover_token, pushover_device,
                            pushover_prefix,
                            telegram_bot_enabled, telegram_bot_token, telegram_bot_chat_id,
                            telegram_bot_topic_id, telegram_bot_disable_web_page_preview,
                            telegram_bot_disable_notification, telegram_bot_disable_buttons)
                        VALUES (\(bind: id), \(bind: seedSettings.webhookEnabled),
                            \(bind: seedSettings.webhookURL), \(bind: seedSettings.webhookSecret),
                            \(bind: seedSettings.ntfyEnabled), \(bind: seedSettings.ntfyURL),
                            \(bind: seedSettings.ntfyTopic), \(bind: seedSettings.ntfyAPIToken),
                            \(bind: seedSettings.ntfyUsername), \(bind: seedSettings.ntfyPassword),
                            \(bind: seedSettings.ntfyIconURL), \(bind: seedSettings.ntfyInternalLinks),
                            \(bind: seedSettings.appriseEnabled), \(bind: seedSettings.appriseURL),
                            \(bind: seedSettings.appriseServicesURL),
                            \(bind: seedSettings.pushoverEnabled), \(bind: seedSettings.pushoverUser),
                            \(bind: seedSettings.pushoverToken), \(bind: seedSettings.pushoverDevice),
                            \(bind: seedSettings.pushoverPrefix),
                            \(bind: seedSettings.telegramBotEnabled),
                            \(bind: seedSettings.telegramBotToken), \(bind: seedSettings.telegramBotChatID),
                            \(bind: seedSettings.telegramBotTopicID),
                            \(bind: seedSettings.telegramBotDisableWebPagePreview),
                            \(bind: seedSettings.telegramBotDisableNotification),
                            \(bind: seedSettings.telegramBotDisableButtons))
                        """).run()
                }
                return id
            }

            let console = TestConsole()
            for input in inputs { console.pushInput(input) }
            var failed = false
            var message = ""
            do {
                try await RivuletCLI.run(console: console, environment: ["DATABASE_URL": database.path],
                    arguments: ["rivulet", "integration-credentials", "--provider", provider])
            } catch {
                failed = true
                message = String(describing: error)
            }

            let settings = try await storage.withConnection { connection -> StoredSettings? in
                let row = try await sqlDatabase(connection).raw("""
                    SELECT webhook_enabled, webhook_url, webhook_secret,
                        ntfy_enabled, ntfy_url, ntfy_topic, ntfy_api_token, ntfy_username,
                        ntfy_password, ntfy_icon_url, ntfy_internal_links,
                        apprise_enabled, apprise_url, apprise_services_url,
                        pushover_enabled, pushover_user, pushover_token, pushover_device,
                        pushover_prefix,
                        telegram_bot_enabled, telegram_bot_token, telegram_bot_chat_id,
                        telegram_bot_topic_id, telegram_bot_disable_web_page_preview,
                        telegram_bot_disable_notification, telegram_bot_disable_buttons
                    FROM integrations WHERE user_id = \(bind: userID)
                    """).first()
                guard let row else { return nil }
                return try StoredSettings(webhookEnabled: flag(row, "webhook_enabled"),
                    webhookURL: text(row, "webhook_url"), webhookSecret: text(row, "webhook_secret"),
                    ntfyEnabled: flag(row, "ntfy_enabled"), ntfyURL: text(row, "ntfy_url"),
                    ntfyTopic: text(row, "ntfy_topic"), ntfyAPIToken: text(row, "ntfy_api_token"),
                    ntfyUsername: text(row, "ntfy_username"), ntfyPassword: text(row, "ntfy_password"),
                    ntfyIconURL: text(row, "ntfy_icon_url"),
                    ntfyInternalLinks: flag(row, "ntfy_internal_links"),
                    appriseEnabled: flag(row, "apprise_enabled"), appriseURL: text(row, "apprise_url"),
                    appriseServicesURL: text(row, "apprise_services_url"),
                    pushoverEnabled: flag(row, "pushover_enabled"),
                    pushoverUser: text(row, "pushover_user"), pushoverToken: text(row, "pushover_token"),
                    pushoverDevice: text(row, "pushover_device"),
                    pushoverPrefix: text(row, "pushover_prefix"),
                    telegramBotEnabled: flag(row, "telegram_bot_enabled"),
                    telegramBotToken: text(row, "telegram_bot_token"),
                    telegramBotChatID: text(row, "telegram_bot_chat_id"),
                    telegramBotTopicID: try row.decodeNil(column: "telegram_bot_topic_id")
                        ? nil : row.decode(column: "telegram_bot_topic_id", as: Int.self),
                    telegramBotDisableWebPagePreview: flag(row, "telegram_bot_disable_web_page_preview"),
                    telegramBotDisableNotification: flag(row, "telegram_bot_disable_notification"),
                    telegramBotDisableButtons: flag(row, "telegram_bot_disable_buttons"))
            }
            try await body(RunOutcome(output: console.output, failed: failed, message: message,
                secureReads: console.secureReads, settings: settings))
        }
    }

    private func text(_ row: some SQLRow, _ column: String) throws -> String {
        try row.decode(column: column, as: String.self)
    }

    private func flag(_ row: some SQLRow, _ column: String) throws -> Bool {
        try row.decode(column: column, as: Bool.self)
    }
}
