import Fluent
import Foundation
import SQLKit
import Testing
import RivuletApp
@testable import RivuletCore

/// `rivulet remove-user <name>`: the port's own command over the reference's `RemoveUser`
/// (`internal/storage/user.go`), which is `DELETE FROM users WHERE id=$1` with the schema's
/// cascades removing the rest. The pins seed two accounts with a row in every table an account owns,
/// run the command against the file, and read every table back through SQL, so the cascade is read
/// on the connection the command used rather than on one the test configured.
///
/// What these pins can fail on, each checked by patching the rule and reverting: every row the
/// removed account owns goes with it — each table keyed on `user_id`, read from the schema rather
/// than listed by hand, the attachments through the entry, the tombstones through the feed, and the
/// rows of the full-text index through the delete trigger — which a session pragma that turns foreign
/// keys off fails, and so does a schema without the delete trigger; the other account keeps every
/// row, and a search as that account still answers its entry, which a patch that removes the wrong
/// row fails; the name is read as the account lookup reads it, which a patch that compares the
/// argument as given fails; and a name with no row ends the run with nothing removed, which a patch
/// that skips the guard fails.
///
/// What they cannot fail on: the wording of the line the run prints, which is the port's own, so the
/// pin reads the name carried on it; and the icons, which belong to no account. Nothing here sleeps
/// or polls.
@Suite struct RemoveUserTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test func removingAnAccountTakesEveryRowItOwnsAndLeavesTheOtherAccount() async throws {
        try await withAccounts { database, storage, alice, bob in
            let aliceBefore = try await ownedRows(storage, alice)
            let bobBefore = try await ownedRows(storage, bob)
            let bobRow = try await storedAccounts(storage).first { $0.id == bob.userID }

            // The seed wrote a row in every table the pin reads, so an empty read afterwards is the
            // cascade's work and not a table the seed never reached.
            #expect(Set(aliceBefore.keys).isSuperset(of: ["users", "integrations", "api_keys",
                "categories", "feeds", "entries", "enclosures", "entry_tombstones", "entries_fts"]),
                "the tables read: \(aliceBefore.keys.sorted())")
            #expect(aliceBefore.values.allSatisfy { $0 > 0 }, "alice before: \(aliceBefore)")
            #expect(bobBefore.values.allSatisfy { $0 > 0 }, "bob before: \(bobBefore)")

            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["remove-user", "ALICE"])
            #expect(!run.failed, "the run: \(run.output) \(String(describing: run.error))")
            #expect(run.output.contains("alice"), "the run names the account: \(run.output)")

            let left = try await ownedRows(storage, alice).filter { $0.value != 0 }
            #expect(left.isEmpty, "rows of the removed account still stored: \(left)")
            #expect(try await ownedRows(storage, bob) == bobBefore, "every row of the other account")
            #expect(try await storedAccounts(storage).first { $0.id == bob.userID } == bobRow,
                "and the other account's row as it was")

            try await storage.withConnection { connection in
                let found = try await EntryRepository(connection)
                    .listIDs(EntryQuery(userID: bob.userID, search: bob.term))
                #expect(found == [bob.entryID], "a search as the other account answers its entry")
                // FTS5's own check of the index against the entries table: it throws when the
                // index holds a row the content table no longer has.
                try await sqlDatabase(connection).raw("""
                    INSERT INTO entries_fts (entries_fts, rank) VALUES ('integrity-check', 1)
                    """).run()
            }
        }
    }

    @Test func failedCascadePreservesBothAccountsAndSearch() async throws {
        try await withAccounts { database, storage, alice, bob in
            let before = try await ownedRows(storage, alice)
            let other = try await ownedRows(storage, bob)
            try await storage.withConnection { connection in
                try await RawSQL.run("""
                    CREATE TRIGGER reject_removal AFTER DELETE ON users
                    BEGIN SELECT RAISE(ABORT, 'removal interrupted'); END
                    """, on: connection)
            }
            let failed = await runAccountCommand(databasePath: database.path, arguments: ["remove-user", "alice"])
            #expect(failed.failed)
            #expect(try await ownedRows(storage, alice) == before)
            #expect(try await ownedRows(storage, bob) == other)
            try await storage.withConnection { connection in
                try await RawSQL.run("DROP TRIGGER reject_removal", on: connection)
            }
            let retry = await runAccountCommand(databasePath: database.path, arguments: ["remove-user", "alice"])
            #expect(!retry.failed)
            #expect(try await ownedRows(storage, alice).values.allSatisfy { $0 == 0 })
            #expect(try await ownedRows(storage, bob) == other)
        }
    }

    @Test func anUnknownNameIsAnErrorAndRemovesNothing() async throws {
        try await withAccounts { database, storage, alice, bob in
            let aliceBefore = try await ownedRows(storage, alice)
            let bobBefore = try await ownedRows(storage, bob)
            let accounts = try await storedAccounts(storage)

            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["remove-user", "carol"])
            #expect(run.errorMessage == "user not found", "\(String(describing: run.error))")

            #expect(try await ownedRows(storage, alice) == aliceBefore, "alice's rows")
            #expect(try await ownedRows(storage, bob) == bobBefore, "bob's rows")
            #expect(try await storedAccounts(storage) == accounts, "the account rows")
        }
    }

    // MARK: - Setup

    /// One seeded account: its id, the feed and the entry below it, and the word only its entry
    /// carries, which is how the pins read its rows in the full-text index.
    private struct SeededAccount: Sendable {
        let userID: Int
        let feedID: Int
        let entryID: Int
        let term: String
    }

    /// Seeds alice and bob, each with every row an account can own, then runs `body`.
    private func withAccounts(
        _ body: (TestDatabase, SQLiteStorage, SeededAccount, SeededAccount) async throws -> Void
    ) async throws {
        try await withMigratedStorage { database, storage in
            let accounts = try await storage.withConnection { connection in
                (try await seedAccount(connection, name: "alice", term: "aardvark"),
                    try await seedAccount(connection, name: "bob", term: "bobcat"))
            }
            try await body(database, storage, accounts.0, accounts.1)
        }
    }

    /// The account with its "All" category and one of its own, both integration pairs, a feed with
    /// one entry that has an attachment, a tombstone on the feed, an API key and the notification
    /// settings row.
    private func seedAccount(_ connection: any Database, name: String,
        term: String) async throws -> SeededAccount {
        let users = UserRepository(connection)
        let user = try await users.create(username: name, passwordHash: "hash", isAdmin: false)
        let userID = try #require(user.id)
        try await users.updateIntegration(user, feverUsername: "\(name)-fever",
            feverToken: "\(name)-token", googleReaderUsername: "\(name)-reader",
            googleReaderPasswordHash: "reader-hash")

        let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
        let feedID = try await seedFeed(connection, userID: userID, categoryID: categoryID,
            url: "https://\(name).example/feed")
        let outcome = try await EntryRepository(connection).upsert(userID: userID, feedID: feedID,
            input: entryInput(hash: "h1", title: "\(term) title", content: "<p>\(term) body</p>",
                enclosures: [.init(url: "https://\(name).example/a.mp3", mimeType: "audio/mpeg")]),
            updateExisting: false)
        guard case .created(let entry) = outcome, let entryID = entry.id else {
            throw MissingRow(table: "entries")
        }
        try await sqlDatabase(connection).raw("""
            INSERT INTO entry_tombstones (feed_id, hash, deleted_at)
            VALUES (\(bind: feedID), \(bind: "gone"), \(bind: 1_700_000_000))
            """).run()

        _ = try await ApiKeyRepository(connection).create(userID: userID,
            token: "\(name)-api-token", description: "phone")
        try await IntegrationRepository(connection).save(
            IntegrationSettings(ntfyTopic: "\(name)-topic"), userID: userID)
        return SeededAccount(userID: userID, feedID: feedID, entryID: entryID, term: term)
    }

    /// The rows an account owns, table by table: every table with a `user_id` column, read from the
    /// schema so a table added later is read too, then the users row, the attachments through the
    /// entry, the tombstones through the feed, and the search rows through the account's word.
    private func ownedRows(_ storage: SQLiteStorage,
        _ account: SeededAccount) async throws -> [String: Int] {
        try await storage.withConnection { connection in
            let sql = try sqlDatabase(connection)
            let keyed = try await sql.raw("""
                SELECT m.name AS name FROM sqlite_master AS m, pragma_table_info(m.name) AS p
                WHERE m.type = 'table' AND p.name = 'user_id'
                """).all().map { try $0.decode(column: "name", as: String.self) }

            var counts: [String: Int] = [:]
            for table in keyed {
                counts[table] = try await Self.count(sql, """
                    SELECT COUNT(*) AS count FROM \(ident: table) WHERE user_id = \(bind: account.userID)
                    """)
            }
            counts["users"] = try await Self.count(sql,
                "SELECT COUNT(*) AS count FROM users WHERE id = \(bind: account.userID)")
            counts["enclosures"] = try await Self.count(sql,
                "SELECT COUNT(*) AS count FROM enclosures WHERE entry_id = \(bind: account.entryID)")
            counts["entry_tombstones"] = try await Self.count(sql,
                "SELECT COUNT(*) AS count FROM entry_tombstones WHERE feed_id = \(bind: account.feedID)")
            counts["entries_fts"] = try await Self.count(sql, """
                SELECT COUNT(*) AS count FROM entries_fts WHERE entries_fts MATCH \(bind: account.term)
                """)
            return counts
        }
    }

    private static func count(_ sql: any SQLDatabase, _ query: SQLQueryString) async throws -> Int {
        let row = try await sql.raw(query).first()
        return try #require(try row?.decode(column: "count", as: Int.self))
    }
}
