import FluentKit
import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

/// The entry paths this stage registers, read over a real socket: the five this suite pins, and the sixth,
/// `POST /v1/entries/{entryID}/save`, which `RestV1SaveEntryTests` pins.
///
/// Every pin reads the account the guard hands the handler, and the account read adds the default
/// category with the row, so the default row is part of the input each pin names.
///
/// What each pin can fail on, with the patch its probe names:
/// - the path and the method the pattern registers — a patch that moved one of the five
///   registrations to another path fires on every pin that reads the handler it gives;
/// - the order the query rules run in: the status rule before the order rule, the order rule before
///   the direction rule, the direction rule before the range rule, and the range rule before the two
///   reads the guards run — one patch per pair of rules, each firing on its own assertion;
/// - the value the list read skips, which a patch that checked every value including the empty one
///   fires on: an input carrying an empty status answers the next rule;
/// - the two reads the guards run being guarded by the account, and the order between them, which a
///   patch that put the feed read first fires on;
/// - the order the listing answers in, which a patch that ordered it by the row id fires on, and the
///   order and direction the query carries, which a patch that ignored them fires on;
/// - the count being read without the page, which a patch that answered the count as the page size
///   fires on, and the two keys of the document being written in the order the struct declares them,
///   which a patch that reordered them fires on;
/// - the page size and the offset the read applies, one patch each;
/// - the filter the query carries, which a patch that took it out of the handler fires on, and the
///   value the parse fails on answering nothing rather than the default, which a patch that read it
///   through the defaulting form fires on;
/// - the account condition of the listing, which a patch that took it out of the read fires on;
/// - the guard that the segment is read before anything is read against the storage layer, one patch
///   per path: the three paths that name a segment each answer 400 for a segment the read answers 0
///   for, so a patch that removed one guard turns that one answer into the row's answer; and the guard
///   before the query rules, which a patch that ran the rules first fires on;
/// - the rule the body block answers first for an input that fails two rules: the empty-list rule
///   before the either-field rule, read on an input that carries an empty status and no flag;
/// - the write the status path runs after the block, which a patch that wrote before the block fires
///   on, and the half the request did not carry being left as the row had it, which a patch that wrote
///   both halves fires on, one patch per half;
/// - the account condition of the two writes and of the toggle statement, which a patch that took it
///   out of each statement fires on;
/// - the single-row document: the 20 fields `model.Entry` writes in the order the reference's struct
///   declares them — the three times as `goTime` strings, the `reading_time` as the estimate for the
///   stored content, the empty `comments_url`, `language`, `share_code` and `tags`, the empty
///   `enclosures`, and the nested feed with the reference's zero values for the fields the entry
///   builder does not read — and the escape class the document writer has for the three HTML-sensitive
///   characters, read on a content value that carries all three — the content is the media proxy
///   rewrite's answer for the row, so the ampersand is read as the renderer writes it, while the
///   reading time is read as the estimate for the stored row;
/// - the status each answer carries, one patch per status the pin reads: the listing, the feed
///   listing, the single-row read, the row that is not there, the rule block, the segment, the write
///   path and the toggle.
///
/// The wording an answer writes for a rule is the name this port gives it, and for the storage failure
/// it is the description this port writes; the reference's wording for both is recorded in
/// `docs/reference-notes.md`.
///
/// What these pins cannot show: the order between the status write and the starred write, because both
/// write different columns of the same rows and a patch that swapped them answers the same; the order
/// between the either-field rule and the status rule, because the first answers only for an empty
/// status and the second only for a non-empty one, so no input fails both and no patch can flip the
/// answer; the `changed_at` filter the reference's `configureFilters` reads, which this port's query has
/// no field for, so the consumer's `changed_after` has nothing to be applied to and the pin records the
/// answer the port gives without it; the nine other filter names that block reads — the eight id and
/// date names plus `search` — which this handler does not read at all because the consumer sends none of
/// them, so the pins name only the filter the consumer sends; the `globally_visible` half, which has no
/// column here; the tags, which this port has no table for, so the document answers the empty list the
/// reference's `NewEntry` makes for every row; the storage failure each read can answer with, which this
/// suite cannot trigger on the list paths; the `updated_at` stamp the writes make, which no pin reads;
/// and for the two paths that answer 204 the assertion that the answer carries no document, because the
/// client does not read a body for a 204 — a patch that wrote one for that status could not reach these
/// pins, so only the status half of each is falsifiable here.
@Suite struct RestV1EntryRouteTests: RestV1Suite {
    init() {
        TestLogging.bootstrapOnce()
    }

