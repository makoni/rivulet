import Fluent
import Foundation
import Testing
@testable import RivuletCore

/// Per-feed retention ages (issue 101): the effective age of a feed for a status is the feed's own
/// value when it has one, otherwise the global policy value. The reference has no per-feed rule, so
/// every rule pinned here is this port's own addition.
///
/// What these pins can fail on, each checked by patching the rule and reverting: that the archive
/// reads the feed's own column rather than the global age (dropping the `COALESCE` answers the global
/// value for every feed); that it reads the column of the status it is given (using the read column
/// for the unread pass answers the wrong half here); that a negative effective age means never
/// (dropping `>= 0` makes a negative age archive everything); that a zero age clamps to one day
/// (dropping `MAX(..., 1)` archives an entry the age should keep); that a negative global age no
/// longer skips the pass (restoring the `>= 0` guard in `run` answers nothing for that status); that
/// the batch size counts across feeds oldest first; and that starred entries are kept.
///
/// Each pin seeds two feeds — the one the pin names and one with no override — so a rule applied to
/// every feed, rather than to the feed the value is on, answers the wrong half. The seeding style is
/// the one `RetentionTests` uses: the fixtures backdate `created_at` against a fixed `now`.
@Suite struct RetentionPerFeedTests {
    /// Fixed "now", as in `RetentionTests`; the fixtures backdate `created_at` against it.
    private let now = 1_750_000_000

