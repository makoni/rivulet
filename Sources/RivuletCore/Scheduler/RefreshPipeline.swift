// Ported from Miniflux internal/reader/handler/handler.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// Fetches and processes a feed without holding a database connection across network calls.
/// The entries, icon and schedule commit together. Only newly inserted entries trigger a push.
public struct RefreshPipeline: Sendable {
    let storage: SQLiteStorage
    private let fetcher: Fetcher
    private let options: FetcherOptions
    let nextCheck: NextCheckPolicy
    let clock: any Clock
    private let scraper: Scraper
    private let dispatcher: IntegrationDispatcher?

    /// Creates a pipeline using the supplied schedule and clock. Omit the dispatcher to disable pushes.
    public init(storage: SQLiteStorage, fetcher: Fetcher, options: FetcherOptions,
        nextCheck: NextCheckPolicy, clock: any Clock, dispatcher: IntegrationDispatcher? = nil) {
        self.storage = storage
        self.fetcher = fetcher
        self.options = options
        self.nextCheck = nextCheck
        self.clock = clock
        self.scraper = Scraper(fetcher: fetcher, options: options)
        self.dispatcher = dispatcher
    }

    /// Refreshes a user's feed. A forced refresh bypasses validators and checks existing
    /// entries and icons again. The first commit for a revision owns the feed state.
    /// A slower response can still contribute new entries if the configuration matches.
    ///
    /// Fetch and parse failures are recorded before being thrown unless another refresh
    /// already advanced the revision. Cancellation before the write leaves the feed due.
    public func refresh(userID: Int, feedID: Int, forceRefresh: Bool = false)
        async throws -> RefreshOutcome {
        try Task.checkCancellation()
        let feed = try await snapshot(userID: userID, feedID: feedID)
        let prepared = try await prepare(feed, forceRefresh: forceRefresh)
        try Task.checkCancellation()
        let outcome = try await write(prepared, for: feed, forceRefresh: forceRefresh)
        if let dispatcher, !outcome.newEntryHashes.isEmpty {
            await dispatcher.startPush(userID: userID, feedID: feedID, entryHashes: outcome.newEntryHashes)
        }
        return outcome
    }

    struct Update: Sendable {
        let etag, lastModified: String
        let conditionalHit: Bool
        let entries: [EntryInput]
        let icon: IconCandidate?
    }

    struct Prepared: Sendable {
        let nextCheckAt: Int
        let result: Result<Update, any Error>
    }

    private func prepare(_ feed: Snapshot, forceRefresh: Bool) async throws -> Prepared {
        let settings = feed.settings
        var delay = Duration.zero
        func schedule() -> Int {
            nextCheck.nextCheckAt(now: feed.checkedAt, weeklyCount: feed.weeklyCount, refreshDelay: delay)
        }
        do {
            guard let url = URL(string: settings.url) else { throw FetchError.invalidURL(settings.url) }
            let state = FeedFetchState(feedID: feed.feedID, url: url, etag: feed.etag,
                lastModified: feed.lastModified, userAgent: settings.userAgent,
                ignoreHTTPCache: settings.ignoreHTTPCache, fetchViaProxy: settings.fetchViaProxy)
            let request = try FetchRequestBuilder(options: options).build(feed: state,
                forceRefresh: forceRefresh)
            let response = try await fetcher.fetch(request)
            try Task.checkCancellation()
            if response.isRateLimited { delay = response.retryAfter(now: feed.checkedAt) }
            if let error = response.error() { throw error }
            if !forceRefresh && !response.isModified(against: state) {
                let modified = response.lastModified.isEmpty ? feed.lastModified : response.lastModified
                return Prepared(nextCheckAt: schedule(), result: .success(Update(etag: feed.etag,
                    lastModified: modified, conditionalHit: response.isConditionalHit, entries: [], icon: nil)))
            }
            let parsed = try FeedParser.parse(baseURL: response.effectiveURL.absoluteString,
                data: response.body, now: ParsedDate(epochSeconds: Int64(feed.checkedAt),
                    nanoseconds: 0, zoneName: "UTC", zoneOffsetSeconds: 0))
            delay = max(.seconds(parsed.ttlMinutes * 60), response.cacheControlMaxAge,
                response.expires(now: feed.checkedAt))
            let update = try await modified(parsed, response, feed, forceRefresh: forceRefresh)
            return Prepared(nextCheckAt: schedule(), result: .success(update))
        } catch where error is FetchError || error is ParserError || error is XMLError || error is JSONError {
            return Prepared(nextCheckAt: schedule(), result: .failure(error))
        }
    }

