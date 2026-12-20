// Ported from Miniflux internal/reader/handler/handler.go `RefreshFeed` (Apache-2.0); adapted for
// Swift/SQLite.

import FluentKit
import Foundation

/// The refresh path for one feed: the caller the fetcher, the parser, the sanitizer and the storage
/// layer have been waiting for.  The order is the reference's (`RefreshFeed`,
/// `internal/reader/handler/handler.go` at commit `c4d54f87`): read the row through the user-scoped
/// lookup, stamp the check time and the schedule, build the request, fetch, recompute the schedule
/// for a rate-limited answer, then either record the failure or read the body, parse, sanitize and
/// store each entry, run the checker for the feed, and write the fetch state. Three things are
/// different here, recorded in `docs/parity.md`: every write of one refresh commits in one
/// transaction, the failure record is committed before its error leaves, and the clock is the
/// injected seam rather than a `time.Now()` read inside the functions. The user rules the reference
/// applies in its processor — filters and rewrite — are later stages, and so are the duplicate check
/// and the reading time; the scraper rules and the entry-update gate the crawler flag decides run
/// here — the scrape reads the page with the rules or, when they do not apply to it, with readability —
/// while the minification the reference applies to the extracted content is recorded in
/// `docs/parity.md` as not ported.  - See:
/// ``Clock`` for the injected instant, ``NextCheckPolicy`` for the scheduling rule.
public struct RefreshPipeline: Sendable {
    private let storage: SQLiteStorage
    private let fetcher: Fetcher
    private let options: FetcherOptions
    private let nextCheck: NextCheckPolicy
    private let clock: any Clock
    private let sanitizerOptions: SanitizerOptions
    private let scraper: Scraper
    private let dispatcher: IntegrationDispatcher?

    /// Creates a pipeline for fetching and storing entries from one feed at a time.
    ///
    /// - Parameters:
    ///   - storage: The database containing feeds and entries.
    ///   - fetcher: The HTTP client for feeds, article pages and icons.
    ///   - options: The request settings used to fetch those resources.
    ///   - nextCheck: The policy that schedules the next refresh.
    ///   - clock: The clock used for refresh timestamps and scheduling.
    ///   - dispatcher: Sends notifications for new entries after commit. Omit to disable notifications.
    public init(storage: SQLiteStorage, fetcher: Fetcher, options: FetcherOptions,
        nextCheck: NextCheckPolicy, clock: any Clock, dispatcher: IntegrationDispatcher? = nil) {
        self.storage = storage
        self.fetcher = fetcher
        self.options = options
        self.nextCheck = nextCheck
        self.clock = clock
        self.sanitizerOptions = SanitizerOptions()
        self.scraper = Scraper(fetcher: fetcher, options: options)
        self.dispatcher = dispatcher
    }

    /// Refreshes one feed of one user.  - Parameters: - userID: The user the feed belongs to; a
    /// feed of another user is the typed error. - feedID: The feed to refresh. - forceRefresh: The
    /// forced path, which no production caller in this port takes: the batch and the tick call the
    /// pipeline through ``JobRunner``, which is the reference's worker path and passes the flag as
    /// false. The flag is read in three places, as the reference reads it: it keeps the stored
    /// validators out of the request, it decides which branch runs, and it selects which
    /// half of the checker runs. - Returns: What the refresh produced, as
    /// ``RefreshOutcome``. - Throws: The typed failure the reference reports on this path:
    /// the feed not found, the fetch error, or the parse error. The failure record is
    /// committed before the error is thrown, so the caller sees the row the reference would
    /// have written.
    ///
    /// When the pipeline has a dispatcher, the hashes this refresh inserted are started on it through
    /// `startPush` after the transaction commits, and the caller is not waited for by the send — that is
    /// the reference's `go`, recorded in `docs/parity.md`. Nothing is started for a refresh that inserted
    /// nothing, and the send is tracked by the dispatcher, so its `shutdown()` can cut it short.
    public func refresh(userID: Int, feedID: Int, forceRefresh: Bool = false)
        async throws -> RefreshOutcome {
        let result = try await storage.withTransaction { connection in
            try await refreshInsideTransaction(connection, userID: userID, feedID: feedID,
                forceRefresh: forceRefresh)
        }
        switch result {
        case .completed(let outcome):
            if let dispatcher, !outcome.newEntryHashes.isEmpty {
                await dispatcher.startPush(userID: userID, feedID: feedID,
                    entryHashes: outcome.newEntryHashes)
            }
            return outcome
        case .recorded(let error):
            throw error
        }
    }

