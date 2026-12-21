import FluentKit
import SQLKit

/// Append migrations in release order. Fluent persists their names in each database.
package enum SchemaMigrations {
    package static let all: [any Migration] = [SchemaV1(), SchemaV2(), SchemaV3()]

    static func pending(on database: any Database) async throws -> [String] {
        let sql = try RawSQL.sql(on: database)
        let names = all.map(\.name)
        let log = try await sql.raw("""
            SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = '_fluent_migrations'
            """).first()
        guard log != nil else { return names }

        let rows = try await sql.raw("SELECT name, batch FROM _fluent_migrations ORDER BY rowid").all()
        var previousBatch = 0
        for (index, row) in rows.enumerated() {
            let name = try row.decode(column: "name", as: String.self)
            let batch = try row.decode(column: "batch", as: Int.self)
            guard index < names.count, name == names[index], batch > 0,
                  batch == previousBatch || batch == previousBatch + 1 else {
                throw IncompatibleHistory()
            }
            previousBatch = batch
        }
        return Array(names.dropFirst(rows.count))
    }

    private struct IncompatibleHistory: Error, CustomStringConvertible {
        let description = "The database migration history is incompatible with this version of Rivulet."
    }
}

extension SQLiteStorage {
    /// Apply the pending batch and its Fluent log entries on the same SQLite transaction.
    @discardableResult
    package func migrate() async throws -> [String] {
        // A current database needs no writer lock. Recheck after acquiring it because
        // another process could have finished the upgrade between the two checkouts.
        let pending = try await withConnection { try await SchemaMigrations.pending(on: $0) }
        guard !pending.isEmpty else { return [] }
        return try await withTransaction { connection in
            let pending = try await SchemaMigrations.pending(on: connection)
            guard !pending.isEmpty else { return [] }
            let migrations = Migrations()
            migrations.add(SchemaMigrations.all)
            let migrator = Migrator(databaseFactory: { _ in connection }, migrations: migrations,
                on: connection.eventLoop)
            try await migrator.setupIfNeeded().get()
            try await migrator.prepareBatch().get()
            return pending
        }
    }
}
