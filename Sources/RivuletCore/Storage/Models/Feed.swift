import FluentKit

/// A subscribed feed: the fetcher's unit of work.
///
/// A feed belongs to a user and a category and carries the fetch state the
/// scheduler and the fetcher maintain: the conditional-GET headers (`etag`,
/// `lastModified`), the next scheduled check, the parsing failure counter
/// and the last check time. URLs are unique per user.
///
/// `@unchecked Sendable` is safe: an instance is created, populated and used
/// inside a single `SQLiteStorage.withConnection` checkout and is never
/// shared between tasks (the FluentKit property wrappers it holds are
/// `@unchecked Sendable` as well).
public final class Feed: Model, @unchecked Sendable {
    /// The `feeds` table; this FluentKit version has no schema-name default.
    public static let schema = "feeds"

    /// Primary key, database-generated on create.
    @ID(custom: .id) public var id: Int?

    /// Owner of the feed.
    @Field(key: "user_id") public var userID: Int

    /// Category the feed is listed under.
    @Field(key: "category_id") public var categoryID: Int

    /// Feed URL, unique per user.
    @Field(key: "url") public var url: String

    /// Site the feed links to; empty until the first successful fetch fills it.
    @Field(key: "site_url") public var siteURL: String

    /// Feed title; empty until the first successful fetch fills it.
    @Field(key: "title") public var title: String

    /// Feed description; empty until the first successful fetch fills it.
    @Field(key: "description") public var feedDescription: String

    /// Icon of the feed, `nil` until the fetcher downloads one.
    @OptionalField(key: "icon_id") public var iconID: Int?

    /// Value of the last `ETag` response header; empty until observed.
    @Field(key: "etag") public var etag: String

    /// Value of the last `Last-Modified` response header; empty until observed.
    @Field(key: "last_modified") public var lastModified: String

    /// Unix seconds of the next scheduled check.
    @OptionalField(key: "next_check_at") public var nextCheckAt: Int?

    /// Desired polling interval in minutes; the scheduler clamps it.
    @Field(key: "check_interval") public var checkInterval: Int

    /// Consecutive failed refreshes; reset by a successful one.
    @Field(key: "parsing_error_count") public var parsingErrorCount: Int

    /// Message of the latest failed refresh; empty when healthy.
    @Field(key: "parsing_error_message") public var parsingErrorMessage: String

    /// Per-feed request user agent; empty means the default.
    @Field(key: "user_agent") public var userAgent: String

    /// Scrape the page of each new entry and store what the scraper selects instead of the feed's own
    /// content (upstream: `crawler`). The refresh path also leaves the known entries of such a feed
    /// alone unless the refresh is forced.
    @Field(key: "crawler") public var crawler: Bool

    /// CSS selectors the scraper applies to the entry page when ``crawler`` is on (upstream:
    /// `scraper_rules`); empty means the predefined rule for the page's domain, if there is one.
    @Field(key: "scraper_rules") public var scraperRules: String

    /// Disabled feeds are skipped by the scheduler until re-enabled.
    @Field(key: "disabled") public var disabled: Bool

    /// Per-feed "ignore HTTP cache"; the application default applies when this is false.
    @Field(key: "ignore_http_cache") public var ignoreHTTPCache: Bool

    /// Fetch this feed through the configured proxy; upstream `fetch_via_proxy`.
    @Field(key: "fetch_via_proxy") public var fetchViaProxy: Bool

    /// The feed's own age for read entries, in days; `nil` means the global
    /// `CLEANUP_ARCHIVE_READ_DAYS`. A negative value never archives this feed's
    /// read entries (the retention rule of this port, which has no per-feed age
    /// in the reference).
    @OptionalField(key: "archive_read_days") public var archiveReadDays: Int?

    /// The feed's own age for unread entries, in days; `nil` means the global
    /// `CLEANUP_ARCHIVE_UNREAD_DAYS`. A negative value never archives this feed's
    /// unread entries (the retention rule of this port, which has no per-feed age
    /// in the reference).
    @OptionalField(key: "archive_unread_days") public var archiveUnreadDays: Int?

    /// This feed's own webhook url (upstream: `feeds.webhook_url`); empty means the account's
    /// webhook url from the integration settings applies.
    @Field(key: "webhook_url") public var webhookURL: String

    /// Send this feed's new entries through ntfy (upstream: `feeds.ntfy_enabled`). The send needs
    /// both the account's ntfy flag and this feed's flag; false alone means nothing is sent for
    /// this feed even when the account flag is on.
    @Field(key: "ntfy_enabled") public var ntfyEnabled: Bool

    /// The ntfy priority for this feed's notifications (upstream: `feeds.ntfy_priority`); the
    /// column default is 3.
    @Field(key: "ntfy_priority") public var ntfyPriority: Int

    /// This feed's own ntfy topic (upstream: `feeds.ntfy_topic`); empty means the account's topic
    /// from the integration settings applies.
    @Field(key: "ntfy_topic") public var ntfyTopic: String

    /// Send this feed's new entries through Pushover (upstream: `feeds.pushover_enabled`). The send
    /// needs both the account's Pushover flag and this feed's flag; false alone means nothing is
    /// sent for this feed even when the account flag is on.
    @Field(key: "pushover_enabled") public var pushoverEnabled: Bool

    /// The Pushover priority for this feed's notifications (upstream: `feeds.pushover_priority`);
    /// the column default is 0.
    @Field(key: "pushover_priority") public var pushoverPriority: Int

    /// This feed's own Apprise service urls (upstream: `feeds.apprise_service_urls`); empty means
    /// the account's services from the integration settings apply.
    @Field(key: "apprise_service_urls") public var appriseServiceURLs: String

    /// Incremented on every recorded refresh. Used only for optimistic concurrency.
    @Field(key: "refresh_revision") var refreshRevision: Int

    /// Unix seconds of the last check, successful or not; `nil` until the
    /// first check (upstream: `checked_at`).
    @OptionalField(key: "fetched_at") public var fetchedAt: Int?

    /// Unix seconds; creation time.
    @Field(key: "created_at") public var createdAt: Int

    /// Unix seconds; updated on every mutation.
    @Field(key: "updated_at") public var updatedAt: Int

    /// `ResetErrorCounter`: the modification path clears the counter and the message before it writes
    /// the row, which `RestV1FeedRouteTests` pins. The refresh path does not call it: it increments the
    /// counter through ``FeedRepository/recordParsingError(feedID:message:nextCheckAt:checkedAt:)``.
    public func resetErrorCounter() {
        parsingErrorCount = 0
        parsingErrorMessage = ""
    }

    /// Creates an unfilled feed; the repositories populate and persist it.
    ///
    /// Fields must be set before the instance is used with a query.
    public init() {}
}
