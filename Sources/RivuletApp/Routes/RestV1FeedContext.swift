// Ported from Miniflux internal/storage/feed_query_builder.go (Apache-2.0); adapted for Swift/SQLite.

import FluentKit
import RivuletCore

/// What the feed document reads from outside the feed row: the account's categories by id and the
/// external ids of its icons by icon id, read once per answer.
///
/// The reference's builder reads the two together with the feed row, through its join to the category
/// table and to the icon table, and sets the category's `user_id` from the feed row rather than from
/// the category row. Here they are read once for the whole answer, so the document builder does not
/// run one read per row. `Category` is `RivuletCore`'s model, which nothing in this module names
/// otherwise.
struct RestV1FeedContext: Sendable {
    /// The account's categories, keyed by row id.
    let categories: [Int: Category]

    /// The external id of every icon a feed of the account points at, keyed by icon id.
    let iconExternalIDs: [Int: String]

    /// Reads the two halves for `userID` on the connection the handler already has checked out.
    static func read(_ connection: any Database, userID: Int) async throws -> RestV1FeedContext {
        var categories: [Int: Category] = [:]
        for category in try await CategoryRepository(connection).list(userID: userID) {
            categories[try category.requireID()] = category
        }
        return RestV1FeedContext(categories: categories,
            iconExternalIDs: try await IconRepository(connection).externalIDs(userID: userID))
    }
}
