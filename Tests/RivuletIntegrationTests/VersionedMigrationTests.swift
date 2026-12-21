import Foundation
import Fluent
import FluentSQLiteDriver
import SQLKit
import Testing
@testable import RivuletCore

/// Exercise the command against a populated SQLite file that predates versioning.
/// All CLI builds before the first release used the same Fluent name, SchemaV1.
@Suite struct VersionedMigrationTests {
    @Test func v2UpgradeStartsExistingFeedsAtRevisionZero() async throws {
        try await withV1(includeV2: true) { path, sql in
            let run = try await runCommand(databasePath: path, arguments: ["migrate"])
            try #require(!run.failed, "\(run.output)")
            #expect(run.output.contains("Applied 1 migration(s): SchemaV3."))
            #expect(try await history(sql) == ["SchemaV1:1", "SchemaV2:1", "SchemaV3:2"])
            #expect(try await sql.raw("SELECT id FROM feeds WHERE refresh_revision = 0").all().count == 1)
            try await assertEntry(sql)
        }
    }

    @Test func earlyDatabaseGainsMissingSettingsAndKeepsEntriesAndSearch() async throws {
        try await withV1 { path, sql in
            // The tables and columns added after 8a6fb10, the first CLI build.
            try await sql.raw("DROP TABLE integrations").run()
            try await sql.raw("DROP TABLE api_keys").run()
            try await sql.raw("ALTER TABLE categories DROP COLUMN hide_globally").run()
            for name in ["ignore_http_cache", "fetch_via_proxy", "crawler", "scraper_rules",
                         "archive_read_days", "archive_unread_days", "webhook_url", "ntfy_enabled",
                         "ntfy_priority", "ntfy_topic", "pushover_enabled", "pushover_priority",
                         "apprise_service_urls"] {
                try await sql.raw("ALTER TABLE feeds DROP COLUMN \(ident: name)").run()
            }

            let run = try await runCommand(databasePath: path, arguments: ["migrate"],
                environment: ["RUN_MIGRATIONS": "false"])
            try #require(!run.failed, "\(run.output)")
            #expect(run.output.contains("Applied 2 migration(s): SchemaV2, SchemaV3."))
            #expect(try await history(sql) == ["SchemaV1:1", "SchemaV2:2", "SchemaV3:2"])
            let settings = try await sql.raw("""
                SELECT feeds.id FROM feeds JOIN categories ON categories.id = feeds.category_id
                WHERE hide_globally = 0 AND ignore_http_cache = 0 AND fetch_via_proxy = 0
                    AND crawler = 0 AND scraper_rules = '' AND archive_read_days IS NULL
                    AND archive_unread_days IS NULL AND webhook_url = '' AND ntfy_enabled = 0
                    AND ntfy_priority = 3 AND ntfy_topic = '' AND pushover_enabled = 0
                    AND pushover_priority = 0 AND apprise_service_urls = ''
                """).all()
            #expect(settings.count == 1)
            try await sql.raw("INSERT INTO integrations (user_id) VALUES (1)").run()
            try await sql.raw("""
                INSERT INTO api_keys (user_id, token, description, created_at) VALUES (1, hex(randomblob(32)), 'reader', 1)
                """).run()
            try await assertEntry(sql)
            try await sql.raw("UPDATE entries SET title = 'Updated'").run()
            let hits = try await sql.raw("SELECT rowid FROM entries_fts WHERE entries_fts MATCH 'Updated'").all()
            #expect(hits.count == 1)
            let again = try await runCommand(databasePath: path, arguments: ["migrate"])
            #expect(!again.failed && again.output.contains("up to date"))
            #expect(try await history(sql) == ["SchemaV1:1", "SchemaV2:2", "SchemaV3:2"])
        }
    }

    @Test func automaticUpgradeRespectsTheFlagAndPreservesExistingSettings() async throws {
        try await withV1 { path, sql in
            try await sql.raw("UPDATE feeds SET crawler = 1, ntfy_priority = 5, archive_read_days = 42").run()
            try await sql.raw("INSERT INTO integrations (user_id, ntfy_topic) VALUES (1, 'news')").run()
            let off = try await runCommand(databasePath: path, arguments: ["status", "--json"],
                environment: ["RUN_MIGRATIONS": "false"])
            #expect(!off.failed)
            #expect(try await history(sql) == ["SchemaV1:1"])
            let on = try await runCommand(databasePath: path, arguments: ["status", "--json"])
            #expect(!on.failed)
            #expect(try await history(sql) == ["SchemaV1:1", "SchemaV2:2", "SchemaV3:2"])
            let rows = try await sql.raw("""
                SELECT feeds.id FROM feeds JOIN integrations USING (user_id)
                WHERE crawler = 1 AND ntfy_priority = 5 AND archive_read_days = 42
                    AND integrations.ntfy_topic = 'news'
                """).all()
            #expect(rows.count == 1)
            try await assertEntry(sql)
        }
    }