    /// What the transaction answers with: the outcome, or the failure it recorded inside the
    /// transaction so the commit still carries it.
    private enum TransactionResult: Sendable {
        case completed(RefreshOutcome)
        case recorded(any Error & Sendable)
    }

    private func refreshInsideTransaction(_ connection: any Database, userID: Int, feedID: Int,
        forceRefresh: Bool) async throws -> TransactionResult {
        let feeds = FeedRepository(connection)
        guard let feed = try await feeds.fetch(userID: userID, id: feedID) else {
            return .recorded(StorageError.feedNotFound(id: feedID))
        }
        let checkedAt = clock.now()
        // `CheckedNow`: the check time, and the feed URL in place of an empty site URL.
        let siteURL = feed.siteURL.isEmpty ? feed.url : feed.siteURL
        // The reference reads the weekly count before the schedule, and only for the mode that
        // divides by it, so the other mode passes 0 and the number reads nothing.
        let weeklyCount = nextCheck.mode == .entryFrequency
            ? try await feeds.weeklyEntryCount(userID: userID, feedID: feedID, now: checkedAt)
            : 0
        let nextCheckAt = nextCheck.nextCheckAt(now: checkedAt, weeklyCount: weeklyCount,
            refreshDelay: .zero)

        guard let url = URL(string: feed.url) else {
            let error = FetchError.invalidURL(feed.url)
            try await recordFailure(feeds, feedID, error, nextCheckAt, checkedAt)
            return .recorded(error)
        }
        let state = fetchState(feedID: feedID, feed: feed, url: url)

        switch try await fetchAttempt(feeds, state, feedID, forceRefresh: forceRefresh,
            nextCheckAt, checkedAt) {
        case .failure(let error):
            return .recorded(error)
        case .success(let response):
            return try await handleResponse(connection, feeds, feed, state, response, userID,
                feedID, weeklyCount, siteURL, nextCheckAt, checkedAt,
                forceRefresh: forceRefresh)
        }
    }

    /// The fetch state as the row holds it, for the request builder and the conditional check.
    private func fetchState(feedID: Int, feed: Feed, url: URL) -> FeedFetchState {
        FeedFetchState(feedID: feedID, url: url, etag: feed.etag,
            lastModified: feed.lastModified, userAgent: feed.userAgent,
            ignoreHTTPCache: feed.ignoreHTTPCache, fetchViaProxy: feed.fetchViaProxy)
    }

    /// The fetch attempt, ending with the failure record when the transport fails.
    private func fetchAttempt(_ feeds: FeedRepository, _ state: FeedFetchState, _ feedID: Int,
        forceRefresh: Bool, _ nextCheckAt: Int, _ checkedAt: Int) async throws
        -> Result<FetchResponse, any Error & Sendable> {
        // A transport failure is recorded like the status failures below: the reference records
        // every fetch error through the same statement.
        do {
            let request = try FetchRequestBuilder(options: options).build(feed: state,
                forceRefresh: forceRefresh)
            return .success(try await fetcher.fetch(request))
        } catch let error as FetchError {
            try await recordFailure(feeds, feedID, error, nextCheckAt, checkedAt)
            return .failure(error)
        }
    }

    /// What the answer produces: the decision, in the reference's order.
    private func handleResponse(_ connection: any Database, _ feeds: FeedRepository, _ feed: Feed,
        _ state: FeedFetchState, _ response: FetchResponse, _ userID: Int, _ feedID: Int,
        _ weeklyCount: Int, _ siteURL: String, _ nextCheckAt: Int, _ checkedAt: Int,
        forceRefresh: Bool) async throws -> TransactionResult {
        // The reference recomputes the schedule for a rate-limited answer before it reports the
        // failure, so the `Retry-After` delay can move the schedule on the failure path.
        var nextCheckAt = nextCheckAt
        if response.isRateLimited {
            nextCheckAt = nextCheck.nextCheckAt(now: checkedAt, weeklyCount: weeklyCount,
                refreshDelay: response.retryAfter(now: checkedAt))
        }
        if let error = response.error() {
            try await recordFailure(feeds, feedID, error, nextCheckAt, checkedAt)
            return .recorded(error)
        }
        if forceRefresh || response.isModified(against: state) {
            return try await processModified(connection, feeds, feed, state, response, userID,
                feedID, weeklyCount, siteURL, feed.url, nextCheckAt, checkedAt,
                forceRefresh: forceRefresh)
        }
        return try await processHit(feeds, feed, response, feedID, siteURL, nextCheckAt, checkedAt)
    }

