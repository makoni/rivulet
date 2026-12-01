// Ported from Miniflux internal/model/user.go, internal/model/entry.go, internal/model/enclosure.go
// and internal/model/category.go, and the feed document of internal/storage/feed_query_builder.go
// (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import RivuletCore

/// The document this path writes for an account row.
///
/// The reference writes the 31 fields its struct declares; this port writes the same 31, with the
/// settings its schema has no columns for carrying the reference's column defaults, which
/// `docs/parity.md` records. The reference's `Password` field is not written there either, because
/// its tag names nothing. The key order is the order the struct declares, which the pin reads on an
/// input where swapping two of them changes the bytes.
enum RestV1Shape {
    /// `response.JSON(w, r, feeds)` for one row of the feed read: the 41 fields `model.Feed` writes,
    /// in the order the struct declares them, plus the two attributes the reference's builder fills
    /// from other tables — the category and the icon.
    ///
    /// The fields this port has columns for come from the row (`id`, `user_id`, `feed_url`,
    /// `site_url`, `title`, `description`, `etag_header`, `last_modified_header`,
    /// `parsing_error_message`, `parsing_error_count`, `scraper_rules`, `user_agent`, `crawler`,
    /// `disabled`, `ignore_http_cache`, `fetch_via_proxy`, and the seven notification fields
    /// `pushover_enabled`, `ntfy_enabled`, `apprise_service_urls`, `webhook_url`, `ntfy_priority`,
    /// `ntfy_topic`, `pushover_priority`); the settings its schema has no columns for
    /// carry the reference's zero values. `checked_at` is the last check time the row holds
    /// (`fetched_at`) and `next_check_at` the scheduled one, each falling back to the creation time,
    /// which is the reference's column default `now()` at creation. The two attribute objects are read
    /// through ``RestV1FeedContext``: `user_id` inside the category is the feed's user, as the
    /// reference's builder sets it, and the icon carries the external id that read found, or the
    /// reference's zero pair when the feed has no icon row or that row has no external id. The key
    /// order is the order the struct declares, which the pin reads on an input where swapping two of
    /// them changes the bytes.
    static func feedDocument(_ feed: Feed, context: RestV1FeedContext) -> JSONValue {
        feedFields([
            "id": .integer(feed.id ?? 0),
            "user_id": .integer(feed.userID),
            "feed_url": .string(feed.url),
            "site_url": .string(feed.siteURL),
            "title": .string(feed.title),
            "description": .string(feed.feedDescription),
            "language": .string(""),
            "checked_at": .string(goTime(seconds: feed.fetchedAt ?? feed.createdAt)),
            "next_check_at": .string(goTime(seconds: feed.nextCheckAt ?? feed.createdAt)),
            "etag_header": .string(feed.etag),
            "last_modified_header": .string(feed.lastModified),
            "parsing_error_message": .string(feed.parsingErrorMessage),
            "parsing_error_count": .integer(feed.parsingErrorCount),
            "scraper_rules": .string(feed.scraperRules),
            "rewrite_rules": .string(""),
            "blocklist_rules": .string(""),
            "keeplist_rules": .string(""),
            "block_filter_entry_rules": .string(""),
            "keep_filter_entry_rules": .string(""),
            "urlrewrite_rules": .string(""),
            "user_agent": .string(feed.userAgent),
            "cookie": .string(""),
            "username": .string(""),
            "password": .string(""),
            "disabled": .boolean(feed.disabled),
            "no_media_player": .boolean(false),
            "ignore_http_cache": .boolean(feed.ignoreHTTPCache),
            "allow_self_signed_certificates": .boolean(false),
            "fetch_via_proxy": .boolean(feed.fetchViaProxy),
            "hide_globally": .boolean(false),
            "disable_http2": .boolean(false),
            "pushover_enabled": .boolean(feed.pushoverEnabled),
            "ntfy_enabled": .boolean(feed.ntfyEnabled),
            "crawler": .boolean(feed.crawler),
            "ignore_entry_updates": .boolean(false),
            "apprise_service_urls": .string(feed.appriseServiceURLs),
            "webhook_url": .string(feed.webhookURL),
            "ntfy_priority": .integer(feed.ntfyPriority),
            "ntfy_topic": .string(feed.ntfyTopic),
            "pushover_priority": .integer(feed.pushoverPriority),
            "proxy_url": .string(""),
        ], category: categoryPair(feed: feed, userID: feed.userID, context: context),
            icon: iconPair(feed: feed, context: context))
    }