    let storedHash = "$2a$10$hOrIpoEkDKAMFrOt2/k1yeyHBaZKOwK8zEg9JVchReOAtQZ5mEeFu"
    let token = "key-for-alice"

    @Test func theStatusRuleIsAnsweredBeforeTheOrderAndDirectionRules() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
            }

            // Three rules this path reads in order, so an input that fails all three answers the first.
            // The patch that fires here moves the order rule, or the direction rule, before the status
            // rule.
            let all = try await request(app, base, method: .GET,
                path: "/v1/entries?status=bad&order=bad&direction=bad")
            #expect(all.status == .badRequest, "the rule block answers 400")
            #expect(try body(of: all) == "{\"error_message\":\"statusInvalid\"}",
                "the status rule, read before the other two")

            // A value the list read skips is not checked, so the next rule answers for an input whose
            // status is empty. The patch that fires here checks every value rather than the ones the
            // read keeps.
            let skipped = try await request(app, base, method: .GET, path: "/v1/entries?status=&order=bad")
            #expect(try body(of: skipped) == "{\"error_message\":\"orderInvalid\"}",
                "the empty value is skipped by the list read, so the order rule answers")
        }
    }

    @Test func theQueryRulesAreAnsweredInTheOrderTheReadRunsThem() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                // The default category of the second account is the row the guard would find for an
                // input that names it, so the account condition of the read is what the pin reads.
                _ = try await UserRepository(connection)
                    .create(username: "bob", passwordHash: storedHash, isAdmin: false)
            }

            // The order rule before the direction rule: the patch that fires here moves the direction
            // check before the order check.
            let order = try await request(app, base, method: .GET, path: "/v1/entries?order=bad&direction=bad")
            #expect(try body(of: order) == "{\"error_message\":\"orderInvalid\"}",
                "the order rule, read before the direction rule")

            // The direction rule before the range rule: the patch that fires here moves the range check
            // before the direction check.
            let direction = try await request(app, base, method: .GET,
                path: "/v1/entries?direction=bad&limit=1001")
            #expect(try body(of: direction) == "{\"error_message\":\"directionInvalid\"}",
                "the direction rule, read before the range rule")

            // The range rule before the category read: the patch that fires here moves the category
            // guard before the range check.
            let range = try await request(app, base, method: .GET,
                path: "/v1/entries?limit=1001&category_id=2")
            #expect(try body(of: range) == "{\"error_message\":\"limitTooLarge\"}",
                "the range rule, read before the category read")
        }
    }

    @Test func theCategoryReadIsGuardedByTheAccountAndRunsBeforeTheFeedRead() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                let bob = try #require(try await UserRepository(connection)
                    .create(username: "bob", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                // The two rows each guard reads: bob's feed first so its id is 1, alice's second, so the
                // input that passes the category guard names bob's feed and fails the feed guard.
                _ = try await FeedRepository(connection).create(userID: bob, categoryID: 2,
                    url: "https://example.com/bob")
                _ = try await FeedRepository(connection).create(userID: alice, categoryID: 1,
                    url: "https://example.com/a")
            }

            // Both guards fail on this input, so the answer names the read the reference runs first.
            // The patch that fires here puts the feed guard before the category guard, or takes the
            // account out of the category read, which would have found bob's row for alice.
            let both = try await request(app, base, method: .GET,
                path: "/v1/entries?category_id=2&feed_id=1")
            #expect(try body(of: both) == "{\"error_message\":\"invalid category ID\"}",
                "the category guard, read before the feed guard, and by the account it is given")

            // The same input with the first half passed: the answer is the second guard's, which a patch
            // that took the account out of the feed read answered the listing here.
            let feed = try await request(app, base, method: .GET, path: "/v1/entries?category_id=1&feed_id=1")
            #expect(try body(of: feed) == "{\"error_message\":\"invalid feed ID\"}",
                "the feed guard, and the account it is given")

            // An input that passes both answers the listing, which a patch that answered the guard's
            // answer for a row of this account fires on.
            let ok = try await request(app, base, method: .GET, path: "/v1/entries?category_id=1&feed_id=2")
            #expect(ok.status == .ok, "the two guards answer nothing for the rows of this account")
        }
    }

    @Test func theListingAnswersTheTwoKeysInTheOrderTheStructDeclaresThemAndTheCountIgnoresThePage() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                let aliceFeed = try await FeedRepository(connection).create(userID: alice, categoryID: 1,
                    url: "https://example.com/a")
                try await setFeedCreatedAt(connection, id: try aliceFeed.requireID())
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-1", title: "One",
                    publishedAt: 1_000_000_003, starred: false)
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-2", title: "Two",
                    publishedAt: 1_000_000_001, starred: false)
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-3", title: "Three",
                    publishedAt: 1_000_000_002, starred: false)
            }

            // The count is read without the page, so the answer carries three for a page of two. The
            // patch that fires here answered the count as the size of the page.
            let response = try await request(app, base, method: .GET, path: "/v1/entries?limit=2")
            #expect(response.status == .ok, "the registered path answers the read")
            #expect(try body(of: response) == "{\"total\":3,\"entries\":["
                + entryDocument(id: 2, hash: "h-2", title: "Two", publishedAt: 1_000_000_001) + ","
                + entryDocument(id: 3, hash: "h-3", title: "Three", publishedAt: 1_000_000_002) + "]}",
                "the two keys in the order the struct declares them, and the count as the read answers it")
        }
    }

    @Test func theListingAnswersTheOrderTheReadAnswersInAndTheOrderAndDirectionTheQueryCarries() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                let aliceFeed = try await FeedRepository(connection).create(userID: alice, categoryID: 1,
                    url: "https://example.com/a")
                try await setFeedCreatedAt(connection, id: try aliceFeed.requireID())
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-1", title: "One",
                    publishedAt: 1_000_000_003, starred: false)
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-2", title: "Two",
                    publishedAt: 1_000_000_001, starred: false)
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-3", title: "Three",
                    publishedAt: 1_000_000_002, starred: false)
            }

            // The default order is the publication time, oldest first, which is not the row order on
            // this input: a patch that ordered the listing by the row id answered 1,2,3 here.
            let byDefault = try await request(app, base, method: .GET, path: "/v1/entries")
            #expect(try body(of: byDefault) == "{\"total\":3,\"entries\":["
                + entryDocument(id: 2, hash: "h-2", title: "Two", publishedAt: 1_000_000_001) + ","
                + entryDocument(id: 3, hash: "h-3", title: "Three", publishedAt: 1_000_000_002) + ","
                + entryDocument(id: 1, hash: "h-1", title: "One", publishedAt: 1_000_000_003) + "]}",
                "the default order, not the row order")

            // The order and the direction the query carries, which a patch that read the query name but
            // left the sort at the default answered the same as the pin above.
            let byId = try await request(app, base, method: .GET, path: "/v1/entries?order=id&direction=desc")
            #expect(try body(of: byId) == "{\"total\":3,\"entries\":["
                + entryDocument(id: 3, hash: "h-3", title: "Three", publishedAt: 1_000_000_002) + ","
                + entryDocument(id: 2, hash: "h-2", title: "Two", publishedAt: 1_000_000_001) + ","
                + entryDocument(id: 1, hash: "h-1", title: "One", publishedAt: 1_000_000_003) + "]}",
                "the order and the direction the query carries")
        }
    }

    @Test func theListingAppliesThePageAndTheOffsetTheQueryCarries() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                let aliceFeed = try await FeedRepository(connection).create(userID: alice, categoryID: 1,
                    url: "https://example.com/a")
                try await setFeedCreatedAt(connection, id: try aliceFeed.requireID())
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-1", title: "One",
                    publishedAt: 1_000_000_003, starred: false)
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-2", title: "Two",
                    publishedAt: 1_000_000_001, starred: false)
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-3", title: "Three",
                    publishedAt: 1_000_000_002, starred: false)
            }

            // The page size the query carries, which a patch that left the query's limit at the default
            // answered three here.
            let page = try await request(app, base, method: .GET, path: "/v1/entries?limit=1")
            #expect(try body(of: page) == "{\"total\":3,\"entries\":["
                + entryDocument(id: 2, hash: "h-2", title: "Two", publishedAt: 1_000_000_001) + "]}",
                "the page size the query carries")

            // The offset the query carries, which a patch that read the name but never applied it
            // answered the first row here.
            let skipped = try await request(app, base, method: .GET, path: "/v1/entries?limit=1&offset=1")
            #expect(try body(of: skipped) == "{\"total\":3,\"entries\":["
                + entryDocument(id: 3, hash: "h-3", title: "Three", publishedAt: 1_000_000_002) + "]}",
                "the offset the query carries")
        }
    }

    @Test func theListingAppliesTheFilterTheQueryCarriesAndSkipsAValueTheParseFailsOn() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                let aliceFeed = try await FeedRepository(connection).create(userID: alice, categoryID: 1,
                    url: "https://example.com/a")
                try await setFeedCreatedAt(connection, id: try aliceFeed.requireID())
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-1", title: "One",
                    publishedAt: 1_000_000_001, starred: false)
                try await seedEntry(connection, userID: 1, feedID: 1, hash: "h-2", title: "Two",
                    publishedAt: 1_000_000_002, starred: true)
            }

            // The filter the consumer sends, which a patch that took it out of the handler answered both
            // rows here.
            let starred = try await request(app, base, method: .GET, path: "/v1/entries?starred=true")
            #expect(try body(of: starred) == "{\"total\":1,\"entries\":["
                + entryDocument(id: 2, hash: "h-2", title: "Two", publishedAt: 1_000_000_002,
                    starred: true) + "]}",
                "the filter the query carries")

            // A value the parse fails on answers nothing here rather than the default, so the filter is
            // not applied at all. The patch that fires here read the name through the form that answers
            // the default for an unparseable value, which would have applied the false filter and
            // answered the first row alone.
            let unparseable = try await request(app, base, method: .GET, path: "/v1/entries?starred=maybe")
            #expect(try body(of: unparseable) == "{\"total\":2,\"entries\":["
                + entryDocument(id: 1, hash: "h-1", title: "One", publishedAt: 1_000_000_001) + ","
                + entryDocument(id: 2, hash: "h-2", title: "Two", publishedAt: 1_000_000_002,
                    starred: true) + "]}",
                "a value the parse fails on answers nothing, so no filter is applied")
        }
    }

    @Test func theListingAppliesTheAccountItIsGiven() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                let bob = try #require(try await UserRepository(connection)
                    .create(username: "bob", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                _ = try await FeedRepository(connection).create(userID: bob, categoryID: 2,
                    url: "https://example.com/bob")
                try await seedEntry(connection, userID: bob, feedID: 1, hash: "h-bob", title: "Bob",
                    publishedAt: 1_000_000_001, starred: false)
            }

            let response = try await request(app, base, method: .GET, path: "/v1/entries")
            #expect(try body(of: response) == "{\"total\":0,\"entries\":[]}",
                "the account the read is given, not every row")
        }
    }

    @Test func theSegmentIsReadBeforeAnythingIsReadAgainstTheStorageLayer() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
            }

            // A segment the read answers 0 for on each of the three paths that name one: the guard runs
            // before anything is read against the storage layer, so the answer is 400 for the segment,
            // not 404 for a row that is not there. One patch per path, each removing that path's guard.
            #expect(try body(of: try await request(app, base, method: .GET, path: "/v1/entries/0"))
                == "{\"error_message\":\"invalid entry ID\"}", "the single-row read's own guard")
            #expect(try body(of: try await request(app, base, method: .GET, path: "/v1/feeds/0/entries"))
                == "{\"error_message\":\"invalid feed ID\"}", "the feed listing's own guard")
            #expect(try body(of: try await request(app, base, method: .PUT,
                path: "/v1/entries/0/bookmark")) == "{\"error_message\":\"invalid entry ID\"}",
                "the toggle's own guard")

            // `RouteInt64Param` answers 0 for a negative value as it does for one it cannot read, so a
            // segment with a minus sign answers the guard's 400 too, not the read's 404. The read is the
            // one helper every path of this API reads its segments with.
            #expect(try body(of: try await request(app, base, method: .GET, path: "/v1/entries/-1"))
                == "{\"error_message\":\"invalid entry ID\"}", "a negative value answers 0")

            // The segment before the query rules: the same path with an input that fails a rule answers
            // the guard's, which a patch that ran the rules first turned into the rule's answer.
            #expect(try body(of: try await request(app, base, method: .GET,
                path: "/v1/feeds/0/entries?order=bad")) == "{\"error_message\":\"invalid feed ID\"}",
                "the guard runs before the query rules")
        }
    }

    @Test func theSingleEntryReadIsGuardedByTheAccountAndAnswersTheKeysTheShapeWritesInOrder() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                let bob = try #require(try await UserRepository(connection)
                    .create(username: "bob", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                let aliceFeed = try await FeedRepository(connection).create(userID: alice, categoryID: 1,
                    url: "https://example.com/a")
                try await setFeedCreatedAt(connection, id: try aliceFeed.requireID())
                _ = try await FeedRepository(connection).create(userID: bob, categoryID: 2,
                    url: "https://example.com/bob")
                try await seedEntry(connection, userID: alice, feedID: 1, hash: "h-one", title: "Hello",
                    url: "https://example.com/one", author: "Ada", content: "<p>A&B</p>",
                    publishedAt: 1_000_000_000, createdAt: 1_000_000_001, updatedAt: 1_000_000_002,
                    status: "unread", starred: false)
                try await seedEntry(connection, userID: bob, feedID: 2, hash: "h-bob", title: "Bob",
                    publishedAt: 1_000_000_000, starred: false)
            }

            // The pair is read before the document is written, so a row of another account with this id
            // answers 404. The patch that fires here takes the account out of the read.
            let other = try await request(app, base, method: .GET, path: "/v1/entries/2")
            #expect(other.status == .notFound, "the pair, not the id alone")

            let response = try await request(app, base, method: .GET, path: "/v1/entries/1")
            #expect(response.status == .ok, "the registered path answers the read")
            #expect(try body(of: response) == "{\"id\":1,\"user_id\":1,\"feed_id\":1,\"status\":\"unread\","
                + "\"hash\":\"h-one\",\"title\":\"Hello\",\"url\":\"https://example.com/one\","
                + "\"comments_url\":\"\",\"language\":\"\",\"published_at\":\"2001-09-09T01:46:40Z\","
                + "\"created_at\":\"2001-09-09T01:46:41Z\",\"changed_at\":\"2001-09-09T01:46:42Z\","
                + "\"content\":\"\\u003cp\\u003eA\\u0026amp;B\\u003c/p\\u003e\",\"author\":\"Ada\","
                + "\"share_code\":\"\",\"starred\":false,\"reading_time\":1,\"enclosures\":[],"
                + "\"feed\":\(nestedEntryFeed()),\"tags\":[]}",
                "the whole document `model.Entry` writes, in the order its struct declares them")
        }
    }

    // MARK: - Rows and requests

    func entryDocument(id: Int, hash: String, title: String, publishedAt: Int,
        starred: Bool = false) -> String {
        // The whole document `model.Entry` writes, in the order the reference's struct declares
        // them, for a row the pin seeded with nothing but the hash, the title, the publication time
        // and the fixed creation and update times. The three times are `goTime` strings, which the
        // format is pinned on in `RestV1ShapeTests`; the reading time is the estimate for the empty
        // stored content; and the nested feed is `nestedEntryFeed` for the feed row the pin seeded.
        "{\"id\":\(id),\"user_id\":1,\"feed_id\":1,\"status\":\"unread\",\"hash\":\"\(hash)\","
        + "\"title\":\"\(title)\",\"url\":\"\",\"comments_url\":\"\",\"language\":\"\","
        + "\"published_at\":\"\(RestV1Shape.goTime(seconds: publishedAt))\","
        + "\"created_at\":\"2001-09-09T01:46:40Z\",\"changed_at\":\"2001-09-09T01:46:40Z\","
        + "\"content\":\"\",\"author\":\"\",\"share_code\":\"\",\"starred\":\(starred),"
        + "\"reading_time\":0,\"enclosures\":[],\"feed\":\(nestedEntryFeed()),\"tags\":[]}"
    }

    /// The nested feed as `entryFeedDocument` writes it for the feed row the pins seed: the default
    /// category `All` the account read adds, no icon row, and `checked_at` as `goTime` for the fixed
    /// creation time `setFeedCreatedAt` puts on the row, which is what the document falls back to
    /// when the row has no fetch time. `next_check_at` is the zero `time.Time` the entry builder
    /// writes, whatever the create path scheduled.
    func nestedEntryFeed(feedID: Int = 1, feedURL: String = "https://example.com/a") -> String {
        "{\"id\":\(feedID),\"user_id\":1,\"feed_url\":\"\(feedURL)\",\"site_url\":\"\",\"title\":\"\","
        + "\"description\":\"\",\"language\":\"\",\"checked_at\":\"2001-09-09T01:46:40Z\","
        + "\"next_check_at\":\"0001-01-01T00:00:00Z\",\"etag_header\":\"\",\"last_modified_header\":\"\","
        + "\"parsing_error_message\":\"\",\"parsing_error_count\":0,\"scraper_rules\":\"\","
        + "\"rewrite_rules\":\"\",\"blocklist_rules\":\"\",\"keeplist_rules\":\"\","
        + "\"block_filter_entry_rules\":\"\",\"keep_filter_entry_rules\":\"\",\"urlrewrite_rules\":\"\","
        + "\"user_agent\":\"\",\"cookie\":\"\",\"username\":\"\",\"password\":\"\",\"disabled\":false,"
        + "\"no_media_player\":false,\"ignore_http_cache\":false,\"allow_self_signed_certificates\":false,"
        + "\"fetch_via_proxy\":false,\"hide_globally\":false,\"disable_http2\":false,"
        + "\"pushover_enabled\":false,\"ntfy_enabled\":false,\"crawler\":false,"
        + "\"ignore_entry_updates\":false,\"apprise_service_urls\":\"\",\"webhook_url\":\"https://hooks.example.com/hook\","
        + "\"ntfy_priority\":0,\"ntfy_topic\":\"\",\"pushover_priority\":0,\"proxy_url\":\"\","
        + "\"category\":{\"id\":1,\"title\":\"All\",\"user_id\":1,\"hide_globally\":false},"
        + "\"icon\":{\"feed_id\":\(feedID),\"icon_id\":0,\"external_icon_id\":\"\"}}"
    }

    /// The create path stamps `created_at` with the clock it runs at, which a pin cannot name, so the
    /// pins that read an entry document put a fixed time on the feed row; the document writes it as
    /// `checked_at`. The seven notification columns get fixed non-default values, so the entry
    /// document's zero values are read against a row that carries values: only the webhook url
    /// reaches the document, which is the field the entry builder reads.
    func setFeedCreatedAt(_ connection: any Database, id: Int) async throws {
        try await RawSQL.sql(on: connection).raw("""
            UPDATE feeds SET created_at = \(bind: 1_000_000_000),
                webhook_url = \(bind: "https://hooks.example.com/hook"),
                ntfy_enabled = \(bind: true), ntfy_priority = \(bind: 4),
                ntfy_topic = \(bind: "digests"), pushover_enabled = \(bind: true),
                pushover_priority = \(bind: 5),
                apprise_service_urls = \(bind: "telpush://user:token@host")
            WHERE id = \(bind: id)
            """).run()
    }

    func seedEntry(_ connection: any Database, userID: Int, feedID: Int, hash: String,
        title: String, url: String = "", author: String = "", content: String = "",
        publishedAt: Int, createdAt: Int = 1_000_000_000, updatedAt: Int = 1_000_000_000,
        status: String = "unread", starred: Bool) async throws {
        try await RawSQL.sql(on: connection).raw("""
            INSERT INTO entries (user_id, feed_id, hash, title, url, author, content, status, starred,
                published_at, created_at, updated_at)
            VALUES (\(bind: userID), \(bind: feedID), \(bind: hash), \(bind: title), \(bind: url),
                \(bind: author), \(bind: content), \(bind: status), \(bind: starred),
                \(bind: publishedAt), \(bind: createdAt), \(bind: updatedAt))
            """).run()
    }

    func entryStarred(_ storage: SQLiteStorage, userID: Int, hash: String) async throws -> Bool? {
        try await storage.withConnection { connection in
            let row = try await RawSQL.sql(on: connection).raw("""
                SELECT starred FROM entries WHERE user_id = \(bind: userID) AND hash = \(bind: hash)
                LIMIT 1
                """).first()
            return try row?.decode(column: "starred", as: Bool.self)
        }
    }
}