    /// The parse-and-store branch, in the reference's order: parse, take the delay the answer
    /// carries, process the entries, run the checker for the feed, then store the validators the
    /// response produced. The delay is compared as a `Duration`, as the reference does, so a value
    /// that is not a whole number of minutes keeps its seconds; the comparison itself is pinned in
    /// ``NextCheckPolicy``. The order of those writes inside one transaction cannot be
    /// pinned, so the checker call is written where the reference has it and read as what
    /// the commit left. The checker is written with the values the row holds — the site
    /// URL, already falling back to the feed URL, and the user agent — and with the icon
    /// URL the parse produced, which is what the reference puts on the model it read before it
    /// builds the checker. `feedURL` is the value the row holds, which is what the
    /// reference's processor parses, and `weeklyCount` is the number read before the fetch,
    /// which is what the schedule is built from.
    private func processModified(_ connection: any Database, _ feeds: FeedRepository,
        _ feed: Feed, _ state: FeedFetchState, _ response: FetchResponse, _ userID: Int,
        _ feedID: Int, _ weeklyCount: Int, _ siteURL: String, _ feedURL: String,
        _ nextCheckAt: Int, _ checkedAt: Int, forceRefresh: Bool) async throws
        -> TransactionResult {
        let parsed: ParsedFeed
        do {
            parsed = try FeedParser.parse(baseURL: response.effectiveURL.absoluteString,
                data: response.body, now: parsedDate(checkedAt))
        } catch let error as ParserError {
            try await recordFailure(feeds, feedID, error, nextCheckAt, checkedAt)
            return .recorded(error)
        }

        let delay = max(max(Duration.seconds(parsed.ttlMinutes * 60), response.cacheControlMaxAge),
            response.expires(now: checkedAt))
        let nextCheckAt = nextCheck.nextCheckAt(now: checkedAt, weeklyCount: weeklyCount,
            refreshDelay: delay)
        let hashes = try await processEntries(parsed, connection, userID, feedID, siteURL, feedURL,
            scrape: ScrapeSettings(crawler: feed.crawler, rules: feed.scraperRules,
                userAgent: feed.userAgent, forceRefresh: forceRefresh))

        // The checker for this feed, in the reference's order — after the entry loop. It
        // runs on the connection that opened the transaction, so the row and the mapping
        // it writes belong to the same commit, and it takes the values the row holds
        // with the icon URL the parse produced.
        let checker = IconChecker(fetcher: fetcher, options: options,
            icons: IconRepository(connection), feedID: feedID, websiteURL: siteURL,
            feedIconURL: parsed.iconURL, userAgent: feed.userAgent)
        if forceRefresh {
            await checker.updateOrCreate()
        } else {
            await checker.createIfMissing()
        }

        try await feeds.recordFetch(feedID: feedID, etag: response.etag,
            lastModified: response.lastModified, nextCheckAt: nextCheckAt, checkedAt: checkedAt,
            siteURL: siteURL)
        return .completed(RefreshOutcome(conditionalHit: response.isConditionalHit,
            newEntryHashes: hashes.new, updatedEntryHashes: hashes.updated,
            nextCheckAt: nextCheckAt))
    }

    /// The branch for an answer that was not modified: RFC9111 as the reference reads it — only
    /// `Last-Modified` can move, the stored validators otherwise stay, and the error state is
    /// reset.
    private func processHit(_ feeds: FeedRepository, _ feed: Feed, _ response: FetchResponse,
        _ feedID: Int, _ siteURL: String, _ nextCheckAt: Int, _ checkedAt: Int) async throws
        -> TransactionResult {
        try await feeds.recordFetch(feedID: feedID, etag: feed.etag,
            lastModified: response.lastModified.isEmpty ? feed.lastModified : response.lastModified,
            nextCheckAt: nextCheckAt, checkedAt: checkedAt, siteURL: siteURL)
        return .completed(RefreshOutcome(conditionalHit: response.isConditionalHit,
            newEntryHashes: [], updatedEntryHashes: [], nextCheckAt: nextCheckAt))
    }

