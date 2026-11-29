import FluentKit
import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

/// The icon path the consumer declares for an icon id, read over a real socket. The read itself is
/// pinned by `IconRepositoryTests`; these pins read what the route adds on top of it: the path and the
/// method the pattern registers, the document the three keys are written in, the status each answer
/// carries, and the fact that the read is guarded by the account the handler is given.
///
/// What these pins can fail on, each checked by patching the rule and reverting:
/// - the path and the method the pattern registers — a patch that moved the registration to another path
///   fires on every pin here;
/// - the account the read is given, which a patch that took the account condition out of the read fires
///   on: the input has a stored row that only another account's feed uses, so a read that went through
///   the icon table alone answered it here;
/// - the read answering only for a row a feed of this account points at, which a patch that took the
///   `EXISTS` out of the read fires on — the input has an icon row no feed points at;
/// - the three keys of the document and the order they are written in, which a patch that reordered them
///   fires on;
/// - the guard that the segment is read before anything is read against the storage layer, which a patch
///   that removed it turns into the row's answer.
///
/// What these pins cannot show: the storage failure the read can answer with, which this suite cannot
/// trigger; the `feed_icons` mapping the reference reads through, which this port keeps as
/// `feeds.icon_id` and which `docs/parity.md` records as a divergence — the pin reads the answer the
/// port's mapping gives.
@Suite struct RestV1IconRouteTests: RestV1Suite {
    init() {
        TestLogging.bootstrapOnce()
    }

    let token = "key-for-alice"

    @Test func theIconReadAnswersTheThreeKeysInOrderForTheIconOfTheAccountThatUsesIt() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
                let category = try await seedCategory(connection, userID: alice, title: "News")
                let feed = try await seedFeed(connection, userID: alice, categoryID: category,
                    url: "https://example.com/a")
                let bob = try await seedUser(connection, username: "bob")
                let bobCategory = try await seedCategory(connection, userID: bob, title: "News")
                let bobFeed = try await seedFeed(connection, userID: bob, categoryID: bobCategory,
                    url: "https://example.com/bob")

                let icons = IconRepository(connection)
                let ownIcon = try #require(try await icons.insert(hash: "h-icon", mimeType: "image/png",
                    content: Data([0x89])).id)
                let bobIcon = try #require(try await icons.insert(hash: "h-bob", mimeType: "image/png",
                    content: Data([1])).id)
                try await icons.link(feedID: feed, iconID: ownIcon)
                try await icons.link(feedID: bobFeed, iconID: bobIcon)
            }

            let response = try await request(app, base, method: .GET, path: "/v1/icons/1")
            #expect(response.status == .ok, "the registered path answers the read, not the router")
            #expect(try body(of: response) ==
                "{\"id\":1,\"mime_type\":\"image/png\",\"data\":\"image/png;base64,iQ==\"}",
                "the three keys, in the order the reference's response struct declares them")

            // The second row is stored, and a read that went through the icon table alone answered it,
            // but only bob's feed points at it: the read is guarded by the account, so the pin reads the
            // pair, not the id.
            let other = try await request(app, base, method: .GET, path: "/v1/icons/2")
            #expect(other.status == .notFound, "the pair, not the id alone")
        }
    }

    @Test func theIconReadAnswersNothingForARowNoFeedPointsAt() async throws {
        // The reference's read reaches the icon table through its join, so a row no feed points at
        // answers nothing. The patch that fires here reads the icon table alone.
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
                _ = try await IconRepository(connection).insert(hash: "h-orphan", mimeType: "image/png",
                    content: Data([1]))
            }

            let response = try await request(app, base, method: .GET, path: "/v1/icons/1")
            #expect(response.status == .notFound, "the account has no feed using the row")
        }
    }

    @Test func theIconSegmentIsReadBeforeAnythingIsReadAgainstTheStorageLayer() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
            }

            // A segment the read answers 0 for: the guard runs before anything is read against the
            // storage layer, so the answer is 400 for the segment, not 404 for a row that is not there.
            let response = try await request(app, base, method: .GET, path: "/v1/icons/0")
            #expect(response.status == .badRequest, "the segment is read first")
            #expect(try body(of: response) == "{\"error_message\":\"invalid icon ID\"}",
                "the reference's wording for the segment rule")
        }
    }
}
