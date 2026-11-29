import FluentKit
import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

/// The two category paths for a category id that the consumer declares and this stage registers: the
/// entries listing and the mark-all-as-read write, read over a real socket on the suite the other
/// category pins live in.
///
/// What these pins can fail on, each checked by patching the rule and reverting:
/// - the path and the method the pattern registers — a patch that moved either registration to another
///   path fires on every pin here;
/// - the category the listing is given, which a patch that took the category condition out of the read
///   fires on: the input seeds two categories with one feed and one entry each, so a listing that
///   ignored the category answered both rows;
/// - the order the listing handler runs in: the segment is read before the query rules, so a request
///   that fails both answers the segment's answer, which a patch that ran the rules first fires on;
/// - the query rules being applied on this path at all, which a patch that took the rule block out of
///   the handler fires on;
/// - the guard the listing runs for the account the handler is given, which a patch that took the
///   account condition out of the read fires on — the input has a category of another account under the
///   id the request names;
/// - the pair the write is guarded by, which a patch that took the account out of the guard's read
///   fires on: another account's row with the same id answers 404 and its entries stay unread;
/// - the three conditions the write statement has — the account, the category, the status — which one
///   patch per condition fires on: the input has an unread entry in another category of the same
///   account and one of another account in this account's feed;
/// - the status each answer carries: 204 for the write, 404 for a row the guard does not read, 400 for
///   the segment and for a query value a rule fails on — one patch per status.
///
/// What these pins cannot show: the storage failure each read can answer with, which this suite cannot
/// trigger; the order between the two guards the listing runs, which is pinned on the plain entry path
/// by `RestV1EntryRouteTests` because the same handler is reached here with only one id; and for the
/// write the assertion that the answer carries no document, because the client does not read a body for
/// a 204 — a patch that wrote one for that status could not reach these pins, so only the status half
/// of it is falsifiable here.
extension RestV1CategoryRouteTests {
    @Test func theCategoryEntriesListingAnswersOnlyTheEntriesOfTheCategoryItIsGiven() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
                // Two categories with one feed and one entry each, so the listing has two candidate
                // rows and only one of them belongs to the category the segment names.
                let news = try await seedCategory(connection, userID: alice, title: "News")
                let other = try await seedCategory(connection, userID: alice, title: "Other")
                let newsFeed = try await seedFeed(connection, userID: alice, categoryID: news,
                    url: "https://example.com/news")
                let otherFeed = try await seedFeed(connection, userID: alice, categoryID: other,
                    url: "https://example.com/other")
                try await seedEntry(connection, userID: alice, feedID: newsFeed, hash: "h-news",
                    status: "unread")
                try await seedEntry(connection, userID: alice, feedID: otherFeed, hash: "h-other",
                    status: "unread")
            }

            let response = try await request(app, base, method: .GET, path: "/v1/categories/2/entries")
            #expect(response.status == .ok, "the registered path answers the listing, not the router")
            #expect(try body(of: response) == "{\"total\":1,\"entries\":["
                + entryDocument(id: 1, feedID: 1, hash: "h-news") + "]}",
                "the category the segment names, not every entry of the account")
        }
    }

    @Test func theListingAppliesTheQueryRulesOnThisPathAndRunsThemBeforeItsGuard() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
            }

            // Both halves fail on this input: the value fails the status rule and the row is not there.
            // The reference runs the rule block before the guard, so the answer is the rule's; a patch
            // that put the guard first answered "invalid category ID" here, and a patch that took the
            // rule block out of the handler answered the listing.
            let response = try await request(app, base, method: .GET,
                path: "/v1/categories/9/entries?status=bogus")
            #expect(response.status == .badRequest, "the rule block answers 400")
            #expect(try body(of: response) == "{\"error_message\":\"statusInvalid\"}",
                "the rule, read before the row the guard would look for")
        }
    }

    @Test func theCategoryEntriesGuardIsGuardedByTheAccount() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                let bob = try await seedUser(connection, username: "bob")
                try await insertKey(connection, userID: alice, token: token)
                // Bob's category is the row the guard would find for an input that names it as alice, so
                // the account condition is what the pin reads; the entry under it is what a patch that
                // took the account out of the read would have listed.
                let bobCategory = try await seedCategory(connection, userID: bob, title: "Bob")
                let bobFeed = try await seedFeed(connection, userID: bob, categoryID: bobCategory,
                    url: "https://example.com/bob")
                try await seedEntry(connection, userID: bob, feedID: bobFeed, hash: "h-bob",
                    status: "unread")
            }

            // Id 3 is bob's category: the pair, not the id alone.
            let response = try await request(app, base, method: .GET, path: "/v1/categories/3/entries")
            #expect(response.status == .badRequest, "the guard reads the pair")
            #expect(try body(of: response) == "{\"error_message\":\"invalid category ID\"}",
                "and answers before the listing runs")
        }
    }

    @Test func theCategoryEntriesSegmentIsReadBeforeAnythingIsReadAgainstTheStorageLayer() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
            }

            // A segment the read answers 0 for: the guard runs before the query rules and before the
            // guard's read, so the answer is 400 for the segment. A patch that removed this path's guard
            // answered the listing here.
            let response = try await request(app, base, method: .GET, path: "/v1/categories/0/entries")
            #expect(response.status == .badRequest, "the segment is read first")
            #expect(try body(of: response) == "{\"error_message\":\"invalid category ID\"}",
                "the reference's wording for the segment rule")
        }
    }

    @Test func theMarkWriteAnswersNoContentForTheRowsOfTheCategoryAndAccountItIsGiven() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                let bob = try await seedUser(connection, username: "bob")
                try await insertKey(connection, userID: alice, token: token)
                let news = try await seedCategory(connection, userID: alice, title: "News")
                let other = try await seedCategory(connection, userID: alice, title: "Other")
                let newsFeed = try await seedFeed(connection, userID: alice, categoryID: news,
                    url: "https://example.com/news")
                let otherFeed = try await seedFeed(connection, userID: alice, categoryID: other,
                    url: "https://example.com/other")
                // The three conditions the statement has: the account, the category through this
                // account's feeds, and the status. The row in another category of this account shows the
                // category condition; the row of another account in this account's feed shows the account
                // condition.
                try await seedEntry(connection, userID: alice, feedID: newsFeed, hash: "h-news",
                    status: "unread")
                try await seedEntry(connection, userID: alice, feedID: otherFeed, hash: "h-other",
                    status: "unread")
                try await seedEntry(connection, userID: bob, feedID: newsFeed, hash: "h-bob",
                    status: "unread")
            }

            let response = try await request(app, base, method: .PUT,
                path: "/v1/categories/3/mark-all-as-read")
            #expect(response.status == .noContent, "the status the write path writes")
            #expect(try await entryStatus(storage, userID: 1, hash: "h-news") == "read",
                "the unread rows of the category the segment names")
            #expect(try await entryStatus(storage, userID: 1, hash: "h-other") == "unread",
                "and not the unread rows of another category of the same account")
            #expect(try await entryStatus(storage, userID: 2, hash: "h-bob") == "unread",
                "and not the rows of another account")
        }
    }

    @Test func theMarkWriteAnswersNotFoundForARowTheGuardDoesNotRead() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                let bob = try await seedUser(connection, username: "bob")
                try await insertKey(connection, userID: alice, token: token)
                // Bob's category is the row the guard would find for an input that names it as alice, so
                // the pair is what the pin reads, and its unread entry shows that nothing was written.
                let bobCategory = try await seedCategory(connection, userID: bob, title: "Bob")
                let bobFeed = try await seedFeed(connection, userID: bob, categoryID: bobCategory,
                    url: "https://example.com/bob")
                try await seedEntry(connection, userID: bob, feedID: bobFeed, hash: "h-bob",
                    status: "unread")
            }

            // Id 2 is bob's row: the pair, not the id alone, and the write is reached only for the row
            // the guard read.
            let other = try await request(app, base, method: .PUT, path: "/v1/categories/2/mark-all-as-read")
            #expect(other.status == .notFound, "the pair, read before the write")
            #expect(try await entryStatus(storage, userID: 2, hash: "h-bob") == "unread",
                "and nothing was written for the row the guard did not read")

            let missing = try await request(app, base, method: .PUT, path: "/v1/categories/9/mark-all-as-read")
            #expect(missing.status == .notFound, "a row that is not there answers the row's answer")
        }
    }

    @Test func theMarkWriteSegmentIsReadBeforeAnythingIsReadAgainstTheStorageLayer() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
                let news = try await seedCategory(connection, userID: alice, title: "News")
                let newsFeed = try await seedFeed(connection, userID: alice, categoryID: news,
                    url: "https://example.com/news")
                try await seedEntry(connection, userID: alice, feedID: newsFeed, hash: "h-news",
                    status: "unread")
            }

            // A segment the read answers 0 for: the guard runs before the row read, so the answer is 400
            // for the segment, not 404 for a row that is not there, and nothing is written.
            let response = try await request(app, base, method: .PUT, path: "/v1/categories/0/mark-all-as-read")
            #expect(response.status == .badRequest, "the segment is read first")
            #expect(try body(of: response) == "{\"error_message\":\"invalid category ID\"}",
                "the reference's wording for the segment rule")
            #expect(try await entryStatus(storage, userID: 1, hash: "h-news") == "unread",
                "and the write was not reached for the segment the read answered 0 for")
        }
    }

    // MARK: - Rows and requests

    /// The entry document as the listing writes it for a row the fixture seeded with nothing but the
    /// status, the hash and the fixed times.
    private func entryDocument(id: Int, feedID: Int, hash: String) -> String {
        "{\"id\":\(id),\"user_id\":1,\"feed_id\":\(feedID),\"status\":\"unread\",\"hash\":\"\(hash)\","
        + "\"title\":\"\",\"url\":\"\",\"published_at\":1000000000,\"created_at\":1000000000,"
        + "\"changed_at\":1000000000,\"content\":\"\",\"author\":\"\",\"starred\":false}"
    }
}
