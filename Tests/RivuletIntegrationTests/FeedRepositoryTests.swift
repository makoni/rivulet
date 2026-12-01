import Foundation
import Fluent
import FluentSQLiteDriver
import SQLKit
import Testing
@testable import RivuletCore

/// CRUD round-trip and fetch-state bookkeeping for ``FeedRepository``, and the write the
/// subscription handlers use: it names only the column the caller names — the
/// title and not the category, so each half is read on a row whose other column already holds a
/// value and a patch that wrote the column the caller did not name answered a different row. The
/// failure reported for a row the read does not find is pinned by another test in this suite, which
/// the probe driver has no patch for. The scraper settings are pinned on both sides of the write: the
/// defaults the create gives the two columns the schema has, and the values the row read answers back
/// through the model fields the columns map to.
///
/// What these pins cannot show is named here: the single-row limit of the reads; the statement the
/// reference's whole-row write builds, which no answer here can tell from a write that set only the
/// columns the row already held; the two stamps, which the clock answers within the same second as
/// the create, so no pin can tell the write's time from the create's or a patch that moved the
/// create stamp; and the rules the port names rather than the reference.
@Suite struct FeedRepositoryTests {
    /// Creates a user with one category and one feed.
    private func seedFeed(_ connection: any Database) async throws -> (User, Category, Feed) {
        let users = UserRepository(connection)
        let categories = CategoryRepository(connection)
        let feeds = FeedRepository(connection)
        let user = try await users.create(username: "alice", passwordHash: "hash", isAdmin: false)
        let userID = try #require(user.id)
        let category = try await categories.create(userID: userID, title: "Tech")
        let categoryID = try #require(category.id)
        let feed = try await feeds.create(
            userID: userID,
            categoryID: categoryID,
            url: "https://example.com/feed.xml"
        )
        return (user, category, feed)
    }

    @Test func createAppliesTheUpstreamDefaults() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let before = nowInSeconds()
                let feed = try await seedFeed(connection).2
                let after = nowInSeconds()
                let id = try #require(feed.id)

                // Re-read through a fresh fetch: the assertions prove the stored defaults.
                let stored = try await FeedRepository(connection).fetch(id: id)
                #expect(stored?.id == id)
                #expect(stored?.url == "https://example.com/feed.xml")
                #expect(stored?.siteURL == "")
                #expect(stored?.title == "")
                #expect(stored?.feedDescription == "")
                #expect(stored?.iconID == nil)
                #expect(stored?.etag == "")
                #expect(stored?.lastModified == "")
                #expect(stored?.checkInterval == 60)
                #expect(stored?.parsingErrorCount == 0)
                #expect(stored?.parsingErrorMessage == "")
                #expect(stored?.userAgent == "")
                #expect(stored?.disabled == false)
                #expect(stored?.fetchedAt == nil)
                #expect(stored?.createdAt == stored?.updatedAt)

