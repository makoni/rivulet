// Ported from Miniflux internal/storage/entry.go and internal/storage/enclosure.go
// (Apache-2.0); adapted for Swift/SQLite.
import Foundation
import FluentKit
import SQLKit

/// Stores entries, their user state, enclosures and tombstones.
///
/// The write path mirrors the reference refresh loop: a new entry is inserted
/// behind an atomic tombstone guard, an existing entry only has its feed-side
/// fields refreshed, and the user's state (`status`, `starred`) is never
/// overwritten by a refresh (`publishedAt` is feed data and is equally left
/// alone: the reference does not rewrite it). Deletion is a real `DELETE` that
/// records a tombstone for every non-empty hash, so a refreshed feed cannot
/// bring a cleaned-up entry back.
///
/// Ported semantics: `createEntry`, `updateEntry`, `updateEnclosures`,
/// `entryExists`, `IsNewEntry`, `GetEntries`, `GetEntryIDs`, `CountEntries`,
/// `EnclosuresByEntryIDs`, `SetEntriesStatus`, `SetEntriesStarredState`,
/// `ToggleStarred`, `MarkAllAsRead`, `MarkAllAsReadBeforeDate`,
/// `MarkFeedAsRead`, `MarkCategoryAsRead` and `ArchiveEntries`.
///
/// - Important: ``upsert(userID:feedID:input:updateExisting:)`` and
///   ``archive(status:now:defaultAgeDays:limit:)`` span several statements and must
///   run inside ``SQLiteStorage/withTransaction(_:)``, so the batch is atomic
///   and serializes with the retention cleanup.
public struct EntryRepository {
    /// The checked-out connection; the listings extension in
    /// `EntryRepository+Queries.swift` shares it.
    let database: any Database

    /// Creates the repository around a checked-out connection.
    public init(_ database: any Database) {
        self.database = database
    }

    // MARK: - Reads

    /// Returns the entry with `id`, or `nil`.
    public func fetch(id: Int) async throws -> Entry? {
        try await Entry.query(on: database).filter(\Entry.$id == id).first()
    }

    /// Returns the enclosures of `entryID`, ordered by id.
    public func fetchEnclosures(entryID: Int) async throws -> [Enclosure] {
        try await Enclosure.query(on: database)
            .filter(\Enclosure.$entryID == entryID)
            .sort(\Enclosure.$id)
            .all()
    }

    /// Returns `true` when `(feedID, hash)` is neither stored nor tombstoned
    /// (upstream `IsNewEntry`).
    public func isNewEntry(feedID: Int, hash: String) async throws -> Bool {
        let row = try await RawSQL.sql(on: database).raw("""
            SELECT (
                EXISTS (
                    SELECT 1 FROM entries WHERE feed_id = \(bind: feedID) AND hash = \(bind: hash)
                ) OR EXISTS (
                    SELECT 1 FROM entry_tombstones WHERE feed_id = \(bind: feedID) AND hash = \(bind: hash)
                )
            ) AS known
            """).first()
        let known = try row?.decode(column: "known", as: Int.self) ?? 0
        return known == 0
    }

    // MARK: - Refresh

    /// Inserts `input` as a new entry, or refreshes the stored entry with the
    /// same `(feedID, hash)`.
    ///
    /// A refresh overwrites only the feed-side fields (title, url, author,
    /// content, plain text): `status` and `starred` are the user's state, and
    /// `publishedAt` is feed data the reference also leaves alone (upstream
    /// `updateEntry`). Enclosures are reconciled: a URL that is still declared
    /// keeps its stored row and metadata, a disappeared URL is deleted and a
    /// new URL is inserted (upstream `updateEnclosures`). A tombstoned
    /// `(feedID, hash)` is never re-inserted; the insert and the tombstone
    /// check are one statement, so a concurrent cleanup cannot be undone.
    ///
    /// - Parameters:
    ///   - userID: Owner of the entry.
    ///   - feedID: Feed the entry was parsed from.
    ///   - input: Parsed fields; `content` must already be sanitized HTML.
    ///   - updateExisting: When `true`, an existing entry is refreshed; when
    ///     `false`, it is left untouched (upstream `RefreshFeedEntries`).
    /// - Returns: What happened to the entry.
    @discardableResult
    public func upsert(
        userID: Int,
        feedID: Int,
        input: EntryInput,
        updateExisting: Bool
    ) async throws -> EntryUpsertOutcome {
        let sql = try RawSQL.sql(on: database)

        if !updateExisting, try await storedEntryID(feedID: feedID, hash: input.hash) != nil {
            return .existing
        }
        let contentText = EntryText.plainText(fromHTML: input.content)

        if updateExisting {
            if let entryID = try await refreshStoredEntry(sql, userID: userID, feedID: feedID,
                input: input, contentText: contentText) {
                try await replaceEnclosures(entryID: entryID, with: input.enclosures)
                return .updated
            }
        }

        let now = Self.now()
        guard let entryID = try await insertNewEntry(sql, userID: userID, feedID: feedID,
            input: input, contentText: contentText, now: now) else {
            return .tombstoned
        }

        let entry = newEntry(entryID: entryID, userID: userID, feedID: feedID, input: input,
            contentText: contentText, now: now)
        try await insertEnclosures(entryID: entryID, from: input.enclosures)
        return .created(entry)
    }