    @Test func readOverrideShorterThanTheGlobalAppliesToItsFeedOnly() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (pinned: Int, plain: Int) in
                let (userID, categoryID) = try await account(connection)
                let pinned = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://pinned.example/feed", readDays: 30)
                let plain = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://plain.example/feed")
                let pinnedEntry = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-read", status: .read, hoursAgo: 40 * 24)
                let plainEntry = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-read", status: .read, hoursAgo: 40 * 24)
                return (pinnedEntry, plainEntry)
            }

            // The patch this catches: the selection using the global age for every feed, which would
            // keep both entries at 40 days. Only the feed with the shorter age is archived.
            let counts = try await Retention().run(on: storage, now: now)
            #expect(counts.read == 1)
            #expect(try await kept(storage, id: ids.pinned) == false)
            #expect(try await kept(storage, id: ids.plain))
        }
    }

    @Test func readOverrideLongerThanTheGlobalKeepsItsFeedsEntry() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (pinned: Int, plain: Int) in
                let (userID, categoryID) = try await account(connection)
                let pinned = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://pinned.example/feed", readDays: 100)
                let plain = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://plain.example/feed")
                let pinnedEntry = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-read", status: .read, hoursAgo: 70 * 24)
                let plainEntry = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-read", status: .read, hoursAgo: 70 * 24)
                return (pinnedEntry, plainEntry)
            }

            // The patch this catches: an archive that ignores the feed's own age, which would archive
            // the 70-day entry of the pinned feed as well under the 60-day global.
            let counts = try await Retention().run(on: storage, now: now)
            #expect(counts.read == 1)
            #expect(try await kept(storage, id: ids.pinned))
            #expect(try await kept(storage, id: ids.plain) == false)
        }
    }

    @Test func negativeReadOverrideKeepsThatFeedsEntries() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (pinned: Int, plain: Int) in
                let (userID, categoryID) = try await account(connection)
                let pinned = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://pinned.example/feed", readDays: -1)
                let plain = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://plain.example/feed")
                let pinnedEntry = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-read", status: .read, hoursAgo: 100 * 24)
                let plainEntry = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-read", status: .read, hoursAgo: 100 * 24)
                return (pinnedEntry, plainEntry)
            }

            // The patch this catches: dropping the `>= 0` test, which makes the negative age a cutoff
            // in the past and archives the pinned feed's entry too.
            let counts = try await Retention().run(on: storage, now: now)
            #expect(counts.read == 1)
            #expect(try await kept(storage, id: ids.pinned))
            #expect(try await kept(storage, id: ids.plain) == false)
        }
    }

    @Test func negativeGlobalAgeStillRunsForFeedsWithAnOverride() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (pinned: Int, plain: Int) in
                let (userID, categoryID) = try await account(connection)
                let pinned = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://pinned.example/feed", readDays: 10)
                let plain = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://plain.example/feed")
                let pinnedEntry = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-read", status: .read, hoursAgo: 20 * 24)
                let plainEntry = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-read", status: .read, hoursAgo: 20 * 24)
                return (pinnedEntry, plainEntry)
            }

            // The patch this catches: the guard that skipped a status when the global age was
            // negative. The pass runs, and only the feed that says otherwise is cleaned.
            let policy = RetentionPolicy(readEntryAgeDays: -1, unreadEntryAgeDays: 180, batchSize: 10_000)
            let counts = try await Retention(policy: policy).run(on: storage, now: now)
            #expect(counts.read == 1)
            #expect(try await kept(storage, id: ids.pinned) == false)
            #expect(try await kept(storage, id: ids.plain))
        }
    }

    @Test func zeroOverrideClampsToOneDay() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (old: Int, fresh: Int, plain: Int) in
                let (userID, categoryID) = try await account(connection)
                let pinned = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://pinned.example/feed", readDays: 0)
                let plain = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://plain.example/feed")
                let old = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-old", status: .read, hoursAgo: 25)
                let fresh = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-fresh", status: .read, hoursAgo: 2)
                let plainEntry = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-old", status: .read, hoursAgo: 25)
                return (old, fresh, plainEntry)
            }

            // The patch this catches: the missing `MAX(..., 1)`, which would read the zero age as a
            // cutoff at `now` and archive the two-hour-old entry of the pinned feed.
            let counts = try await Retention().run(on: storage, now: now)
            #expect(counts.read == 1)
            #expect(try await kept(storage, id: ids.old) == false)
            #expect(try await kept(storage, id: ids.fresh))
            #expect(try await kept(storage, id: ids.plain))
        }
    }

    @Test func unreadOverrideAppliesToUnreadEntriesOnly() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (read: Int, unread: Int,
                plainRead: Int, plainUnread: Int) in
                let (userID, categoryID) = try await account(connection)
                let pinned = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://pinned.example/feed", unreadDays: 1)
                let plain = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://plain.example/feed")
                let pinnedRead = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-read", status: .read, hoursAgo: 2 * 24)
                let pinnedUnread = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-unread", status: .unread, hoursAgo: 2 * 24)
                let plainRead = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-read", status: .read, hoursAgo: 2 * 24)
                let plainUnread = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-unread", status: .unread, hoursAgo: 2 * 24)
                return (pinnedRead, pinnedUnread, plainRead, plainUnread)
            }

            // The patch this catches: the archive reading the read column for the unread pass, which
            // would answer the 60-day global for the pinned feed's unread entry, or the wrong status
            // for its read entry.
            let counts = try await Retention().run(on: storage, now: now)
            #expect(counts.read == 0)
            #expect(counts.unread == 1)
            #expect(try await kept(storage, id: ids.read))
            #expect(try await kept(storage, id: ids.unread) == false)
            #expect(try await kept(storage, id: ids.plainRead))
            #expect(try await kept(storage, id: ids.plainUnread))
        }
    }

    @Test func starredEntriesAreKeptUnderAnOverride() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (starred: Int, unstarred: Int,
                plain: Int) in
                let (userID, categoryID) = try await account(connection)
                let pinned = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://pinned.example/feed", readDays: 1)
                let plain = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://plain.example/feed")
                let starred = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-starred", status: .read, hoursAgo: 2 * 24, starred: true)
                let unstarred = try await entry(connection, userID: userID, feedID: pinned,
                    hash: "pinned-unstarred", status: .read, hoursAgo: 2 * 24)
                let plainEntry = try await entry(connection, userID: userID, feedID: plain,
                    hash: "plain-read", status: .read, hoursAgo: 2 * 24)
                return (starred, unstarred, plainEntry)
            }

            // The patch this catches: dropping `starred = 0`, which would take the starred entry of
            // the pinned feed with its unstarred one; the unstarred half shows the override does
            // archive, so the pin is not satisfied by an override that archived nothing.
            let counts = try await Retention().run(on: storage, now: now)
            #expect(counts.read == 1)
            #expect(try await kept(storage, id: ids.starred))
            #expect(try await kept(storage, id: ids.unstarred) == false)
            #expect(try await kept(storage, id: ids.plain))
        }
    }

    @Test func batchSizeCountsAcrossFeedsOldestFirst() async throws {
        try await withMigratedStorage { _, storage in
            let ids = try await storage.withConnection { connection -> (older: Int, younger: Int) in
                let (userID, categoryID) = try await account(connection)
                let first = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://first.example/feed", readDays: 10)
                let second = try await feed(connection, userID: userID, categoryID: categoryID,
                    url: "https://second.example/feed", readDays: 10)
                let olderEntry = try await entry(connection, userID: userID, feedID: first,
                    hash: "first-read", status: .read, hoursAgo: 12 * 24)
                let youngerEntry = try await entry(connection, userID: userID, feedID: second,
                    hash: "second-read", status: .read, hoursAgo: 11 * 24)
                return (olderEntry, youngerEntry)
            }

            // The patch this catches: a limit applied per feed rather than across them, which would
            // take one entry from each feed; the order rule is the other half, which would take the
            // younger entry instead.
            let policy = RetentionPolicy(readEntryAgeDays: 60, unreadEntryAgeDays: 180, batchSize: 1)
            let counts = try await Retention(policy: policy).run(on: storage, now: now)
            #expect(counts.read == 1)
            #expect(try await kept(storage, id: ids.older) == false)
            #expect(try await kept(storage, id: ids.younger))
        }
    }

    // MARK: - Setup

    private func account(_ connection: any Database) async throws -> (userID: Int, categoryID: Int) {
        let userID = try await seedUser(connection)
        return (userID, try await seedCategory(connection, userID: userID, title: "Tech"))
    }

    /// Seeds a feed with its own ages, written through the model the repositories read.
    private func feed(_ connection: any Database, userID: Int, categoryID: Int, url: String,
        readDays: Int? = nil, unreadDays: Int? = nil) async throws -> Int {
        let feeds = FeedRepository(connection)
        let feed = try await feeds.create(userID: userID, categoryID: categoryID, url: url)
        feed.archiveReadDays = readDays
        feed.archiveUnreadDays = unreadDays
        try await feeds.save(feed: feed)
        return try #require(feed.id)
    }

    /// Seeds an entry and backdates its `created_at` to `hoursAgo` hours before the fixed `now`.
    @discardableResult
    private func entry(_ connection: any Database, userID: Int, feedID: Int, hash: String,
        status: EntryStatus, hoursAgo: Int, starred: Bool = false) async throws -> Int {
        let id = try await seedEntry(connection, userID: userID, feedID: feedID, hash: hash,
            status: status, starred: starred)
        try await backdateCreatedAt(connection, id: id, createdAt: now - hoursAgo * 3_600)
        return id
    }

    /// Whether the entry is still stored after the pass.
    private func kept(_ storage: SQLiteStorage, id: Int) async throws -> Bool {
        try await storage.withConnection { connection in
            try await EntryRepository(connection).fetch(id: id) != nil
        }
    }
}
