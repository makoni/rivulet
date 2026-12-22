// `rivulet feed-notifications` over a temp database through the in-process command entry point: what
// the run leaves on the row and what it reports. Miniflux stores these per-feed values on its feeds
// table but reaches them through its web form, so the command line, its flags, and the line it prints
// are the port's own, recorded in `docs/parity.md`; what is ported is that the row's own value wins
// over the account's settings and that the empty string is the value that means "the account applies".
//
// What these pins can fail on, each checked by patching the rule and reverting: that the values the
// command reads are the ones it writes, and that each flag writes only its own column, on values the
// pin gives apart; that the word `default` clears the stored text rather than writing the word, which
// is also what the run prints for a text field the row has nothing for; that the words `lowest` and
// `low` store the negative priorities the command line cannot carry (ConsoleKit reads `-2` as an
// option), that those words belong to `--pushover-priority` alone, and that a negative is reported as
// the word; that a run with no flag reports the values without writing anything, read through the
// stamp a write would have left; that a value the command cannot read fails before anything is
// written, on an input that carries a second value the run could have written; that the row is read
// through the account, on the url both accounts have, and that a url this account has no row for is
// reported rather than answered as an empty run.
//
// The rows are read back through SQL, so a pin is not satisfied by the write it is testing.

import ConsoleKit
import Fluent
import Foundation
import SQLKit
import Testing
import RivuletApp
@testable import RivuletCore