    @Test func failureToRecordAVersionRollsBackItsDDLAndAllowsRetry() async throws {
        try await withV1 { path, sql in
            try await sql.raw("DROP TABLE integrations").run()
            try await sql.raw("ALTER TABLE feeds DROP COLUMN crawler").run()
            try await sql.raw("""
                CREATE TRIGGER reject_version BEFORE INSERT ON _fluent_migrations
                BEGIN SELECT RAISE(ABORT, 'cannot record version'); END
                """).run()
            let failed = try await runCommand(databasePath: path, arguments: ["migrate"])
            #expect(failed.failed)
            #expect(try await history(sql) == ["SchemaV1:1"])
            #expect(try await sql.raw("SELECT 1 FROM sqlite_master WHERE name = 'integrations'").all().isEmpty)
            #expect(try await sql.raw("SELECT 1 FROM pragma_table_info('feeds') WHERE name = 'crawler'").all().isEmpty)
            try await assertEntry(sql)
            try await sql.raw("DROP TRIGGER reject_version").run()
            let retry = try await runCommand(databasePath: path, arguments: ["migrate"])
            #expect(!retry.failed && retry.output.contains("Applied 2 migration(s): SchemaV2, SchemaV3."))
            #expect(try await history(sql) == ["SchemaV1:1", "SchemaV2:2", "SchemaV3:2"])
        }
    }

    @Test func interruptionAtV3RollsBackTheEntirePendingBatch() async throws {
        try await withV1 { path, sql in
            try await sql.raw("ALTER TABLE feeds DROP COLUMN crawler").run()
            try await sql.raw("""
                CREATE TRIGGER interrupt_batch BEFORE INSERT ON _fluent_migrations
                WHEN NEW.name = 'SchemaV3' BEGIN SELECT RAISE(ROLLBACK, 'interrupted'); END
                """).run()

            let failed = try await runCommand(databasePath: path, arguments: ["migrate"])
            #expect(failed.failed)
            #expect(try await history(sql) == ["SchemaV1:1"])
            let added = try await sql.raw("""
                SELECT name FROM pragma_table_info('feeds') WHERE name IN ('crawler', 'refresh_revision')
                """).all()
            #expect(added.isEmpty)
            try await assertEntry(sql)

            try await sql.raw("DROP TRIGGER interrupt_batch").run()
            let retry = try await runCommand(databasePath: path, arguments: ["migrate"])
            #expect(!retry.failed)
            #expect(try await history(sql) == ["SchemaV1:1", "SchemaV2:2", "SchemaV3:2"])
            #expect(try await sql.raw("SELECT id FROM feeds WHERE crawler = 0 AND refresh_revision = 0").all().count == 1)
            try await assertEntry(sql)
        }
    }

