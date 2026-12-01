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
///   fires on: another account's row with the same id answers 404, and the entry assertion there reads
///   the patch that takes the account out of both the guard's read and the statement;
/// - the conditions of the write statement a status assertion can read — the account through its feeds,
///   the category through those feeds, the publication time — which one patch per condition fires on: the
///   input has an unread entry in another category of the same account, one in a feed of another account,
///   and one published after the call. The account condition is read through the feed, as the reference
///   reads it, so a row that agrees with its feed's account fires on no patch that takes the account out
///   on its own: the row in another account's feed fires on the patch that takes out both the account and
///   the category;
/// - the status each answer carries: 204 for the write, 404 for a row the guard does not read, 400 for
///   the segment and for a query value a rule fails on — one patch per status.
///
/// What these pins cannot show: the storage failure each read can answer with, which this suite cannot
/// trigger; the order between the two guards the listing runs, which is pinned on the plain entry path
/// by `RestV1EntryRouteTests` because the same handler is reached here with only one id; the status
/// condition of the write, which no assertion here can fail on — a patch that took it out stamps a row
/// that is already read and answers the same status, so it is pinned by the `updated_at` assertions in
/// `EntryScopedMarkAsReadTests`; and for the write the assertion that the answer carries no document,
/// because the client does not read a body for a 204 — a patch that wrote one for that status could not
/// reach these pins, so only the status half of it is falsifiable here.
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
                try await setFeedCreatedAt(connection, id: newsFeed)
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
                // Id 3 is alice's "News": ids 1 and 2 are the default rows created with the two accounts.
                // An entry always belongs to its feed's account, so each row shows one thing the statement
                // reads: the row in another category of this account shows the category condition, and bob's
                // row in a feed of bob's shows that the write reaches only the entries of the named
                // category's feeds, read through the feeds that belong to the account — the feed filter is
                // the reference's only one. A row that agrees with its feed's account fires on no patch that
                // takes the account out on its own, so the patch that fires on bob's row here takes out both
                // the account and the category. The publication time is pinned by the test next to this one.
                let bobCategory = try await seedCategory(connection, userID: bob, title: "Bob")
                let bobFeed = try await seedFeed(connection, userID: bob, categoryID: bobCategory,
                    url: "https://example.com/bob")
                try await seedEntry(connection, userID: alice, feedID: newsFeed, hash: "h-news",
                    status: "unread")
                try await seedEntry(connection, userID: alice, feedID: otherFeed, hash: "h-other",
                    status: "unread")
                try await seedEntry(connection, userID: bob, feedID: bobFeed, hash: "h-bob",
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
                "and not the rows of a feed that belongs to another account")
        }
    }

    @Test func theMarkWriteWritesOnlyTheRowsPublishedBeforeTheCall() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
                let news = try await seedCategory(connection, userID: alice, title: "News")
                let newsFeed = try await seedFeed(connection, userID: alice, categoryID: news,
                    url: "https://example.com/news")
                // The fourth condition the statement has is the publication time, which the handler fills
                // in with the time of the call. Two unread rows of the same category and account disagree
                // on it: the one published before the call is written, the one published after it is not.
                // A patch that passed the largest time for the bound marked both here.
                try await seedEntry(connection, userID: alice, feedID: newsFeed, hash: "h-past",
                    publishedAt: nowInSeconds() - 86_400)
                try await seedEntry(connection, userID: alice, feedID: newsFeed, hash: "h-future",
                    publishedAt: nowInSeconds() + 86_400)
            }

            // Id 2 is the seeded category; id 1 is the default row created with the account.
            let response = try await request(app, base, method: .PUT,
                path: "/v1/categories/2/mark-all-as-read")
            #expect(response.status == .noContent, "the status the write path writes")
            #expect(try await entryStatus(storage, userID: 1, hash: "h-past") == "read",
                "the unread row published before the call")
            #expect(try await entryStatus(storage, userID: 1, hash: "h-future") == "unread",
                "and not the unread row of the same category published after it")
        }
    }

    @Test func theMarkWriteAnswersNotFoundForARowTheGuardDoesNotRead() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                let bob = try await seedUser(connection, username: "bob")
                try await insertKey(connection, userID: alice, token: token)
                // The row the request names, id 2, is bob's default category — the row created with his
                // account when he was seeded, while alice's default row is id 1. His feed and his unread
                // entry hang under that row, so the pair is what the status assertion reads: a patch that
                // took the account out of the guard's read answered 204 for bob's row here. The entry
                // assertion shows the write is reached only for the row the guard read; the patch that
                // fires on it takes the account out of both the guard's read and the statement.
                let bobFeed = try await seedFeed(connection, userID: bob, categoryID: 2,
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
    /// status, the hash and the fixed times: the whole `model.Entry` document in the order the
    /// reference's struct declares them, the three times as `goTime` strings for the fixed seconds,
    /// the reading time as the estimate for the empty stored content, and the nested feed as
    /// `entryFeedDocument` writes it for the feed row the fixture seeded, whose `checked_at` is the
    /// fixed creation time `setFeedCreatedAt` puts on it.
    private func entryDocument(id: Int, feedID: Int, hash: String) -> String {
        "{\"id\":\(id),\"user_id\":1,\"feed_id\":\(feedID),\"status\":\"unread\",\"hash\":\"\(hash)\","
        + "\"title\":\"\",\"url\":\"\",\"comments_url\":\"\",\"language\":\"\","
        + "\"published_at\":\"2001-09-09T01:46:40Z\",\"created_at\":\"2001-09-09T01:46:40Z\","
        + "\"changed_at\":\"2001-09-09T01:46:40Z\",\"content\":\"\",\"author\":\"\",\"share_code\":\"\","
        + "\"starred\":false,\"reading_time\":0,\"enclosures\":[],"
        + "\"feed\":\(nestedEntryFeed(feedID: feedID)),\"tags\":[]}"
    }

    /// The nested feed for this suite's feed row: the category `News` the fixture seeded, no icon row,
    /// and the reference's zero values for the fields the entry builder does not read.
    private func nestedEntryFeed(feedID: Int) -> String {
        "{\"id\":\(feedID),\"user_id\":1,\"feed_url\":\"https://example.com/news\",\"site_url\":\"\","
        + "\"title\":\"\",\"description\":\"\",\"language\":\"\",\"checked_at\":\"2001-09-09T01:46:40Z\","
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
        + "\"category\":{\"id\":2,\"title\":\"News\",\"user_id\":1,\"hide_globally\":false},"
        + "\"icon\":{\"feed_id\":\(feedID),\"icon_id\":0,\"external_icon_id\":\"\"}}"
    }

    /// The create path stamps `created_at` with the clock it runs at, which a pin cannot name, so the
    /// pin that reads an entry document puts a fixed time on the feed row; the document writes it as
    /// `checked_at`. The seven notification columns get fixed non-default values, so the entry
    /// document's zero values are read against a row that carries values: only the webhook url
    /// reaches the document, which is the field the entry builder reads.
    private func setFeedCreatedAt(_ connection: any Database, id: Int) async throws {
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
}