    // MARK: - Retention

    /// Deletes up to `limit` entries with `status` whose age has reached the retention rule,
    /// oldest first, and records a tombstone for every deleted non-empty hash (upstream
    /// `ArchiveEntries`).
    ///
    /// The age of an entry is the age of its feed: the feed's own value for this status
    /// (`archive_read_days` or `archive_unread_days`) when it has one, otherwise `defaultAgeDays`,
    /// the global setting. An entry is archived when that effective age is non-negative and
    /// `created_at` is older than the age clamped to one day, so a negative age — the feed's own or
    /// the global one — never archives this feed's entries of this status, and a zero age clamps to
    /// one day. An age so large that the day product overflows a 64-bit integer keeps the entries
    /// too: SQLite answers the overflowed product as a real number, so the threshold falls below
    /// every `created_at`. The pass runs for every feed: a negative global age skips nothing, it only leaves
    /// the feeds without an override of their own keeping everything.
    ///
    /// Starred entries are kept. A non-positive `limit` deletes nothing; the limit counts across feeds.
    /// The delete and the tombstone insert are one atomic step only inside
    /// ``SQLiteStorage/withTransaction(_:)``, which callers must provide.
    ///
    /// - Parameters:
    ///   - status: The user state the rule applies to; it also names the feed column read
    ///     (`archive_read_days` or `archive_unread_days`), which is never taken from other input.
    ///   - now: The current Unix seconds the age is measured from.
    ///   - defaultAgeDays: The global age in days, used for a feed with no value of its own.
    ///   - limit: The most entries deleted by this call, across all feeds.
    /// - Returns: the number of deleted entries. The reference returns the number of
    ///   rows it inserted into `entry_tombstones`, which changes with skipped empty
    ///   hashes and with `(feed_id, hash)` conflicts; a live entry can never have a
    ///   tombstone, so in practice the two counts agree.
    @discardableResult
    public func archive(status: EntryStatus, now: Int, defaultAgeDays: Int, limit: Int)
        async throws -> Int {
        guard limit > 0 else { return 0 }
        let column: String
        switch status {
        case .read: column = "archive_read_days"
        case .unread: column = "archive_unread_days"
        }
        let sql = try RawSQL.sql(on: database)
        let deleted = try await sql.raw("""
            DELETE FROM entries
            WHERE id IN (
                SELECT entries.id FROM entries
                INNER JOIN feeds ON feeds.id = entries.feed_id
                WHERE entries.status = \(bind: status.rawValue)
                    AND entries.starred = 0
                    AND COALESCE(feeds.\(unsafeRaw: column), \(bind: defaultAgeDays)) >= 0
                    AND entries.created_at < \(bind: now)
                        - MAX(COALESCE(feeds.\(unsafeRaw: column), \(bind: defaultAgeDays)), 1) * 86400
                ORDER BY entries.created_at ASC
                LIMIT \(bind: limit)
            )
            RETURNING feed_id, hash
            """).all()
        let tombstones = try deleted.compactMap { row -> (feedID: Int, hash: String)? in
            let hash = try row.decode(column: "hash", as: String.self)
            guard !hash.isEmpty else { return nil }
            return (try row.decode(column: "feed_id", as: Int.self), hash)
        }
        if !tombstones.isEmpty {
            let now = Self.now()
            let insert = sql.insert(into: "entry_tombstones")
                .columns("feed_id", "hash", "deleted_at")
                .ignoringConflicts(with: ["feed_id", "hash"])
            for tombstone in tombstones {
                insert.values(tombstone.feedID, tombstone.hash, now)
            }
            try await insert.run()
        }
        return deleted.count
    }

    // MARK: - Helpers

    /// Returns the id of the stored entry with `(feedID, hash)`, or `nil`.
    private func storedEntryID(feedID: Int, hash: String) async throws -> Int? {
        let row = try await RawSQL.sql(on: database).raw(
            "SELECT id FROM entries WHERE feed_id = \(bind: feedID) AND hash = \(bind: hash) LIMIT 1"
        ).first()
        return try row?.decode(column: "id", as: Int.self)
    }