    @Test func aNewerDatabaseIsRefusedBeforeWriting() async throws {
        try await withV1 { path, sql in
            try await sql.raw("""
                INSERT INTO _fluent_migrations (id, name, batch)
                VALUES ('c53b99fc-dcce-4ea0-a639-5f10eb455656', 'SchemaV99', 2)
                """).run()
            let result = try await runCommand(databasePath: path, arguments: ["migrate"])
            #expect(result.failed)
            #expect(try await history(sql) == ["SchemaV1:1", "SchemaV99:2"])
            try await assertEntry(sql)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func incompatibleAutomaticUpgradeExitsWithAnErrorInsteadOfCrashing() async throws {
        try await SpawnedProcess.withSpawnedProcess(env: ["SWIFT_BACKTRACE": "enable=no"],
            args: { _ in ["status", "--json"] },
            prepare: { child in
                try await withV1 { _, sql in
                    try await sql.raw("UPDATE _fluent_migrations SET name = 'SchemaV99'").run()
                    try await sql.raw("VACUUM INTO \(bind: child.databasePath)").run()
                }
            }) { child in
                let status = try await child.waitExit()
                #expect(status == 1)
            }
    }

    @Test func failedUpgradeKeepsThePreviousBackupEvenWithForce() async throws {
        try await withV1 { path, sql in
            let backup = URL(fileURLWithPath: path + ".backup")
            try await sql.raw("VACUUM INTO \(bind: backup.path)").run()
            let original = try Data(contentsOf: backup)
            try await sql.raw("UPDATE _fluent_migrations SET name = 'SchemaV99'").run()
            let result = try await runCommand(databasePath: path, arguments: ["backup", "--force", backup.path])
            #expect(result.failed)
            let preserved = try Data(contentsOf: backup)
            #expect(preserved == original)
        }
    }

    @Test(arguments: ["", "-wal", "-shm", "-journal"])
    func forcedBackupCannotReplaceLiveFilesBeforeUpgrade(suffix: String) async throws {
        try await withV1 { path, sql in
            let source = URL(fileURLWithPath: path + ".copy")
            try await sql.raw("VACUUM INTO \(bind: source.path)").run()
            let original = try Data(contentsOf: source)
            let result = try await runCommand(databasePath: source.path,
                arguments: ["backup", "--force", source.path + suffix])
            #expect(result.failed)
            let preserved = try Data(contentsOf: source)
            #expect(preserved == original)
        }
    }

    @Test func forcedBackupRefusesAnotherNameForTheLiveFile() async throws {
        try await withV1 { path, sql in
            let alias = path + ".link"
            try FileManager.default.linkItem(atPath: path, toPath: alias)
            let result = try await runCommand(databasePath: path, arguments: ["backup", "--force", alias])
            #expect(result.failed)
            #expect(try await history(sql) == ["SchemaV1:1"])
            try await assertEntry(sql)
        }
    }

    @Test func failedFreshInstallLeavesNoPartialSchema() async throws {
        let database = try await TestDatabase.make()
        do {
            let sql = try sqlDatabase(database.app.db(.sqlite))
            try await sql.raw("CREATE TABLE entries (existing TEXT)").run()
            let result = try await runCommand(databasePath: database.path, arguments: ["migrate"])
            #expect(result.failed)
            let tables = try await sql.raw("SELECT name FROM sqlite_master WHERE type = 'table'").all()
            #expect(try tables.map { try $0.decode(column: "name", as: String.self) } == ["entries"])
        } catch {
            await database.shutdown()
            throw error
        }
        await database.shutdown()
    }

    @Test func missingBatchesAreRefusedBeforeRunningPendingMigrations() async throws {
        try await withV1 { path, sql in
            try await sql.raw("UPDATE _fluent_migrations SET batch = 5").run()
            let result = try await runCommand(databasePath: path, arguments: ["migrate"])
            #expect(result.failed)
            #expect(try await history(sql) == ["SchemaV1:5"])
        }
    }

    @Test func currentDatabaseCanBeCheckedWhileAnotherConnectionWrites() async throws {
        try await withMigratedStorage { database, writer in
            let readerID = DatabaseID(string: "reader")
            database.registerDriver(at: database.path, as: readerID)
            let reader = SQLiteStorage(database: database.app.db(readerID), path: database.path)
            try await reader.prepare()
            try await writer.withTransaction { _ in
                let applied = try await reader.migrate()
                #expect(applied.isEmpty)
            }
        }
    }

    private func withV1(includeV2: Bool = false, _ body: (String, any SQLDatabase) async throws -> Void) async throws {
        let database = try await TestDatabase.make()
        do {
            let db = database.app.db(.sqlite)
            let storage = SQLiteStorage(database: db, path: database.path)
            try await storage.prepare()
            let migrations = Migrations()
            migrations.add(SchemaV1())
            if includeV2 { migrations.add(SchemaV2()) }
            let migrator = Migrator(databaseFactory: { _ in db }, migrations: migrations, on: db.eventLoop)
            try await migrator.setupIfNeeded().get()
            try await migrator.prepareBatch().get()
            // Populate the historical layout directly. Today's models also write V3 fields.
            let sql = try sqlDatabase(db)
            try await sql.raw("""
                INSERT INTO users (id, username, password_hash, created_at, updated_at)
                VALUES (1, 'seeded', 'unused', 1, 1)
                """).run()
            try await sql.raw("""
                INSERT INTO categories (id, user_id, title, position, created_at, updated_at)
                VALUES (1, 1, 'Seeded', 0, 1, 1)
                """).run()
            try await sql.raw("""
                INSERT INTO feeds (id, user_id, category_id, url, created_at, updated_at)
                VALUES (1, 1, 1, 'https://example.com/feed', 1, 1)
                """).run()
            try await sql.raw("""
                INSERT INTO entries (user_id, feed_id, hash, title, url, content, content_text,
                    status, starred, published_at, created_at, updated_at)
                VALUES (1, 1, 'seed-1', 'Seeded', 'https://example.com/post', 'Seeded', 'Seeded',
                    'read', 1, 1, 1, 1)
                """).run()
            try await body(database.path, sql)
        } catch {
            await database.shutdown()
            throw error
        }
        await database.shutdown()
    }

    private func history(_ sql: any SQLDatabase) async throws -> [String] {
        let rows = try await sql.raw("""
            SELECT name || ':' || batch AS version FROM _fluent_migrations ORDER BY rowid
            """).all()
        return try rows.map { try $0.decode(column: "version", as: String.self) }
    }

    private func assertEntry(_ sql: any SQLDatabase) async throws {
        let rows = try await sql.raw("""
            SELECT id FROM entries WHERE hash = 'seed-1' AND status = 'read' AND starred = 1
                AND id IN (SELECT rowid FROM entries_fts WHERE entries_fts MATCH 'seeded')
            """).all()
        #expect(rows.count == 1)
        #expect(try await sql.raw("PRAGMA foreign_key_check").all().isEmpty)
    }
}
