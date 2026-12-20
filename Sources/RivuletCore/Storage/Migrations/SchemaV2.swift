import FluentKit
import SQLKit

/// All pre-release CLI builds recorded SchemaV1, even as its schema grew.
/// Bring earlier files up to the final V1 layout without rewriting existing rows.
struct SchemaV2: AsyncMigration {
    let name = "SchemaV2"

    func prepare(on database: any Database) async throws {
        let sql = try RawSQL.sql(on: database)
        let tables = try await sql.raw("SELECT name FROM sqlite_master WHERE type = 'table'").all()
        let names = try Set(tables.map { try $0.decode(column: "name", as: String.self) })
        if !names.contains("integrations") {
            try await RawSQL.run(SchemaV1.createIntegrations, on: database)
        }
        if !names.contains("api_keys") {
            try await RawSQL.run(SchemaV1.createAPIKeys, on: database)
        }
        try await addMissingColumns(to: "categories", [("hide_globally", Self.flag)], on: sql)
        try await addMissingColumns(to: "feeds", Self.feedColumns, on: sql)
    }

    private func addMissingColumns(to table: String, _ columns: [(String, String)],
                                   on sql: any SQLDatabase) async throws {
        let rows = try await sql.raw("SELECT name FROM pragma_table_info(\(bind: table))").all()
        let existing = try Set(rows.map { try $0.decode(column: "name", as: String.self) })
        for (name, definition) in columns where !existing.contains(name) {
            // Definitions are fixed SQL literals in this migration.
            try await sql.raw("""
                ALTER TABLE \(ident: table) ADD COLUMN \(ident: name) \(unsafeRaw: definition)
                """).run()
        }
    }

    func revert(on database: any Database) async throws {
        // The final V1 includes every addition. Dropping any could destroy user data.
    }

    private static let flag = "INTEGER NOT NULL DEFAULT 0"
    private static let text = "TEXT NOT NULL DEFAULT ''"
    private static let feedColumns = [
        ("crawler", flag), ("scraper_rules", text),
        ("ignore_http_cache", flag), ("fetch_via_proxy", flag),
        ("archive_read_days", "INTEGER"), ("archive_unread_days", "INTEGER"),
        ("webhook_url", text), ("ntfy_enabled", flag),
        ("ntfy_priority", "INTEGER NOT NULL DEFAULT 3"), ("ntfy_topic", text),
        ("pushover_enabled", flag), ("pushover_priority", flag),
        ("apprise_service_urls", text),
    ]
}