                // The seven notification columns: the create writes the column defaults, which the
                // pin reads apart from the values a patch that wrote the wrong default would answer.
                #expect(stored?.webhookURL == "")
                #expect(stored?.ntfyEnabled == false)
                #expect(stored?.ntfyPriority == 3)
                #expect(stored?.ntfyTopic == "")
                #expect(stored?.pushoverEnabled == false)
                #expect(stored?.pushoverPriority == 0)
                #expect(stored?.appriseServiceURLs == "")
                #expect((stored?.nextCheckAt ?? -1) >= before)
                #expect((stored?.nextCheckAt ?? -1) <= after)
            }
        }
    }

    @Test func thePerFeedFetchSettingsRoundTrip() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let feed = try await seedFeed(connection).2
                let feedID = try #require(feed.id)

                // Upstream defaults for both flags: false.
                let created = try await feeds.fetch(id: feedID)
                #expect(created?.ignoreHTTPCache == false)
                #expect(created?.fetchViaProxy == false)

                feed.ignoreHTTPCache = true
                feed.fetchViaProxy = true
                try await feed.save(on: connection)

                let stored = try await feeds.fetch(id: feedID)
                #expect(stored?.ignoreHTTPCache == true)
                #expect(stored?.fetchViaProxy == true)
            }
        }
    }

    @Test func theNotificationColumnsRoundTripThroughTheModelRead() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let feed = try await seedFeed(connection).2
                let feedID = try #require(feed.id)

                // Each column carries a value the column default is not, so a patch that wrote one
                // field to another column answers a row the pin can tell apart.
                feed.webhookURL = "https://hooks.example.com/hook"
                feed.ntfyEnabled = true
                feed.ntfyPriority = 4
                feed.ntfyTopic = "digests"
                feed.pushoverEnabled = true
                feed.pushoverPriority = 5
                feed.appriseServiceURLs = "telpush://user:token@host"
                try await feed.save(on: connection)

                let stored = try await feeds.fetch(id: feedID)
                #expect(stored?.webhookURL == "https://hooks.example.com/hook")
                #expect(stored?.ntfyEnabled == true)
                #expect(stored?.ntfyPriority == 4)
                #expect(stored?.ntfyTopic == "digests")
                #expect(stored?.pushoverEnabled == true)
                #expect(stored?.pushoverPriority == 5)
                #expect(stored?.appriseServiceURLs == "telpush://user:token@host")
            }
        }
    }

    @Test func theCrawlerFlagAndScraperRulesDecodeThroughTheModelRead() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let (user, _, feed) = try await seedFeed(connection)
                let userID = try #require(user.id)
                let feedID = try #require(feed.id)

                // The create writes the upstream defaults for both, and the row read comes back
                // through the model fields the columns map to, which is the read the refresh path uses.
                let created = try await feeds.fetch(userID: userID, id: feedID)
                #expect(created?.crawler == false)
                #expect(created?.scraperRules == "")

                feed.crawler = true
                feed.scraperRules = "article .body"
                try await feed.save(on: connection)

                let stored = try await feeds.fetch(userID: userID, id: feedID)
                #expect(stored?.crawler == true)
                #expect(stored?.scraperRules == "article .body")
            }
        }
    }

    @Test func duplicateURLForTheSameUserIsRejected() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let (user, category, _) = try await seedFeed(connection)
                let userID = try #require(user.id)
                let categoryID = try #require(category.id)

                do {
                    _ = try await feeds.create(userID: userID, categoryID: categoryID,
                        url: "https://example.com/feed.xml")
                    Issue.record("expected the duplicate (user, url) pair to be rejected")
                } catch {
                    // UNIQUE(user_id, url) violation; driver error type is not promised.
                }
                #expect(try await feeds.list(userID: userID).count == 1)

                // The same URL is legal for another user.
                let users = UserRepository(connection)
                let categories = CategoryRepository(connection)
                let bob = try await users.create(username: "bob", passwordHash: "b", isAdmin: false)
                let bobID = try #require(bob.id)
                let bobCategory = try await categories.create(userID: bobID, title: "B")
                let bobCategoryID = try #require(bobCategory.id)
                _ = try await feeds.create(userID: bobID, categoryID: bobCategoryID,
                    url: "https://example.com/feed.xml")
                #expect(try await feeds.list(userID: bobID).count == 1)
            }
        }
    }

    @Test func fetchByIDAndByURLFindTheStoredFeed() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let (user, _, feed) = try await seedFeed(connection)
                let userID = try #require(user.id)
                let feedID = try #require(feed.id)

                #expect(try await feeds.fetch(id: feedID)?.url == "https://example.com/feed.xml")
                #expect(try await feeds.fetch(userID: userID, url: feed.url)?.id == feedID)
                #expect(try await feeds.fetch(id: 999) == nil)
                let missed = try await feeds.fetch(userID: userID,
                    url: "https://unknown.example/x")
                #expect(missed == nil)
            }
        }
    }

    @Test func listReturnsOnlyTheFeedsOfTheUser() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let users = UserRepository(connection)
                let categories = CategoryRepository(connection)
                let feeds = FeedRepository(connection)
                let alice = try await users.create(username: "alice", passwordHash: "a",
                    isAdmin: false)
                let bob = try await users.create(username: "bob", passwordHash: "b", isAdmin: false)
                let aliceID = try #require(alice.id)
                let bobID = try #require(bob.id)
                let aliceCategory = try await categories.create(userID: aliceID, title: "A")
                let bobCategory = try await categories.create(userID: bobID, title: "B")
                let aliceCategoryID = try #require(aliceCategory.id)
                let bobCategoryID = try #require(bobCategory.id)
                _ = try await feeds.create(
                    userID: aliceID,
                    categoryID: aliceCategoryID,
                    url: "https://alice.example/feed.xml"
                )
                _ = try await feeds.create(
                    userID: bobID,
                    categoryID: bobCategoryID,
                    url: "https://bob.example/feed.xml"
                )

                let aliceFeeds = try await feeds.list(userID: aliceID)
                #expect(aliceFeeds.map(\.url) == ["https://alice.example/feed.xml"])
            }
        }
    }

    @Test func recordFetchStoresStateAndResetsTheParsingErrors() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let feed = try await seedFeed(connection).2
                let feedID = try #require(feed.id)
                _ = try await feeds.recordParsingError(feedID: feedID, message: "boom one",
                    nextCheckAt: nowInSeconds(), checkedAt: 1_700_000_000)
                _ = try await feeds.recordParsingError(feedID: feedID, message: "boom two",
                    nextCheckAt: nowInSeconds(), checkedAt: 1_700_000_000)
                let nextCheckAt = nowInSeconds() + 600
                _ = try await feeds.recordFetch(
                    feedID: feedID,
                    etag: "etag-1",
                    lastModified: "Fri, 01 Jan 2026 00:00:00 GMT",
                    nextCheckAt: nextCheckAt,
                    checkedAt: 1_700_000_060,
                    siteURL: "https://example.org"
                )

                let refreshed = try await feeds.fetch(id: feedID)
                #expect(refreshed?.etag == "etag-1")
                #expect(refreshed?.lastModified == "Fri, 01 Jan 2026 00:00:00 GMT")
                #expect(refreshed?.nextCheckAt == nextCheckAt)
                // The check time and the site URL are values the caller resolves from its clock, so
                // the stored row must show the values that were passed rather than a process-clock
                // read, which is what a wrong implementation would store here.
                #expect(refreshed?.fetchedAt == 1_700_000_060)
                #expect(refreshed?.siteURL == "https://example.org")
                #expect(refreshed?.parsingErrorCount == 0)
                #expect(refreshed?.parsingErrorMessage == "")
            }
        }
    }

    @Test func recordParsingErrorKeepsTheNewestMessageAndIncrementsTheCounter() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let feed = try await seedFeed(connection).2
                let feedID = try #require(feed.id)
                _ = try await feeds.recordParsingError(feedID: feedID, message: "boom one",
                    nextCheckAt: 1_700_000_000, checkedAt: 1_700_000_000)
                _ = try await feeds.recordParsingError(feedID: feedID, message: "boom two",
                    nextCheckAt: 1_700_000_600, checkedAt: 1_700_000_900)

                let refreshed = try await feeds.fetch(id: feedID)
                #expect(refreshed?.parsingErrorCount == 2)
                #expect(refreshed?.parsingErrorMessage == "boom two")
                #expect(refreshed?.nextCheckAt == 1_700_000_600)
                // The stored check time is the value the caller passed, not a process-clock read.
                #expect(refreshed?.fetchedAt == 1_700_000_900)
            }
        }
    }

    @Test func bookkeepingForAMissingFeedIsReported() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)

                do {
                    _ = try await feeds.recordFetch(
                        feedID: 999,
                        etag: "",
                        lastModified: "",
                        nextCheckAt: 1,
                        checkedAt: 1,
                        siteURL: ""
                    )
                    Issue.record("expected recordFetch to fail for a missing feed")
                } catch let error as StorageError {
                    #expect(error == .feedNotFound(id: 999))
                }

                do {
                    _ = try await feeds.recordParsingError(feedID: 999, message: "boom",
                        nextCheckAt: 1, checkedAt: 1)
                    Issue.record("expected recordParsingError to fail for a missing feed")
                } catch let error as StorageError {
                    #expect(error == .feedNotFound(id: 999))
                }
            }
        }
    }

    @Test func updateWritesOnlyTheColumnTheCallerNames() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let categories = CategoryRepository(connection)
                let (user, _, feed) = try await seedFeed(connection)
                let userID = try #require(user.id)
                let feedID = try #require(feed.id)
                let newsRow = try await categories.create(userID: userID, title: "News")
                let news = try #require(newsRow.id)

                // A title the row already holds, written through SQL, so the value this pin reads
                // back is not the create default: a patch that wrote the column the caller did not
                // name answered something else here, which is not what the reference's request
                // carries.
                guard let sql = connection as? any SQLDatabase else {
                    throw StorageError.notSQLDatabase
                }
                try await sql.raw("UPDATE feeds SET title = 'Stored title' WHERE id = \(bind: feedID)").run()

                // The move names the category and not the title.
                let held = try #require(try await feeds.fetch(id: feedID))
                try await feeds.update(feed: held, title: nil, categoryID: news)
                let movedRow = try await feeds.fetch(id: feedID)
                let moved = try #require(movedRow)
                #expect(moved.title == "Stored title",
                    "the column the caller did not name is left as the row held it")
                #expect(moved.categoryID == news, "and the column it named is written")
                // The rename names the title and not the category, so the write that came first is
                // still there: a patch that wrote the column for a nil value answered the account's
                // default category here rather than the row the pin had moved.
                try await feeds.update(feed: moved, title: "Renamed", categoryID: nil)
                let renamedRow = try await feeds.fetch(id: feedID)
                let renamed = try #require(renamedRow)
                #expect(renamed.title == "Renamed")
                #expect(renamed.categoryID == news, "the earlier write is still there")
            }
        }
    }

    @Test func deleteRemovesTheFeed() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let feeds = FeedRepository(connection)
                let (user, _, feed) = try await seedFeed(connection)
                let feedID = try #require(feed.id)

                try await feeds.delete(id: feedID, userID: try #require(user.id))

                #expect(try await feeds.fetch(id: feedID) == nil)
            }
        }
    }
}
