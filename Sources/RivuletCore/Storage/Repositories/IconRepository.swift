// Ported from Miniflux internal/storage/icon.go (Apache-2.0); adapted for Swift/SQLite.
import Foundation
import FluentKit

/// Stores and looks up icons, deduplicated by content hash.
///
/// - See: ``SQLiteStorage/withConnection(_:)`` — the repository takes the
///   checked-out connection and lives inside that checkout.
public struct IconRepository {
    private let database: any Database

    /// Creates the repository around a checked-out connection.
    public init(_ database: any Database) {
        self.database = database
    }

    /// Inserts the icon unless one with the same `hash` is already stored, in
    /// which case the existing icon is returned (icons are deduplicated by
    /// content hash, upstream parity).
    ///
    /// `mimeType` is normalized like the reference: lowercased, and coerced
    /// to `image/x-icon` unless it names a known icon type.
    public func insert(hash: String, mimeType: String, content: Data) async throws -> Icon {
        if let existing = try await fetch(hash: hash) {
            return existing
        }
        let icon = Icon()
        icon.hash = hash
        icon.mimeType = Self.normalizeMimeType(mimeType)
        icon.content = content
        icon.externalID = Self.randomExternalID()
        icon.createdAt = Int(Date.now.timeIntervalSince1970)
        try await icon.create(on: database)
        return icon
    }

    /// Returns the icon with `id`, or `nil`.
    public func fetch(id: Int) async throws -> Icon? {
        try await Icon.query(on: database).filter(\Icon.$id == id).first()
    }

    /// Returns the icon with `hash`, or `nil`.
    public func fetch(hash: String) async throws -> Icon? {
        try await Icon.query(on: database).filter(\Icon.$hash == hash).first()
    }

    /// Reports whether this feed has an icon, the reference's `HasFeedIcon`, read through
    /// the mapping this port keeps on the feed row. A feed with no row answers `false`,
    /// which is what upstream answers when its scan reports nothing, because it does not
    /// look at the error it gets there.
    public func hasIcon(feedID: Int) async throws -> Bool {
        let feed = try await Feed.query(on: database).filter(\Feed.$id == feedID).first()
        return feed?.iconID != nil
    }

    /// Returns the icon with `externalID` (the public feed-icon URL), or `nil`.
    public func fetch(externalID: String) async throws -> Icon? {
        try await Icon.query(on: database).filter(\Icon.$externalID == externalID).first()
    }

    /// `Icons(userID)`: the icons this user's feeds point at, read through the join between the
    /// icon row and the feed row, so one row per feed — an icon shared by two feeds answers twice,
    /// which a read that went through the icon table alone could not answer, and a feed with no
    /// icon row contributes nothing, which is the reference's inner join.
    ///
    /// The reference's statement has no `ORDER BY`, so the order it answers is not fixed. This port
    /// names its own order — the icon row, then the feed row — which is what `IconRepositoryTests`
    /// pins on data where that order is not the order the feeds are read in.
    public func listForUser(userID: Int) async throws -> [Icon] {
        let rows = try await RawSQL.sql(on: database).raw("""
            SELECT icons.id FROM icons
            INNER JOIN feeds ON feeds.icon_id = icons.id
            WHERE feeds.user_id = \(bind: userID)
            ORDER BY icons.id ASC, feeds.id ASC
            """).all()

        // The join can answer the same icon id more than once, so the rows are read in the order
        // the join answered them rather than as a set.
        var icons: [Icon] = []
        for row in rows {
            let iconID = try row.decode(column: "id", as: Int.self)
            if let icon = try await fetch(id: iconID) { icons.append(icon) }
        }
        return icons
    }

    /// The external id of every icon a feed of this account points at, keyed by the icon id: what
    /// the REST v1 feed document writes as `external_icon_id`, read without the icon content.
    public func externalIDs(userID: Int) async throws -> [Int: String] {
        let rows = try await RawSQL.sql(on: database).raw("""
            SELECT DISTINCT icons.id, icons.external_id FROM icons
            INNER JOIN feeds ON feeds.icon_id = icons.id
            WHERE feeds.user_id = \(bind: userID)
            """).all()
        var answer: [Int: String] = [:]
        for row in rows {
            let id = try row.decode(column: "id", as: Int.self)
            answer[id] = try row.decode(column: "external_id", as: String.self)
        }
        return answer
    }

