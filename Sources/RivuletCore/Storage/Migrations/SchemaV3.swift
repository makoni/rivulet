import FluentKit

/// Distinguish two refreshes even when their timestamps and HTTP validators match.
struct SchemaV3: AsyncMigration {
    let name = "SchemaV3"

    func prepare(on database: any Database) async throws {
        try await RawSQL.run("ALTER TABLE feeds ADD COLUMN refresh_revision INTEGER NOT NULL DEFAULT 0",
            on: database)
    }

    func revert(on database: any Database) async throws {
        try await RawSQL.run("ALTER TABLE feeds DROP COLUMN refresh_revision", on: database)
    }
}