    /// Runs the update of the stored entry (upstream `updateEntry`) and returns its id, or `nil` when
    /// nothing matches.
    private func refreshStoredEntry(_ sql: any SQLDatabase, userID: Int, feedID: Int,
        input: EntryInput, contentText: String) async throws -> Int? {
        guard let row = try await sql.raw("""
            UPDATE entries
            SET
                title = \(bind: input.title),
                url = \(bind: input.url),
                author = \(bind: input.author),
                content = \(bind: input.content),
                content_text = \(bind: contentText)
            WHERE user_id = \(bind: userID)
                AND feed_id = \(bind: feedID)
                AND hash = \(bind: input.hash)
            RETURNING id
            """).first() else {
            return nil
        }
        return try row.decode(column: "id", as: Int.self)
    }

    /// Runs the guarded insert of a new entry and returns its id, or `nil` when the hash is tombstoned.
    private func insertNewEntry(_ sql: any SQLDatabase, userID: Int, feedID: Int,
        input: EntryInput, contentText: String, now: Int) async throws -> Int? {
        guard let row = try await sql.raw("""
            INSERT INTO entries (
                user_id, feed_id, hash, title, url, author,
                content, content_text, published_at, created_at, updated_at
            )
            SELECT
                \(bind: userID), \(bind: feedID), \(bind: input.hash),
                \(bind: input.title), \(bind: input.url), \(bind: input.author),
                \(bind: input.content), \(bind: contentText),
                \(bind: input.publishedAt), \(bind: now), \(bind: now)
            WHERE NOT EXISTS (
                SELECT 1 FROM entry_tombstones
                WHERE feed_id = \(bind: feedID) AND hash = \(bind: input.hash)
            )
            RETURNING id
            """).first() else {
            return nil
        }
        return try row.decode(column: "id", as: Int.self)
    }

    /// Builds the model of a freshly inserted entry, as the read path would return it.
    private func newEntry(entryID: Int, userID: Int, feedID: Int, input: EntryInput,
        contentText: String, now: Int) -> Entry {
        let entry = Entry()
        entry.id = entryID
        entry.userID = userID
        entry.feedID = feedID
        entry.hash = input.hash
        entry.title = input.title
        entry.url = input.url
        entry.author = input.author
        entry.content = input.content
        entry.contentText = contentText
        entry.status = .unread
        entry.starred = false
        entry.publishedAt = input.publishedAt
        entry.createdAt = now
        entry.updatedAt = now
        // The row is stored: mark the identity as persisted, so the returned value
        // behaves like a fetched model (FluentKit precondition for update/save).
        entry._$idExists = true
        return entry
    }

    /// Inserts the attachments of a new entry.
    private func insertEnclosures(entryID: Int, from enclosures: [EntryInput.Enclosure]) async throws {
        for input in Self.uniqueEnclosures(enclosures) {
            let enclosure = Enclosure()
            enclosure.entryID = entryID
            enclosure.url = input.url
            enclosure.mimeType = input.mimeType
            enclosure.size = input.size
            try await enclosure.create(on: database)
        }
    }

    /// Refreshes the attachments of a refreshed entry (upstream `updateEnclosures`).
    ///
    /// A URL that is still declared keeps its stored row and metadata; rows
    /// whose URL disappeared are deleted and only new URLs are inserted. The
    /// reference deduplicates inserts on `(entry_id, sha256(url))`, so a
    /// conflicting URL also keeps the stored metadata.
    private func replaceEnclosures(entryID: Int, with enclosures: [EntryInput.Enclosure]) async throws {
        let incoming = Self.uniqueEnclosures(enclosures)
        let stored = try await fetchEnclosures(entryID: entryID)
        let incomingURLs = Set(incoming.map(\.url))
        let staleIDs = stored.filter { !incomingURLs.contains($0.url) }.compactMap(\.id)
        if !staleIDs.isEmpty {
            try await Enclosure.query(on: database)
                .filter(\Enclosure.$id ~~ staleIDs)
                .delete()
        }
        let storedURLs = Set(stored.map(\.url))
        try await insertEnclosures(
            entryID: entryID,
            from: incoming.filter { !storedURLs.contains($0.url) }
        )
    }

    /// Trims URLs, drops empty ones and keeps the first row per URL.
    ///
    /// The reference deduplicates on `(entry_id, sha256(url))`; the schema has
    /// no unique constraint, so the same rule is applied before inserting.
    static func uniqueEnclosures(_ enclosures: [EntryInput.Enclosure]) -> [EntryInput.Enclosure] {
        var seen: Set<String> = []
        return enclosures.compactMap { input in
            let url = input.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty, seen.insert(url).inserted else {
                return nil
            }
            var unique = input
            unique.url = url
            return unique
        }
    }

    /// Unix seconds, the storage clock; shared with the state extension.
    static func now() -> Int {
        Int(Date.now.timeIntervalSince1970)
    }
}
