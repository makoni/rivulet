// The port's own command: Miniflux has no per-feed retention setting, so there is no `rivulet
// retention` there to match; what these pins read is the port's own rule, recorded in
// `docs/parity.md`.

import ConsoleKit
import Fluent
import Foundation
import SQLKit
import Testing
import RivuletApp
@testable import RivuletCore

/// `rivulet retention` over a temp database through the in-process command entry point: what the run
/// leaves on the row and what it reports.
///
/// What these pins can fail on, each checked by patching the rule and reverting: that the values the
/// command reads are the ones it writes, and that each flag writes only its own column, on values the
/// pin gives apart; that the word `default` clears the stored value rather than writing the word;
/// that a run with neither option reports the values without writing anything, read through the stamp
/// a write would have left; that a value the command cannot read fails before anything is written, on
/// an input that carries a second value the run could have written; that the row is read through the
/// account, on the url both accounts have, and that a url this account has no row for is reported
/// rather than answered as an empty run.
///
/// The rows are read back through SQL, so a pin is not satisfied by the write it is testing.
@Suite struct FeedRetentionCommandTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    // MARK: - Pins

    @Test func theCommandWritesTheValuesItReadsToItsOwnColumn() async throws {
        try await withRun(accounts: ["alice"], seed: [("alice", "https://example.com/feed", nil, nil)],
            arguments: ["retention", "https://example.com/feed", "--user", "alice",
                "--read-days", "30", "--unread-days", "45"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")

            // The two values are given apart, so a patch that wrote one flag's value to both columns,
            // or to the wrong column, answers a row the pin can tell apart.
            #expect(row.readDays == 30, "the value the read flag names: \(row)")
            #expect(row.unreadDays == 45, "the value the unread flag names: \(row)")
            #expect(outcome.output.contains("read 30 days") && outcome.output.contains("unread 45 days"),
                "the run reports the values it wrote: \(outcome.output)")
            #expect(!outcome.output.contains("/feed"))
            #expect(outcome.output.contains("https://example.com") && outcome.output.contains("alice"),
                "the run names the account and the row it wrote: \(outcome.output)")
        }
    }

    @Test func theWordDefaultClearsAStoredValue() async throws {
        try await withRun(accounts: ["alice"], seed: [("alice", "https://example.com/feed", 30, 60)],
            arguments: ["retention", "https://example.com/feed", "--user", "alice",
                "--read-days", "default"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")

            // A patch that wrote the word instead of clearing the column answers the word here. The
            // column no flag names is the other half: the run must leave it as the pin stored it.
            #expect(row.readDays == nil, "the word default clears the stored value: \(row)")
            #expect(row.unreadDays == 60, "the column no flag names is left alone: \(row)")
            #expect(outcome.output.contains("read default"),
                "the run reports the value it cleared: \(outcome.output)")
        }
    }

    @Test func theWordNeverStoresANegativeAgeAndIsReportedAsNever() async throws {
        // The command line cannot carry a negative number: ConsoleKit reads `-1` as an option and
        // answers "Input not recognized", so the word is the only way to say "never" there. A patch
        // that read the word as an error, stored zero (which clamps to a day and archives), or printed
        // the stored value as "-1 days" answers differently here.
        try await withRun(accounts: ["alice"], seed: [("alice", "https://example.com/feed", 30, nil)],
            arguments: ["retention", "https://example.com/feed", "--user", "alice",
                "--read-days", "never"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect((row.readDays ?? 0) < 0, "a negative age, which the pass reads as never: \(row)")
            #expect(row.unreadDays == nil, "the column no flag names is left alone: \(row)")
            #expect(outcome.output.contains("read never, unread default"),
                "the run reports the stored value as the word: \(outcome.output)")
        }
    }

    @Test func aRunWithNeitherOptionReportsTheValuesWithoutWriting() async throws {
        try await withRun(accounts: ["alice"], seed: [("alice", "https://example.com/feed", 10, 20)],
            arguments: ["retention", "https://example.com/feed", "--user", "alice"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")

            // The stamp is the part a pin can read here: a run that wrote the row it was only asked to
            // show would have stamped it, so the values alone could not tell the two runs apart.
            #expect(row.readDays == 10 && row.unreadDays == 20, "the values as the pin stored them: \(row)")
            #expect(row.updatedAt == row.stamp, "the run that writes nothing leaves the stamp alone: \(row)")
            #expect(outcome.output.contains("read 10 days") && outcome.output.contains("unread 20 days"),
                "the run reports the values it read: \(outcome.output)")
        }
    }

    @Test func aValueTheCommandCannotReadFailsBeforeAnythingIsWritten() async throws {
        try await withRun(accounts: ["alice"], seed: [("alice", "https://example.com/feed", 10, 20)],
            arguments: ["retention", "https://example.com/feed", "--user", "alice",
                "--read-days", "abc", "--unread-days", "5"]) { outcome, rows in
            #expect(outcome.failed, "a value the command cannot read: \(outcome.output)")
            #expect(outcome.message.contains("invalid --read-days value: abc (expected a number of days, never or default)"),
                "the message: \(outcome.message)")

            // The input carries a value the command could have read, so a patch that wrote before it
            // checked the other one is the patch this pin can fail on.
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.readDays == 10 && row.unreadDays == 20, "nothing was written: \(row)")
            #expect(row.updatedAt == row.stamp, "a run that fails writes nothing: \(row)")
        }
    }

    @Test func theRowTheCommandWritesIsTheRowTheAccountHas() async throws {
        try await withRun(accounts: ["alice", "bob"],
            seed: [("alice", "https://shared.example/feed", 10, 10),
                   ("bob", "https://shared.example/feed", 20, 20)],
            arguments: ["retention", "https://shared.example/feed", "--user", "bob",
                "--read-days", "7"]) { outcome, rows in
            #expect(!outcome.failed, "the run: \(outcome.output)")
            #expect(rows.count == 2, "the two rows the pin seeded: \(rows)")

            // Both accounts have the url, so a patch that read the url alone answered the row it found
            // first, which is the row this pin expects to stay.
            let alice = try #require(rows.first { $0.account == "alice" })
            let bob = try #require(rows.first { $0.account == "bob" })
            #expect(bob.readDays == 7, "the row of the account named is the row written: \(bob)")
            #expect(alice.readDays == 10 && alice.updatedAt == alice.stamp,
                "the row of the other account with the same url is not written: \(alice)")
        }
    }

    @Test func theCommandReportsWhenTheAccountHasNoRowWithThatUrl() async throws {
        try await withRun(accounts: ["alice", "bob"], seed: [("bob", "https://bob.example/feed", 5, 5)],
            arguments: ["retention", "https://bob.example/feed", "--user", "alice"]) { outcome, rows in
            #expect(outcome.failed, "a url the account has no row for: \(outcome.output)")
            #expect(outcome.message.contains(ruleName(FeedValidationRule.feedNotFound)),
                "the message: \(outcome.message)")

            // A run that answered the row of the other account would have written it, and the stamp is
            // what the pin reads.
            let row = try #require(rows.first, "the row the pin seeded: \(rows)")
            #expect(row.readDays == 5 && row.unreadDays == 5, "nothing was written: \(row)")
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
        let readDays: Int?
        let unreadDays: Int?
        let stamp: Int
        let updatedAt: Int
    }

    /// Seeds `accounts` and the rows each pin names, runs the command once with `arguments`, and hands
    /// the body the outcome of that run with the rows read back after it.
    private func withRun(accounts: [String], seed: [(owner: String, url: String, readDays: Int?,
        unreadDays: Int?)], arguments: [String],
        _ body: (RunOutcome, [FeedRow]) async throws -> Void) async throws {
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
                            UPDATE feeds SET archive_read_days = \(bind: row.readDays),
                                archive_unread_days = \(bind: row.unreadDays),
                                created_at = \(bind: stamp), updated_at = \(bind: stamp)
                            WHERE id = \(bind: feedID)
                            """).run()
                    }
                }
            }

            let console = TestConsole()
            var failed = false
            var message = ""
            do {
                try await RivuletCLI.run(console: console, environment: ["DATABASE_URL": database.path],
                    arguments: ["rivulet"] + arguments)
            } catch {
                failed = true
                message = String(describing: error)
            }

            let rows = try await storage.withConnection { connection in
                try await Self.readFeeds(connection)
            }
            try await body(RunOutcome(output: console.output, failed: failed, message: message), rows)
        }
    }

    private static func readFeeds(_ connection: any Database) async throws -> [FeedRow] {
        let sql = try sqlDatabase(connection)
        return try await sql.raw("""
            SELECT f.id, f.user_id, u.username, f.url, f.archive_read_days, f.archive_unread_days,
                f.created_at, f.updated_at
            FROM feeds f JOIN users u ON u.id = f.user_id
            ORDER BY f.id
            """).all().map { row in
            try FeedRow(id: row.decode(column: "id", as: Int.self),
                userID: try row.decode(column: "user_id", as: Int.self),
                account: try row.decode(column: "username", as: String.self),
                url: try row.decode(column: "url", as: String.self),
                readDays: try optionalInt(row, column: "archive_read_days"),
                unreadDays: try optionalInt(row, column: "archive_unread_days"),
                stamp: try row.decode(column: "created_at", as: Int.self),
                updatedAt: try row.decode(column: "updated_at", as: Int.self))
        }
    }

    /// A nullable integer column, read as it stands in the row.
    private static func optionalInt(_ row: any SQLRow, column: String) throws -> Int? {
        try row.decodeNil(column: column) ? nil : row.decode(column: column, as: Int.self)
    }

    /// The name the command writes for a rule, which is what the pins read.
    private func ruleName(_ rule: FeedValidationRule) -> String { rule.rawValue }
}
