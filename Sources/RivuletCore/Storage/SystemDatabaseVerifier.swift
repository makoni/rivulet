import Foundation
import FluentKit
import FluentSQLiteDriver
import Logging
import NIOPosix
import SQLKit

/// Checks a completed snapshot on a separate connection without changing its journal mode.
/// Startup keeps the faster check on the live database.
public struct SystemDatabaseVerifier: DatabaseVerifier {
    /// Creates the check the run reads.
    public init() {}

    /// The problems the check observed at `path`, empty when it observed none.
    public func problems(at path: String) async throws -> [String] {
        let attributes = try? FileManager.default.attributesOfItem(atPath: path)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
              let size = attributes?[.size] as? NSNumber, size.int64Value > 0 else {
            throw StorageError.databaseCorrupt(details: ["missing, unreadable or empty snapshot"])
        }
        let group = MultiThreadedEventLoopGroup.singleton
        let databases = Databases(threadPool: NIOThreadPool.singleton, on: group)
        let id = DatabaseID(string: "verify")
        databases.use(.sqlite(.file(path)), as: id)
        let connection = databases.database(id, logger: Logger(label: "rivulet.verify"), on: group.next())
        guard let connection else {
            throw StorageError.integrityFailure(for: StorageError.notSQLDatabase)
        }

        do {
            let problems = try await connection.withConnection { db in
                try await Self.observed(on: db)
            }
            await databases.shutdownAsync()
            return problems
        } catch {
            // The driver is closed before the failure leaves, so the connection the check opened
            // does not outlive the call that opened it.
            await databases.shutdownAsync()
            throw StorageError.integrityFailure(for: error)
        }
    }

    /// What the check observed on the connection it opened for the path.
    private static func observed(on connection: any Database) async throws -> [String] {
        let sql = try RawSQL.sql(on: connection)
        let rows = try await sql.raw("PRAGMA integrity_check").all()
        guard !rows.isEmpty else { return ["the check returned no result"] }
        let details = try rows.map { try $0.decode(column: "integrity_check", as: String.self) }
        let problems = details.filter { $0 != "ok" }
        guard problems.isEmpty else { return problems }

        if let violation = try await sql.raw("SELECT * FROM pragma_foreign_key_check LIMIT 1").first() {
            let table = try violation.decode(column: "table", as: String.self)
            return ["foreign key violation in \(table)"]
        }

        // FTS5 uses an INSERT for this diagnostic. Rank 1 compares the index
        // against the external content table. Discard any transaction changes.
        try await sql.raw("BEGIN").run()
        do {
            try await sql.raw("INSERT INTO entries_fts(entries_fts, rank) VALUES ('integrity-check', 1)").run()
        } catch {
            try? await sql.raw("ROLLBACK").run()
            if error is CancellationError { throw error }
            return ["entries_fts integrity check failed: \(error)"]
        }
        try await sql.raw("ROLLBACK").run()
        return []
    }
}