@Suite struct FeedNotificationsCommandTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    // MARK: - Pins

    @Test func theCommandWritesTheValuesItReadsToTheirOwnColumns() async throws {
        // Every flag names a value the column default is not, so a patch that wrote one flag's value
        // to another column, or wrote a flag it was not given, answers a row the pin can tell apart.
        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed")],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--webhook-url", "https://hooks.example.com/hook", "--ntfy", "on",
                "--ntfy-topic", "digests", "--ntfy-priority", "4", "--pushover", "on",
                "--pushover-priority", "5", "--apprise-service-urls", "telpush://user:token@host"]) {
            outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.webhookURL == "https://hooks.example.com/hook", "the url the flag names: \(row)")
            #expect(row.ntfyEnabled == true, "the ntfy flag: \(row)")
            #expect(row.ntfyTopic == "digests", "the topic the flag names: \(row)")
            #expect(row.ntfyPriority == 4, "the priority the flag names: \(row)")
            #expect(row.pushoverEnabled == true, "the pushover flag: \(row)")
            #expect(row.pushoverPriority == 5, "the priority the other flag names: \(row)")
            #expect(row.appriseURLs == "telpush://user:token@host", "the services the flag names: \(row)")
            #expect(outcome.output.contains("https://example.com") && outcome.output.contains("alice"),
                "the run names the account and the row it wrote: \(outcome.output)")
            for value in [row.webhookURL, row.ntfyTopic, row.appriseURLs] {
                #expect(!outcome.output.contains(value))
            }
            #expect(outcome.output.contains("webhook set, "
                + "ntfy on (topic set, priority 4), pushover on (priority 5), "
                + "apprise set"),
                "the run reports override presence and priorities: \(outcome.output)")
        }
    }

    @Test func hiddenOverridesOnlyChangeTheSelectedAccount() async throws {
        let url = "https://example.com/private-feed"
        let inputs = ["https://example.com/private-hook", "private-topic", "telpush://user:private-key@host"]
        try await withRun(accounts: ["alice", "bob"], seed: [
            seedRow(owner: "alice", url: url), seedRow(owner: "bob", url: url, ntfyTopic: "private-bob")
        ], arguments: ["feed-notifications", url, "--user", "alice", "--prompt"], inputs: inputs) { outcome, rows in
            #expect(!outcome.failed)
            let alice = try #require(rows.first { $0.account == "alice" })
            #expect([alice.webhookURL, alice.ntfyTopic, alice.appriseURLs] == inputs)
            let bob = try #require(rows.first { $0.account == "bob" })
            #expect(bob.ntfyTopic == "private-bob")
            #expect(bob.updatedAt == bob.stamp)
            #expect(!outcome.output.contains("private-"))
        }
    }

    @Test func hiddenOverridesCanKeepOrClearStoredValues() async throws {
        let url = "https://example.com/feed"
        try await withRun(accounts: ["alice"], seed: [
            seedRow(owner: "alice", url: url, webhookURL: "private-hook", ntfyTopic: "private-topic")
        ], arguments: ["feed-notifications", url, "--user", "alice", "--prompt", "--ntfy", "on"],
            inputs: ["", "default", ""]) { outcome, rows in
            #expect(!outcome.failed)
            let row = try #require(rows.first)
            #expect(row.webhookURL == "private-hook")
            #expect(row.ntfyTopic.isEmpty && row.ntfyEnabled)
            #expect(!outcome.output.contains("private-"))
        }
    }

    @Test func conflictingInputsFailBeforeWriting() async throws {
        let url = "https://example.com/feed"
        try await withRun(accounts: ["alice"], seed: [seedRow(owner: "alice", url: url)],
            arguments: ["feed-notifications", url, "--user", "alice", "--prompt", "--ntfy-topic", "private-topic"]) {
            outcome, rows in
            #expect(outcome.failed && outcome.message.contains("--prompt"))
            #expect(!outcome.message.contains("private-topic"))
            let row = try #require(rows.first)
            #expect(row.updatedAt == row.stamp && row.ntfyTopic.isEmpty)
        }
    }

    @Test func theWordDefaultClearsAStoredText() async throws {
        // A patch that wrote the word instead of clearing the column answers the word here. The columns
        // no flag names are the other half: the run must leave them as the pin stored them.
        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed", ntfyTopic: "digests",
                ntfyPriority: 4)],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--ntfy-topic", "default"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.ntfyTopic == "", "the word default clears the stored text: \(row)")
            #expect(row.ntfyPriority == 4, "the column no flag names is left alone: \(row)")
            #expect(row.ntfyEnabled == false, "the flag the run was not given is left alone: \(row)")
            #expect(outcome.output.contains("ntfy off (topic default, priority 4)"),
                "the run reports the value it cleared and the stored value as it stands: \(outcome.output)")
        }
    }

    @Test func theWordDefaultClearsTheWebhookUrlAndTheAppriseServices() async throws {
        // The two other text flags read the word the same way: a patch that wrote the word for either
        // answers it here.
        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed",
                webhookURL: "https://hooks.example.com/stored", appriseURLs: "mailto://stored")],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--webhook-url", "default", "--apprise-service-urls", "default"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.webhookURL == "", "the word default clears the webhook url: \(row)")
            #expect(row.appriseURLs == "", "the word default clears the Apprise services: \(row)")
        }
    }

    @Test func theWordsLowestAndLowStoreTheNegativePushoverPriorities() async throws {
        // The command line cannot carry a negative number: ConsoleKit reads `-2` as an option, so the
        // words are the only way to say those priorities. The words belong to the Pushover priority
        // alone, because the reference's ntfy priorities are not negative.
        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed", pushoverPriority: 0)],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--pushover-priority", "lowest"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.pushoverPriority == -2, "the priority the word stores: \(row)")
            #expect(outcome.output.contains("pushover off (priority lowest)"),
                "the run reports the negative as the word: \(outcome.output)")
        }

        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed")],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--pushover-priority", "low"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.pushoverPriority == -1, "the other word stores the other priority: \(row)")
            #expect(outcome.output.contains("pushover off (priority low)"),
                "the run reports it as the word: \(outcome.output)")
        }

        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed", ntfyPriority: 3)],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--ntfy-priority", "low"]) { outcome, rows in
            #expect(outcome.failed, "the words name the Pushover priority alone: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.ntfyPriority == 3, "nothing was written: \(row)")
            #expect(row.updatedAt == row.stamp, "a run that fails writes nothing: \(row)")
        }
    }

    @Test func aRunWithNoFlagReportsTheValuesWithoutWriting() async throws {
        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed", ntfyEnabled: true,
                ntfyTopic: "digests", ntfyPriority: 4, pushoverPriority: -1)],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice"]) {
            outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")

            // The stamp is the part a pin can read here: a run that wrote the row it was only asked to
            // show would have stamped it, so the values alone could not tell the two runs apart.
            #expect(row.ntfyEnabled == true && row.ntfyTopic == "digests" && row.ntfyPriority == 4,
                "the values as the pin stored them: \(row)")
            #expect(row.updatedAt == row.stamp, "the run that writes nothing leaves the stamp alone: \(row)")
            // The empty text fields are the account's values applying, which the line names as default.
            #expect(outcome.output.contains("webhook default, ntfy on (topic set, priority 4), "
                + "pushover off (priority low), apprise default"),
                "the run reports the values it read, the empty ones as the word: \(outcome.output)")
        }
    }

    @Test func aFlagValueTheCommandCannotReadFailsBeforeAnythingIsWritten() async throws {
        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed", ntfyTopic: "digests",
                ntfyPriority: 3)],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--ntfy", "maybe", "--ntfy-topic", "other"]) { outcome, rows in
            #expect(outcome.failed, "a flag the command cannot read: \(outcome.output)")
            #expect(outcome.message.contains("invalid --ntfy value: maybe (expected on or off)"),
                "the message: \(outcome.message)")

            // The input carries a value the command could have written, so a patch that wrote before it
            // checked the other one is the patch this pin can fail on.
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.ntfyTopic == "digests" && row.ntfyEnabled == false, "nothing was written: \(row)")
            #expect(row.updatedAt == row.stamp, "a run that fails writes nothing: \(row)")
        }

        try await withRun(accounts: ["alice"],
            seed: [seedRow(owner: "alice", url: "https://example.com/feed", ntfyPriority: 3)],
            arguments: ["feed-notifications", "https://example.com/feed", "--user", "alice",
                "--ntfy-priority", "abc", "--ntfy", "on"]) { outcome, rows in
            #expect(outcome.failed, "a priority the command cannot read: \(outcome.output)")
            #expect(outcome.message.contains("invalid --ntfy-priority value: abc (expected an integer)"),
                "the message: \(outcome.message)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.ntfyPriority == 3 && row.ntfyEnabled == false, "nothing was written: \(row)")
            #expect(row.updatedAt == row.stamp, "a run that fails writes nothing: \(row)")
        }
    }

    @Test func theRowTheCommandWritesIsTheRowTheAccountHas() async throws {
        try await withRun(accounts: ["alice", "bob"],
            seed: [seedRow(owner: "alice", url: "https://shared.example/feed", ntfyTopic: "a"),
                   seedRow(owner: "bob", url: "https://shared.example/feed", ntfyTopic: "b")],
            arguments: ["feed-notifications", "https://shared.example/feed", "--user", "bob",
                "--ntfy-topic", "written"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            #expect(rows.count == 2, "the two rows the pin seeded: \(rows)")

            // Both accounts have the url, so a patch that read the url alone answered the row it found
            // first, which is the row this pin expects to stay.
            let alice = try #require(rows.first { $0.account == "alice" })
            let bob = try #require(rows.first { $0.account == "bob" })
            #expect(bob.ntfyTopic == "written", "the row of the account named is the row written: \(bob)")
            #expect(alice.ntfyTopic == "a" && alice.updatedAt == alice.stamp,
                "the row of the other account with the same url is not written: \(alice)")
        }
    }

    @Test func theCommandReportsWhenTheAccountHasNoRowWithThatUrl() async throws {
        try await withRun(accounts: ["alice", "bob"],
            seed: [seedRow(owner: "bob", url: "https://bob.example/feed", ntfyTopic: "b")],
            arguments: ["feed-notifications", "https://bob.example/feed", "--user", "alice",
                "--ntfy", "on"]) { outcome, rows in
            #expect(outcome.failed, "a url the account has no row for: \(outcome.output)")
            #expect(outcome.message.contains(ruleName(FeedValidationRule.feedNotFound)),
                "the message: \(outcome.message)")

            // A run that answered the row of the other account would have written it, and the stamp is
            // what the pin reads.
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.ntfyTopic == "b" && row.ntfyEnabled == false, "nothing was written: \(row)")
            #expect(row.updatedAt == row.stamp, "a run that fails writes nothing: \(row)")
        }
    }

    // MARK: - Setup

    private struct RunOutcome: Sendable {
        let output: String
        let failed: Bool
        let message: String
    }

    /// A feed row read back through SQL, with the account that owns it and the stamp the seed left.
    private struct FeedRow: Sendable {
        let id: Int
        let userID: Int
        let account: String
        let url: String
        let webhookURL: String
        let ntfyEnabled: Bool
        let ntfyPriority: Int
        let ntfyTopic: String
        let pushoverEnabled: Bool
        let pushoverPriority: Int
        let appriseURLs: String
        let stamp: Int
        let updatedAt: Int
    }

    /// A seeded row: the values the pin names, the others at the column defaults, so the pins read
    /// apart the values the command could have written and the ones it must leave alone.
    private func seedRow(owner: String, url: String, webhookURL: String = "", ntfyEnabled: Bool = false,
        ntfyTopic: String = "", ntfyPriority: Int = 3, pushoverEnabled: Bool = false,
        pushoverPriority: Int = 0, appriseURLs: String = "") -> SeedRow {
        SeedRow(owner: owner, url: url, webhookURL: webhookURL, ntfyEnabled: ntfyEnabled,
            ntfyPriority: ntfyPriority, ntfyTopic: ntfyTopic, pushoverEnabled: pushoverEnabled,
            pushoverPriority: pushoverPriority, appriseURLs: appriseURLs)
    }

    private struct SeedRow: Sendable {
        let owner: String
        let url: String
        let webhookURL: String
        let ntfyEnabled: Bool
        let ntfyPriority: Int
        let ntfyTopic: String
        let pushoverEnabled: Bool
        let pushoverPriority: Int
        let appriseURLs: String
    }

    /// Seeds `accounts` and the rows each pin names, runs `rivulet feed-notifications` once with
    /// `arguments`, and hands the body the outcome of that run with the rows read back after it.
    private func withRun(accounts: [String], seed: [SeedRow], arguments: [String],
        inputs: [String] = [], _ body: (RunOutcome, [FeedRow]) async throws -> Void) async throws {
        try await withMigratedStorage { database, storage in
            let stamp = 1_700_000_000
            try await storage.withConnection { connection in
                for name in accounts {
                    let userID = try await seedUser(connection, username: name)
                    let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
                    for row in seed where row.owner == name {
                        let feedID = try await seedFeed(connection, userID: userID, categoryID: categoryID,
                            url: row.url)
                        try await sqlDatabase(connection).raw("""
                            UPDATE feeds SET webhook_url = \(bind: row.webhookURL),
                                ntfy_enabled = \(bind: row.ntfyEnabled),
                                ntfy_priority = \(bind: row.ntfyPriority),
                                ntfy_topic = \(bind: row.ntfyTopic),
                                pushover_enabled = \(bind: row.pushoverEnabled),
                                pushover_priority = \(bind: row.pushoverPriority),
                                apprise_service_urls = \(bind: row.appriseURLs),
                                created_at = \(bind: stamp), updated_at = \(bind: stamp)
                            WHERE id = \(bind: feedID)
                            """).run()
                    }
                }
            }

            let console = TestConsole()
            for input in inputs { console.pushInput(input) }
            var failed = false
            var message = ""
            do {
                try await RivuletCLI.run(console: console, environment: ["DATABASE_URL": database.path],
                    arguments: ["rivulet"] + arguments)
            } catch {
                failed = true
                message = String(describing: error)
            }

            if !inputs.isEmpty { #expect(console.secureReads == [true, true, true]) }
            let rows = try await storage.withConnection { connection in
                try await Self.readFeeds(connection)
            }
            try await body(RunOutcome(output: console.output, failed: failed, message: message), rows)
        }
    }

    private static func readFeeds(_ connection: any Database) async throws -> [FeedRow] {
        let sql = try sqlDatabase(connection)
        return try await sql.raw("""
            SELECT f.id, f.user_id, u.username, f.url, f.webhook_url, f.ntfy_enabled,
                f.ntfy_priority, f.ntfy_topic, f.pushover_enabled, f.pushover_priority,
                f.apprise_service_urls, f.created_at, f.updated_at
            FROM feeds f JOIN users u ON u.id = f.user_id
            ORDER BY f.id
            """).all().map { row in
            try FeedRow(id: row.decode(column: "id", as: Int.self),
                userID: try row.decode(column: "user_id", as: Int.self),
                account: try row.decode(column: "username", as: String.self),
                url: try row.decode(column: "url", as: String.self),
                webhookURL: try row.decode(column: "webhook_url", as: String.self),
                ntfyEnabled: try row.decode(column: "ntfy_enabled", as: Bool.self),
                ntfyPriority: try row.decode(column: "ntfy_priority", as: Int.self),
                ntfyTopic: try row.decode(column: "ntfy_topic", as: String.self),
                pushoverEnabled: try row.decode(column: "pushover_enabled", as: Bool.self),
                pushoverPriority: try row.decode(column: "pushover_priority", as: Int.self),
                appriseURLs: try row.decode(column: "apprise_service_urls", as: String.self),
                stamp: try row.decode(column: "created_at", as: Int.self),
                updatedAt: try row.decode(column: "updated_at", as: Int.self))
        }
    }

    /// The name the command writes for a rule, which is what the pins read.
    private func ruleName(_ rule: FeedValidationRule) -> String { rule.rawValue }
}