    /// The `feed` attribute of an entry document: the same keys in the same order as
    /// ``feedDocument``, for the row the entry's `feed_id` names, but with the reference's zero value
    /// for every field the entry builder does not read. From the row come only `id`, `user_id` — the
    /// entry's user, as the builder sets it rather than the feed row's own — `feed_url`, `site_url`,
    /// `title`, `description`, `checked_at` (same fallback as the feed document), `scraper_rules`,
    /// `crawler`, `webhook_url` and `user_agent`; `next_check_at` is the zero `time.Time`, which `encoding/json`
    /// writes as `0001-01-01T00:00:00Z`, and the other fields carry `""`, `0` or `false` as the
    /// struct declares them. The category and the icon are the same pairs as the feed document,
    /// with the entry's user inside the category.
    static func entryFeedDocument(_ feed: Feed, userID: Int, context: RestV1FeedContext) -> JSONValue {
        feedFields([
            "id": .integer(feed.id ?? 0),
            "user_id": .integer(userID),
            "feed_url": .string(feed.url),
            "site_url": .string(feed.siteURL),
            "title": .string(feed.title),
            "description": .string(feed.feedDescription),
            "language": .string(""),
            "checked_at": .string(goTime(seconds: feed.fetchedAt ?? feed.createdAt)),
            "next_check_at": .string("0001-01-01T00:00:00Z"),
            "etag_header": .string(""),
            "last_modified_header": .string(""),
            "parsing_error_message": .string(""),
            "parsing_error_count": .integer(0),
            "scraper_rules": .string(feed.scraperRules),
            "rewrite_rules": .string(""),
            "blocklist_rules": .string(""),
            "keeplist_rules": .string(""),
            "block_filter_entry_rules": .string(""),
            "keep_filter_entry_rules": .string(""),
            "urlrewrite_rules": .string(""),
            "user_agent": .string(feed.userAgent),
            "cookie": .string(""),
            "username": .string(""),
            "password": .string(""),
            "disabled": .boolean(false),
            "no_media_player": .boolean(false),
            "ignore_http_cache": .boolean(false),
            "allow_self_signed_certificates": .boolean(false),
            "fetch_via_proxy": .boolean(false),
            "hide_globally": .boolean(false),
            "disable_http2": .boolean(false),
            "pushover_enabled": .boolean(false),
            "ntfy_enabled": .boolean(false),
            "crawler": .boolean(feed.crawler),
            "ignore_entry_updates": .boolean(false),
            "apprise_service_urls": .string(""),
            "webhook_url": .string(feed.webhookURL),
            "ntfy_priority": .integer(0),
            "ntfy_topic": .string(""),
            "pushover_priority": .integer(0),
            "proxy_url": .string(""),
        ], category: categoryPair(feed: feed, userID: userID, context: context),
            icon: iconPair(feed: feed, context: context))
    }

    /// The 41 field keys the two feed documents share, in the order `model.Feed` declares them,
    /// written once for whichever values the caller gives. `values` must carry every key of this
    /// list; the pins read the bytes, so a key a caller leaves out or an order a patch changes
    /// answers different bytes there.
    private static let feedFieldKeys: [String] = [
        "id", "user_id", "feed_url", "site_url", "title", "description", "language",
        "checked_at", "next_check_at", "etag_header", "last_modified_header",
        "parsing_error_message", "parsing_error_count", "scraper_rules", "rewrite_rules",
        "blocklist_rules", "keeplist_rules", "block_filter_entry_rules",
        "keep_filter_entry_rules", "urlrewrite_rules", "user_agent", "cookie",
        "username", "password", "disabled", "no_media_player", "ignore_http_cache",
        "allow_self_signed_certificates", "fetch_via_proxy", "hide_globally",
        "disable_http2", "pushover_enabled", "ntfy_enabled", "crawler",
        "ignore_entry_updates", "apprise_service_urls", "webhook_url", "ntfy_priority",
        "ntfy_topic", "pushover_priority", "proxy_url",
    ]

