// Ported from Miniflux internal/storage/entry.go (Apache-2.0); adapted for Swift/SQLite.
import Foundation
import FluentKit
import SQLKit

extension EntryRepository {
    /// The rows of `feedID` owned by `userID` whose hash is in `hashes`, in the order of `hashes`; a hash
    /// with no row is skipped.
    ///
    /// The reference reads a set of hashes with one `IN` statement and keeps no order of its own, so the
    /// order here is the caller's: the notification dispatcher answers the hashes of one refresh in the
    /// order the reference's processor walked them, and the body it writes must carry the entries in that
    /// order. Rows are read once and put back in the order `hashes` names; a hash with no row contributes
    /// nothing, and an empty `hashes` reads nothing.
    ///
    /// - Parameters:
    ///   - userID: Owner of the rows.
    ///   - feedID: Feed the rows belong to.
    ///   - hashes: The hashes, in the order the answer must come back in.
    /// - Returns: The matching rows, ordered by the position of their hash in `hashes`.
    public func list(userID: Int, feedID: Int, hashes: [String]) async throws -> [Entry] {
        guard !hashes.isEmpty else { return [] }

        let placeholders = hashes.map { SQLQueryString("\(bind: $0)") }
        let sql = try RawSQL.sql(on: database)
        let rows = try await sql.raw("""
            SELECT \(Self.entryColumns) FROM entries e
            WHERE e.user_id = \(bind: userID)
                AND e.feed_id = \(bind: feedID)
                AND e.hash IN (\(placeholders.joined(separator: SQLRaw(", "))))
            """).all()

        let byHash = Dictionary(grouping: try rows.map(Self.entry(from:)), by: \.hash)
        return hashes.flatMap { byHash[$0] ?? [] }
    }
}
