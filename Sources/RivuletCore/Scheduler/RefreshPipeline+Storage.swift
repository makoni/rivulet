// Ported from Miniflux internal/reader/handler/handler.go (Apache-2.0); adapted for Swift/SQLite.

import FluentKit

/// The two SQLite phases of a refresh. No connection is held during HTTP requests or parsing.
extension RefreshPipeline {
    struct Settings: Equatable, Sendable {
        let url, siteURL, userAgent, scraperRules: String
        let crawler, ignoreHTTPCache, fetchViaProxy: Bool

        init(_ feed: Feed) {
            url = feed.url
            siteURL = feed.siteURL.isEmpty ? feed.url : feed.siteURL
            userAgent = feed.userAgent
            scraperRules = feed.scraperRules
            crawler = feed.crawler
            ignoreHTTPCache = feed.ignoreHTTPCache
            fetchViaProxy = feed.fetchViaProxy
        }
    }

    struct Snapshot: Sendable {
        let userID, feedID, revision, checkedAt, weeklyCount: Int
        let settings: Settings
        let etag, lastModified: String
        let hasIcon: Bool
    }

    func snapshot(userID: Int, feedID: Int) async throws -> Snapshot {
        try await storage.withConnection { connection in
            let feeds = FeedRepository(connection)
            guard let feed = try await feeds.fetch(userID: userID, id: feedID) else {
                throw StorageError.feedNotFound(id: feedID)
            }
            let now = clock.now()
            let count = nextCheck.mode == .entryFrequency
                ? try await feeds.weeklyEntryCount(userID: userID, feedID: feedID, now: now) : 0
            return Snapshot(userID: userID, feedID: feedID, revision: feed.refreshRevision,
                checkedAt: now, weeklyCount: count, settings: Settings(feed), etag: feed.etag,
                lastModified: feed.lastModified, hasIcon: feed.iconID != nil)
        }
    }

    func needsScrape(feedID: Int, hash: String) async throws -> Bool {
        try await storage.withConnection { connection in
            try await EntryRepository(connection).isNewEntry(feedID: feedID, hash: hash)
        }
    }

    /// Recorded feed errors commit like successful checks. Database errors throw inside the
    /// transaction so that entries, the icon and the schedule roll back together.
    func write(_ prepared: Prepared, for feed: Snapshot, forceRefresh: Bool) async throws -> RefreshOutcome {
        try await storage.withTransaction { connection in
            try await commit(prepared, for: feed, forceRefresh: forceRefresh, on: connection)
        }.get()
    }

    struct FeedSettingsChanged: Error, CustomStringConvertible {
        let description = "The feed settings changed during the refresh. Retry with the current settings."
    }

    private func commit(_ prepared: Prepared, for feed: Snapshot, forceRefresh: Bool,
        on connection: any Database) async throws -> Result<RefreshOutcome, any Error> {
        let feeds = FeedRepository(connection)
        guard let current = try await feeds.fetch(userID: feed.userID, id: feed.feedID) else {
            throw StorageError.feedNotFound(id: feed.feedID)
        }
        guard Settings(current) == feed.settings else { throw FeedSettingsChanged() }
        let ownsRevision = current.refreshRevision == feed.revision
        switch prepared.result {
        case .failure(let error):
            if ownsRevision {
                try await feeds.recordParsingError(feedID: feed.feedID, message: Self.failureMessage(error),
                    nextCheckAt: prepared.nextCheckAt, checkedAt: feed.checkedAt)
            }
            return .failure(error)
        case .success(let update):
            let hashes = try await merge(update.entries, feed: feed, on: connection,
                updateExisting: ownsRevision && (forceRefresh || !feed.settings.crawler))
            if ownsRevision {
                if let icon = update.icon, forceRefresh || current.iconID == nil {
                    try await IconChecker.store(icon, feedID: feed.feedID, icons: IconRepository(connection))
                }
                try await feeds.recordFetch(feedID: feed.feedID, etag: update.etag,
                    lastModified: update.lastModified, nextCheckAt: prepared.nextCheckAt,
                    checkedAt: feed.checkedAt, siteURL: feed.settings.siteURL)
            }
            let next = ownsRevision ? prepared.nextCheckAt : (current.nextCheckAt ?? prepared.nextCheckAt)
            return .success(RefreshOutcome(conditionalHit: update.conditionalHit,
                newEntryHashes: hashes.new, updatedEntryHashes: hashes.updated, nextCheckAt: next))
        }
    }

    private func merge(_ inputs: [EntryInput], feed: Snapshot, on connection: any Database,
        updateExisting: Bool) async throws -> (new: [String], updated: [String]) {
        let entries = EntryRepository(connection)
        var new: [String] = []
        var updated: [String] = []
        for input in inputs {
            switch try await entries.upsert(userID: feed.userID, feedID: feed.feedID, input: input,
                updateExisting: updateExisting) {
            case .created: new.append(input.hash)
            case .updated: updated.append(input.hash)
            case .existing, .tombstoned: break
            }
        }
        return (new, updated)
    }
}