    private static func feedFields(_ values: [String: JSONValue], category: JSONValue,
        icon: JSONValue) -> JSONValue {
        .object(feedFieldKeys.map { (key: $0, value: values[$0] ?? .null) }
            + [(key: "category", value: category), (key: "icon", value: icon)])
    }

    /// The `category` attribute: the row the feed's `category_id` names, or the reference's zero
    /// values for a title and a flag when that id names no row of the account. `user_id` is the user
    /// the caller passes, which is the feed's user for the feed document and the entry's user for the
    /// entry document's nested feed, as the reference's builder sets it rather than the category
    /// row's own. The reference's join to the category table has no account condition, so a
    /// `category_id` naming another account's row answers that row's title there; the context holds
    /// only this account's rows, and a handler that reads the pair guards it for the account before a
    /// row it does not have reaches the document.
    private static func categoryPair(feed: Feed, userID: Int, context: RestV1FeedContext) -> JSONValue {
        let category = context.categories[feed.categoryID]
        return .object([(key: "id", value: .integer(feed.categoryID)),
            (key: "title", value: .string(category?.title ?? "")),
            (key: "user_id", value: .integer(userID)),
            (key: "hide_globally", value: .boolean(category?.hideGlobally ?? false))])
    }

    /// The `icon` attribute, which the reference's builder writes for every row: the three fields from
    /// the joined icon row, or the zero pair when the feed has no icon row. The reference also writes
    /// the zero pair when the icon row is there but its external id is read as null; that case cannot
    /// arise here, because the port's `external_id` column is not null.
    private static func iconPair(feed: Feed, context: RestV1FeedContext) -> JSONValue {
        .object([(key: "feed_id", value: .integer(feed.id ?? 0)),
            (key: "icon_id", value: .integer(feed.iconID ?? 0)),
            (key: "external_icon_id", value: .string(
                feed.iconID.flatMap { context.iconExternalIDs[$0] } ?? ""))])
    }

    /// `response.JSON(w, r, &feedCreationResponse{FeedID: feed.ID})` — the one-key document the create
    /// path writes, which is not the feed document the other paths write.
    static func feedCreationDocument(_ feed: Feed) -> JSONValue {
        .object([(key: "feed_id", value: .integer(feed.id ?? 0))])
    }

    /// `response.JSON(w, r, &feedIconResponse{...})` for one icon row. The three keys are the fields the
    /// reference's response struct declares, in the order it declares them, and the third is the value
    /// ``Icon/dataURL()`` builds from the row.
    static func feedIconDocument(_ icon: Icon) -> JSONValue {
        .object([(key: "id", value: .integer(icon.id ?? 0)),
            (key: "mime_type", value: .string(icon.mimeType)),
            (key: "data", value: .string(icon.dataURL()))])
    }

    /// `response.JSON(w, r, entry)` for one row of the entry read: the 20 fields `model.Entry`
    /// declares, in the order the struct declares them, which the pin reads on an input where
    /// swapping two of them changes the bytes.
    ///
    /// The three times are Go's `time.Time` JSON in UTC (`goTime`), which is what the reference
    /// writes for a user in the default `UTC` timezone; the second count this port's columns hold
    /// answers the shape with no fraction. `changed_at` carries the value this port's `updated_at`
    /// column holds. `content` is the value the caller passes, which is the row's content after the
    /// media proxy rewrite, as the reference's handler rewrites it before the document is built,
    /// while `reading_time` is the estimate for the stored content, which is what the reference
    /// stores for an ordinary entry when it stores or updates it (`docs/parity.md` records the
    /// podcast and video durations it stores instead). `comments_url`, `language` and `share_code`
    /// are the empty string, and `tags` is the empty array, because this port's schema has no
    /// columns for them. `enclosures` is the documents for the rows the caller read, with the urls
    /// already pointed at the media proxy as the reference's handler does, and `feed` is the nested
    /// document the caller built, or `null` when the read found no row for the entry's `feed_id`, a
    /// state no request reaches because the schema deletes a feed's entries with it.
    static func entryDocument(_ entry: Entry, content: String, enclosures: [Enclosure],
        feed: JSONValue) -> JSONValue {
        .object([(key: "id", value: .integer(entry.id ?? 0)),
            (key: "user_id", value: .integer(entry.userID)),
            (key: "feed_id", value: .integer(entry.feedID)),
            (key: "status", value: .string(entry.status.rawValue)),
            (key: "hash", value: .string(entry.hash)),
            (key: "title", value: .string(entry.title)),
            (key: "url", value: .string(entry.url)),
            (key: "comments_url", value: .string("")),
            (key: "language", value: .string("")),
            (key: "published_at", value: .string(goTime(seconds: entry.publishedAt))),
            (key: "created_at", value: .string(goTime(seconds: entry.createdAt))),
            (key: "changed_at", value: .string(goTime(seconds: entry.updatedAt))),
            (key: "content", value: .string(content)),
            (key: "author", value: .string(entry.author)),
            (key: "share_code", value: .string("")),
            (key: "starred", value: .boolean(entry.starred)),
            (key: "reading_time", value: .integer(ReadingTime.estimate(content: entry.content))),
            (key: "enclosures", value: .array(enclosures.map {
                enclosureDocument($0, userID: entry.userID)
            })),
            (key: "feed", value: feed),
            (key: "tags", value: .array([]))])
    }