    /// `IconByFeedID`: the icon this feed points at, read for the pair `(user_id, id)`, so a row of
    /// another account with the same id is not this account's feed and answers nothing.
    ///
    /// The reference reads the mapping through its `feed_icons` table; this port keeps the mapping as
    /// `feeds.icon_id`, which `docs/parity.md` records as the divergence. The join is the same decision
    /// read a different way: a feed with no mapping row answers nothing here, as the reference's scan
    /// answers when it finds no row.
    ///
    /// - Parameters:
    ///   - userID: The account the answer is read for.
    ///   - feedID: The feed the icon is read for.
    /// - Returns: The icon row, or `nil`.
    public func iconForFeed(userID: Int, feedID: Int) async throws -> Icon? {
        let row = try await RawSQL.sql(on: database).raw("""
            SELECT icons.id FROM icons
            INNER JOIN feeds ON feeds.icon_id = icons.id
            WHERE feeds.user_id = \(bind: userID) AND feeds.id = \(bind: feedID)
            LIMIT 1
            """).first()
        guard let row else { return nil }
        return try await fetch(id: try row.decode(column: "id", as: Int.self))
    }

    /// `IconByUserAndIconID`: the icon row is answered only when a feed of this account points at it,
    /// read for the pair `(user_id, icon_id)`, so a stored row another account's feed uses is not this
    /// account's icon and answers nothing, as the reference's join answers for a row it finds no mapping
    /// for. The mapping is the one this port keeps on the feed row, which `docs/parity.md` records as the
    /// divergence from the reference's `feed_icons` table.
    ///
    /// - Parameters:
    ///   - userID: The account the answer is read for.
    ///   - iconID: The icon the answer is read for.
    /// - Returns: The icon row, or `nil`.
    public func iconForUser(userID: Int, iconID: Int) async throws -> Icon? {
        let row = try await RawSQL.sql(on: database).raw("""
            SELECT icons.id FROM icons
            WHERE icons.id = \(bind: iconID)
                AND EXISTS (
                    SELECT 1 FROM feeds
                    WHERE feeds.user_id = \(bind: userID) AND feeds.icon_id = \(bind: iconID)
                )
            LIMIT 1
            """).first()
        guard let row else { return nil }
        return try await fetch(id: try row.decode(column: "id", as: Int.self))
    }

    /// Points the feed row at `iconID`, replacing the icon it had.
    ///
    /// The reference's `StoreFeedIcon` (`internal/storage/icon.go`) deletes the feed's row
    /// in the `feed_icons` table and inserts the new one in the same transaction; this port
    /// keeps the mapping as `feeds.icon_id`, so the replace is one statement — the same
    /// decision, recorded in `docs/parity.md`.
    public func link(feedID: Int, iconID: Int) async throws {
        try await RawSQL.sql(on: database).raw("""
            UPDATE feeds SET icon_id = \(bind: iconID) WHERE id = \(bind: feedID)
        """).run()
    }

    /// Removes the icons no feed points at and returns the number of rows deleted, which is
    /// the reference's `CleanupOrphanIcons`: a deduplicated icon row survives its mapping
    /// being replaced and survives the feed being deleted, so this pass is what stops those
    /// rows accumulating.
    public func cleanupOrphans() async throws -> Int {
        try await RawSQL.run("""
            DELETE FROM icons
            WHERE NOT EXISTS (
                SELECT 1 FROM feeds WHERE feeds.icon_id = icons.id
            )
        """, on: database)

        // This SQLKit version gives no row count for a statement run through `RawSQL`, so the
        // number is read from the connection immediately after the statement, which is what
        // `RowsAffected` reports upstream: the repository holds one checked-out connection, so
        // this read sees this statement and no other's.
        let row = try await RawSQL.first("SELECT changes()", on: database)
        return try row?.decode(column: "changes()", as: Int.self) ?? 0
    }

    /// A random external id: 20 random bytes as 40 lowercase hex characters,
    /// the same shape as the reference's `crypto.GenerateRandomStringHex(20)`.
    private static func randomExternalID() -> String {
        let bytes = (0..<20).map { _ in UInt8.random(in: .min ... .max) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Normalizes a MIME type the way the reference does (upstream
    /// `normalizeMimeType`): lowercased, and coerced to `image/x-icon` unless
    /// it is one of the known icon types.
    private static func normalizeMimeType(_ mimeType: String) -> String {
        let normalized = mimeType.lowercased()
        switch normalized {
        case "image/png", "image/jpeg", "image/jpg", "image/webp",
             "image/svg+xml", "image/x-icon", "image/gif":
            return normalized
        default:
            return "image/x-icon"
        }
    }
}