    /// The entry loop, in the reference's order. The entries are processed oldest first, so the row
    /// created first is the one the document declares last. The parsed URLs are read once, before
    /// the loop, as the reference's processor does, and the feed half is the URL the stored row
    /// holds, which is what the reference's processor parses, not the URL the parse produced. A URL
    /// the cleaner cannot read stays as the feed wrote it. The hash is the adapter's, taken before
    /// the cleaner ran. The user rules the reference applies here — filters and rewrite — are later
    /// stages; the scraper rules and the entry-update gate the crawler flag decides are this loop.
    private func processEntries(_ parsed: ParsedFeed, _ connection: any Database, _ userID: Int,
        _ feedID: Int, _ siteURL: String, _ feedURL: String, scrape: ScrapeSettings) async throws
        -> (new: [String], updated: [String]) {
        let entries = EntryRepository(connection)
        let siteParsed = try? ParsedURL.parse(siteURL)
        let feedParsed = try? ParsedURL.parse(feedURL)
        var new: [String] = []
        var updated: [String] = []

        for entry in parsed.entries.reversed() {
            var url = entry.url
            if let input = try? ParsedURL.parse(entry.url),
                let cleaned = try? TrackingParameters.remove(base: siteParsed,
                    feed: feedParsed, input: input) {
                url = cleaned
            }

            var content = entry.content
            var base = url
            if let scraped = try await scrapeStep(entries, feedID: feedID, hash: entry.hash, url: url,
                scrape: scrape) {
                base = scraped.baseURL
                if !scraped.content.isEmpty { content = scraped.content }
            }

            let sanitized = Sanitizer.sanitize(baseURL: base, rawHTML: content,
                options: sanitizerOptions)
            let input = EntryInput(hash: entry.hash, title: entry.title, url: url,
                author: entry.author, content: sanitized,
                publishedAt: Int(entry.date.epochSeconds),
                enclosures: entry.enclosures.map {
                    EntryInput.Enclosure(url: $0.url, mimeType: $0.mimeType, size: $0.size)
                })
            // The reference updates an existing entry unless the crawler is on and the refresh is not
            // forced; `ignore_entry_updates` is the other half of that gate and has no column here.
            switch try await entries.upsert(userID: userID, feedID: feedID, input: input,
                updateExisting: scrape.forceRefresh || !scrape.crawler) {
            case .created:
                new.append(input.hash)
            case .updated:
                updated.append(input.hash)
            case .existing, .tombstoned:
                break
            }
        }
        return (new, updated)
    }

    /// What the scrape step reads from the feed row, and whether the refresh is forced.
    private struct ScrapeSettings {
        let crawler: Bool
        let rules: String
        let userAgent: String
        let forceRefresh: Bool
    }

    /// The scrape step as the reference's processor runs it: a crawler feed, a new entry or a forced
    /// refresh, and nothing else is scraped. A failure leaves the content the feed carried, and so does
    /// an empty answer, which comes from rules that select nothing or from a page the parser refuses:
    /// readability otherwise answers at least `<div></div>`, so what it extracts replaces the entry
    /// content. `nil` is the case where the entry content is used as it came from the document.
    private func scrapeStep(_ entries: EntryRepository, feedID: Int, hash: String, url: String,
        scrape: ScrapeSettings) async throws -> (baseURL: String, content: String)? {
        guard scrape.crawler else { return nil }
        let entryIsNew = try await entries.isNewEntry(feedID: feedID, hash: hash)
        guard entryIsNew || scrape.forceRefresh else { return nil }
        // The reference logs the scrape failure and goes on with the entry content; Rivulet reports
        // nothing here because this path has no logger seam.
        return try? await scraper.scrape(pageURL: url, rules: scrape.rules,
            userAgent: scrape.userAgent)
    }

    /// The failure record the reference writes on this path: message, counter, check time and the
    /// schedule as it stood, with no validators.
    private func recordFailure(_ feeds: FeedRepository, _ feedID: Int,
        _ error: any Error & Sendable, _ nextCheckAt: Int, _ checkedAt: Int) async throws {
        try await feeds.recordParsingError(feedID: feedID, message: String(describing: error),
            nextCheckAt: nextCheckAt, checkedAt: checkedAt)
    }

    /// The clock instant as the adapters read it: the date the parse resolves to when an entry has
    /// no date of its own.
    private func parsedDate(_ checkedAt: Int) -> ParsedDate {
        ParsedDate(epochSeconds: Int64(checkedAt), nanoseconds: 0, zoneName: "UTC",
            zoneOffsetSeconds: 0)
    }
}