    /// One element of the entry document's `enclosures`: the seven fields `model.Enclosure` declares,
    /// in the order the struct declares them. `user_id` is the entry's user, which is what the
    /// reference's `enclosures.user_id` column holds, since it writes the column from the entry, and
    /// `media_progression` is zero because this port has no column for the playback position. The
    /// url is the value the row holds as the caller passed it, which the reference's handler
    /// rewrote through the media proxy before the document was built.
    private static func enclosureDocument(_ enclosure: Enclosure, userID: Int) -> JSONValue {
        .object([(key: "id", value: .integer(enclosure.id ?? 0)),
            (key: "user_id", value: .integer(userID)),
            (key: "entry_id", value: .integer(enclosure.entryID)),
            (key: "url", value: .string(enclosure.url)),
            (key: "mime_type", value: .string(enclosure.mimeType)),
            (key: "size", value: .integer(enclosure.size)),
            (key: "media_progression", value: .integer(0))])
    }

    /// `response.JSON(w, r, &entriesResponse{Total: count, Entries: entries})` — the two keys the
    /// response struct declares, in the order it declares them, with the count read without the page.
    /// `content` is the rewrite each row's content goes through before its document is built; the
    /// enclosures are the rows the caller read for the page's entry ids, with the urls already
    /// rewritten, and each entry's nested feed is the document ``entryFeedDocument`` writes for the
    /// feed row its `feed_id` names, or `null` when the caller's read has no row for it.
    static func entriesPageDocument(total: Int, entries: [Entry], content: (Entry) -> String,
        enclosures: [Int: [Enclosure]], feeds: [Int: Feed], context: RestV1FeedContext) -> JSONValue {
        let documents = entries.map { entry in
            let nestedFeed = feeds[entry.feedID].map {
                entryFeedDocument($0, userID: entry.userID, context: context)
            } ?? .null
            return entryDocument(entry, content: content(entry),
                enclosures: enclosures[entry.id ?? 0] ?? [], feed: nestedFeed)
        }
        return .object([(key: "total", value: .integer(total)), (key: "entries", value: .array(documents))])
    }

