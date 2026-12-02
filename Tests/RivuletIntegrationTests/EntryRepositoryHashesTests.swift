// The hash read the notification dispatcher uses: one query for a set of hashes, ordered by the
// hashes rather than by the rows.
//
// What these pins can fail on, each checked by patching the rule and reverting: the order, which a
// read ordered by the rows fails on — the fixture seeds the hashes so the row-id order and the hash
// order differ — and which a read that answered `Dictionary(grouping:)` order fails on too, since that
// order is the storage's; the two scopes, which are pinned apart: the same hash on another account's
// row of this feed, and the same hash on another feed's row of this account, so a patch that dropped
// the user condition answers the first and a patch that dropped the feed condition answers the second;
// an unknown hash, which a read that padded the answer with another row fails on; and the empty set,
// which answers nothing — that pin cannot show that no query ran, only that the answer is empty.
//
// What these pins cannot show: that the read is one statement, because no pin can make half of a
// statement fail while the other half succeeds; the empty set's "reads nothing" half, which the answer
// shows only as an empty list; and the order of rows sharing a hash, which the schema makes impossible
// — `hash` is unique per feed.
import FluentKit
import Foundation
import Testing
@testable import RivuletCore

@Suite struct EntryRepositoryHashesTests {
    @Test func theAnswerIsTheOrderOfHashesNotTheOrderOfRows() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let (userID, _, feedID) = try await seedFeed(connection)

                // The ids come out 1, 2, 3 in the order the hashes were seeded, so a read ordered by the
                // rows answers [1, 2, 3] while a read ordered by the hashes answers [3, 1, 2].
                let first = try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h1")
                let second = try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h2")
                let third = try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h3")

                let listed = try await EntryRepository(connection)
                    .list(userID: userID, feedID: feedID, hashes: ["h3", "unknown", "h1", "h2"])
                #expect(listed.compactMap(\.id) == [third, first, second],
                    "the hashes in the order they were given, the unknown one skipped")
                #expect(listed.map(\.hash) == ["h3", "h1", "h2"])

                // The empty set reads nothing.
                #expect(try await EntryRepository(connection)
                    .list(userID: userID, feedID: feedID, hashes: []).isEmpty)
            }
        }
    }

    @Test func theReadIsScopedToTheAccountAndToTheFeed() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let (userID, categoryID, feedID) = try await seedFeed(connection)
                let own = try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h1")

                // The same hash from another account, on this feed; and the same hash from this account,
                // on another feed. Each is the row one guard must answer nothing for.
                let otherUser = try await seedUser(connection, username: "bob")
                let otherFeed = try await seedFeed(connection, userID: userID,
                    categoryID: categoryID, url: "https://example.com/2")
                let otherUserRow = try await insertHashRow(connection, userID: otherUser,
                    feedID: feedID, hash: "h2")
                let otherFeedRow = try await insertHashRow(connection, userID: userID,
                    feedID: otherFeed, hash: "h3")
                #expect(otherUserRow > own && otherFeedRow > own,
                    "the two fixture rows are later ids, so the pin is not passing by id order")

                let scoped = try await EntryRepository(connection)
                    .list(userID: userID, feedID: feedID, hashes: ["h2", "h1", "h3"])
                #expect(scoped.compactMap(\.id) == [own],
                    "only this account's row of this feed")
            }
        }
    }

    @Test func theReadCarriesTheFieldsTheNotificationDocumentNeeds() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let (userID, _, feedID) = try await seedFeed(connection)
                let id = try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h7",
                    title: "Seven", url: "https://example.com/seven", author: "Ada",
                    content: "<p>Seven &amp; <b>co</b></p>", status: .read, starred: true)

                let row = try #require(await EntryRepository(connection)
                    .list(userID: userID, feedID: feedID, hashes: ["h7"]).first)
                #expect(row.id == id)
                #expect(row.status == .read)
                #expect(row.starred == true)
                #expect(row.title == "Seven")
                #expect(row.url == "https://example.com/seven")
                #expect(row.author == "Ada")
                #expect(row.content == "<p>Seven &amp; <b>co</b></p>")
                #expect(row.contentText == "Seven & co")
            }
        }
    }

    // MARK: - Helpers

    /// Writes one row with `hash` for `userID` and `feedID`, because the repository's own write path
    /// always pairs the owner with the feed it was given and the two scopes need rows that cross.
    private func insertHashRow(_ connection: any Database, userID: Int, feedID: Int, hash: String)
        async throws -> Int {
        let row = try await sqlDatabase(connection).raw("""
            INSERT INTO entries (user_id, feed_id, hash, title, url, author,
                content, content_text, published_at, created_at, updated_at)
            VALUES (\(bind: userID), \(bind: feedID), \(bind: hash), 'Other', '', '', '', '', 0, 0, 0)
            RETURNING id
            """).first()
        return try #require(try row?.decode(column: "id", as: Int.self))
    }
}
