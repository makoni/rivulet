// Ported from Miniflux internal/storage/entry.go (Apache-2.0); adapted for Swift/SQLite.
import SQLKit

extension EntryRepository {
    /// Merge in feed order inside the refresh transaction. Keep each statement
    /// below SQLite's traditional 999-parameter limit, even for large feeds.
    func mergeRefresh(userID: Int, feedID: Int, inputs: [EntryInput], updateExisting: Bool)
        async throws -> (new: [String], updated: [String]) {
        var new: [String] = []
        var updated: [String] = []
        var remaining = inputs[...]
        while !remaining.isEmpty {
            let batch = remaining.prefix(64)
            remaining = remaining.dropFirst(batch.count)
            // Repeated identities depend on the preceding write. Enclosures
            // also need the individual entry ID and their own merge rules.
            if batch.contains(where: { !$0.enclosures.isEmpty }) || Set(batch.map(\.hash)).count != batch.count {
                for input in batch {
                    switch try await upsert(userID: userID, feedID: feedID, input: input,
                        updateExisting: updateExisting) {
                    case .created: new.append(input.hash)
                    case .updated: updated.append(input.hash)
                    case .existing, .tombstoned: break
                    }
                }
                continue
            }

            let existing = try await storedItems(batch, userID: userID, feedID: feedID)
            var fresh: [EntryInput] = []
            for input in batch {
                guard let unchanged = existing[input.hash] else {
                    fresh.append(input)
                    continue
                }
                guard updateExisting else { continue }
                if !unchanged {
                    try await upsert(userID: userID, feedID: feedID, input: input, updateExisting: true)
                }
                updated.append(input.hash)
            }
            new += try await insertFresh(fresh, userID: userID, feedID: feedID)
        }
        return (new, updated)
    }

    /// Compare the feed-owned fields in SQLite without loading stored HTML into
    /// Swift. Publication time and user state do not change during a refresh.
    /// An empty enclosure list must still remove previously stored attachments.
    private func storedItems(_ batch: ArraySlice<EntryInput>, userID: Int, feedID: Int)
        async throws -> [String: Bool] {
        let values = batch.map { input -> SQLQueryString in
            """
            (\(bind: input.hash), \(bind: input.title), \(bind: input.url),
             \(bind: input.author), \(bind: input.content))
            """
        }
        let rows = try await RawSQL.sql(on: database).raw("""
            WITH incoming(hash, title, url, author, content) AS (
                VALUES \(values.joined(separator: SQLRaw(", ")))
            )
            SELECT e.hash,
                e.title = i.title AND e.url = i.url AND e.author = i.author AND e.content = i.content
                AND NOT EXISTS (SELECT 1 FROM enclosures WHERE entry_id = e.id) AS unchanged
            FROM incoming i JOIN entries e ON e.hash = i.hash
            WHERE e.user_id = \(bind: userID) AND e.feed_id = \(bind: feedID)
            """).all()
        var unchanged: [String: Bool] = [:]
        for row in rows {
            unchanged[try row.decode(column: "hash", as: String.self)] =
                try row.decode(column: "unchanged", as: Bool.self)
        }
        return unchanged
    }

    /// Allocate IDs in input order and consult tombstones in the insert itself.
    /// RETURNING does not guarantee order, so rebuild the notification order.
    private func insertFresh(_ inputs: [EntryInput], userID: Int, feedID: Int) async throws -> [String] {
        guard !inputs.isEmpty else { return [] }
        let now = Self.now()
        let values = inputs.enumerated().map { index, input -> SQLQueryString in
            let text = EntryText.plainText(fromHTML: input.content)
            return """
                (\(bind: index), \(bind: input.hash), \(bind: input.title), \(bind: input.url),
                 \(bind: input.author), \(bind: input.content), \(bind: text), \(bind: input.publishedAt))
                """
        }
        let rows = try await RawSQL.sql(on: database).raw("""
            WITH incoming(pos, hash, title, url, author, content, content_text, published_at) AS (
                VALUES \(values.joined(separator: SQLRaw(", ")))
            )
            INSERT INTO entries (user_id, feed_id, hash, title, url, author, content,
                content_text, published_at, created_at, updated_at)
            SELECT \(bind: userID), \(bind: feedID), hash, title, url, author, content,
                content_text, published_at, \(bind: now), \(bind: now)
            FROM incoming i
            WHERE NOT EXISTS (SELECT 1 FROM entry_tombstones t
                WHERE t.feed_id = \(bind: feedID) AND t.hash = i.hash)
            ORDER BY pos
            RETURNING hash
            """).all()
        let created = try Set(rows.map { try $0.decode(column: "hash", as: String.self) })
        return inputs.map(\.hash).filter { created.contains($0) }
    }
}