    /// `response.JSON(w, r, user)` for the account read: the 31 fields `model.User` writes, in the
    /// order it declares them; `id`, `username` and `is_admin` come from the row, the settings this
    /// port has no columns for carry the reference's column defaults, and `last_login_at` is the time
    /// of this request, which is what the reference answers because its auth middleware stamps the
    /// login (`SetLastLogin`) before the handler reads the row. The `Password` field is not written
    /// there either, because its tag names nothing.
    static func userDocument(_ user: User, lastLoginAt: Date) -> JSONValue {
        .object([(key: "id", value: .integer(user.id ?? 0)),
            (key: "username", value: .string(user.username)),
            (key: "is_admin", value: .boolean(user.isAdmin)),
            (key: "theme", value: .string("light_serif")),
            (key: "language", value: .string("en_US")),
            (key: "timezone", value: .string("UTC")),
            (key: "entry_sorting_direction", value: .string("asc")),
            (key: "entry_sorting_order", value: .string("published_at")),
            (key: "stylesheet", value: .string("")),
            (key: "custom_js", value: .string("")),
            (key: "external_font_hosts", value: .string("")),
            (key: "google_id", value: .string("")),
            (key: "openid_connect_id", value: .string("")),
            (key: "entries_per_page", value: .integer(100)),
            (key: "keyboard_shortcuts", value: .boolean(true)),
            (key: "show_reading_time", value: .boolean(true)),
            (key: "entry_swipe", value: .boolean(true)),
            (key: "gesture_nav", value: .string("tap")),
            (key: "last_login_at", value: .string(goTime(lastLoginAt))),
            (key: "display_mode", value: .string("standalone")),
            (key: "default_reading_speed", value: .integer(265)),
            (key: "cjk_reading_speed", value: .integer(500)),
            (key: "default_home_page", value: .string("unread")),
            (key: "categories_sorting_order", value: .string("unread_count")),
            (key: "mark_read_on_view", value: .boolean(true)),
            (key: "mark_read_on_media_player_completion", value: .boolean(false)),
            (key: "media_playback_rate", value: .integer(1)),
            (key: "block_filter_entry_rules", value: .string("")),
            (key: "keep_filter_entry_rules", value: .string("")),
            (key: "always_open_external_links", value: .boolean(false)),
            (key: "open_external_links_in_new_tab", value: .boolean(true))])
    }

    /// The UTC time as `encoding/json` writes a `time.Time`, which is `time.RFC3339Nano`: the second,
    /// then the fraction of the second with its trailing zeros removed — no separator at all when the
    /// fraction is zero — and the zone as `Z`. Microsecond precision, because PostgreSQL's `now()` has
    /// microseconds, and the second count is read to the nearest microsecond because a `Double` is not
    /// exact.
    static func goTime(_ date: Date) -> String {
        let total = Int((date.timeIntervalSince1970 * 1_000_000).rounded())
        // The remainder keeps the sign of the dividend, so the split is done through a non-negative
        // fraction: a time before 1970 answers the second before it, not the second toward zero.
        let fraction = ((total % 1_000_000) + 1_000_000) % 1_000_000
        let seconds = (total - fraction) / 1_000_000

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let second = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))

        guard fraction != 0 else { return second + "Z" }
        var digits = String(format: "%06d", fraction)
        while digits.hasSuffix("0") { digits.removeLast() }
        return second + "." + digits + "Z"
    }

    /// The same shape written for a whole second, which is what the feed and entry rows hold for their
    /// clock fields: a second count and not a timestamp with microseconds, so the fraction is always
    /// zero and there is no separator at all.
    static func goTime(seconds: Int) -> String {
        goTime(Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// `response.JSON(w, r, integrationsStatusResponse{HasIntegrations: hasIntegrations})` — the one key
    /// the response struct declares.
    static func integrationsStatusDocument(_ hasIntegrations: Bool) -> JSONValue {
        .object([(key: "has_integrations", value: .boolean(hasIntegrations))])
    }

    /// `response.JSON(w, r, category)` for one row of the category read.
    ///
    /// The four keys are the fields the struct declares and this port has columns for, in the order
    /// the struct declares them: `id`, `title`, `user_id`, `hide_globally`. The two counts are
    /// pointers with `omitempty`: the half that read them writes them even for a zero, and the half
    /// that did not writes nothing, which is the rule `RestV1ShapeTests` pins.
    static func categoryDocument(_ category: Category, counts: CategoryCounts?) -> JSONValue {
        var keys: [(key: String, value: JSONValue)] = [
            (key: "id", value: .integer(category.id ?? 0)),
            (key: "title", value: .string(category.title)),
            (key: "user_id", value: .integer(category.userID)),
            (key: "hide_globally", value: .boolean(category.hideGlobally)),
        ]
        if let counts {
            keys.append((key: "feed_count", value: .integer(counts.feedCount)))
            keys.append((key: "total_unread", value: .integer(counts.totalUnread)))
        }
        return .object(keys)
    }
}