    private func modified(_ parsed: ParsedFeed, _ response: FetchResponse, _ feed: Snapshot,
        forceRefresh: Bool) async throws -> Update {
        let settings = feed.settings
        let site = try? ParsedURL.parse(settings.siteURL)
        let source = try? ParsedURL.parse(settings.url)
        var inputs: [EntryInput] = []
        var seen: Set<String> = []
        for entry in parsed.entries.reversed() {
            try Task.checkCancellation()
            var url = entry.url
            if let input = try? ParsedURL.parse(entry.url),
                let cleaned = try? TrackingParameters.remove(base: site, feed: source, input: input) {
                url = cleaned
            }
            let scrape = settings.crawler && (forceRefresh || seen.insert(entry.hash).inserted)
            let input = try await prepareEntry(entry, url: url, feed: feed, scrape: scrape,
                forceRefresh: forceRefresh)
            inputs.append(input)
        }
        try Task.checkCancellation()
        let finder = IconFinder(fetcher: fetcher, options: options, websiteURL: settings.siteURL,
            feedIconURL: parsed.iconURL, userAgent: settings.userAgent)
        let icon = await IconChecker.candidate(finder, hasIcon: feed.hasIcon, forceRefresh: forceRefresh)
        return Update(etag: response.etag, lastModified: response.lastModified,
            conditionalHit: response.isConditionalHit, entries: inputs, icon: icon)
    }

    private func prepareEntry(_ entry: ParsedEntry, url: String, feed: Snapshot,
        scrape: Bool, forceRefresh: Bool) async throws -> EntryInput {
        var content = entry.content
        var base = url
        if scrape {
            let needed = forceRefresh ? true : try await needsScrape(feedID: feed.feedID, hash: entry.hash)
            if needed, let page = try? await scraper.scrape(pageURL: url,
                rules: feed.settings.scraperRules, userAgent: feed.settings.userAgent) {
                base = page.baseURL
                if !page.content.isEmpty { content = page.content }
            }
        }
        let sanitized = Sanitizer.sanitize(baseURL: base, rawHTML: content, options: SanitizerOptions())
        return EntryInput(hash: entry.hash, title: entry.title, url: url, author: entry.author,
            content: sanitized, publishedAt: Int(entry.date.epochSeconds),
            enclosures: entry.enclosures.map {
                EntryInput.Enclosure(url: $0.url, mimeType: $0.mimeType, size: $0.size)
            })
    }

    /// Describe failures without copying URLs, response headers or arbitrary input
    /// into the database and command output. The caller still receives the typed error.
    package static func failureMessage(_ error: any Error) -> String {
        switch error {
        case FetchError.invalidURL: "fetcher: invalid HTTP(S) URL"
        case FetchError.redirectTargetUnparseable: "fetcher: failed to parse Location header"
        case FetchError.network: "fetcher: network operation failed"
        case XMLError.maxDepthExceeded: "XML nesting limit exceeded"
        case XMLError.unexpectedEOF: "Unexpected end of XML document"
        case XMLError.unexpectedRoot(let expected):
            "Expected XML root <\(expected.local)> in namespace \(expected.namespace)"
        case XMLError.charset: "Unsupported XML encoding"
        case is XMLError: "Malformed XML document"
        case JSONError.maxDepthExceeded: "JSON nesting limit exceeded"
        case JSONError.unexpectedEnd: "Unexpected end of JSON document"
        case JSONError.unmarshalTypeError: "Invalid JSON Feed field type or number"
        case is JSONError: "Malformed JSON document"
        default: String(describing: error)
        }
    }
}
