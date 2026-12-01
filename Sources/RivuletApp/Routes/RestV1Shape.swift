// Ported from Miniflux internal/model/user.go (Apache-2.0); adapted for Swift/SQLite.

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
    /// `response.JSON(w, r, feeds)` for one row of the feed read.
    ///
    /// The reference's struct declares 43 fields it writes; this port writes the 14 its schema has
    /// columns for, in the order the struct declares them, which `docs/parity.md` records. The two
    /// non-persisted fields (`category` and `icon`) are read from other tables, not from the feed row,
    /// so the read that builds this document has nothing for them here.
    static func feedDocument(_ feed: Feed) -> JSONValue {
        .object([(key: "id", value: .integer(feed.id ?? 0)),
            (key: "user_id", value: .integer(feed.userID)),
            (key: "feed_url", value: .string(feed.url)),
            (key: "site_url", value: .string(feed.siteURL)),
            (key: "title", value: .string(feed.title)),
            (key: "description", value: .string(feed.feedDescription)),
            (key: "etag_header", value: .string(feed.etag)),
            (key: "last_modified_header", value: .string(feed.lastModified)),
            (key: "parsing_error_message", value: .string(feed.parsingErrorMessage)),
            (key: "parsing_error_count", value: .integer(feed.parsingErrorCount)),
            (key: "user_agent", value: .string(feed.userAgent)),
            (key: "disabled", value: .boolean(feed.disabled)),
            (key: "ignore_http_cache", value: .boolean(feed.ignoreHTTPCache)),
            (key: "fetch_via_proxy", value: .boolean(feed.fetchViaProxy))])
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

    /// `response.JSON(w, r, entry)` for one row of the entry read.
    ///
    /// The reference's struct declares 20 fields it writes; this port writes the 13 its schema has
    /// columns for, in the order the struct declares them, which `docs/parity.md` records. The key the
    /// reference names `changed_at` carries the value this port's `updated_at` column holds, and the
    /// content is the value the caller passes, which is the row's content after the media proxy
    /// rewrite, as the reference rewrites it before the document is built.
    static func entryDocument(_ entry: Entry, content: String) -> JSONValue {
        .object([(key: "id", value: .integer(entry.id ?? 0)),
            (key: "user_id", value: .integer(entry.userID)),
            (key: "feed_id", value: .integer(entry.feedID)),
            (key: "status", value: .string(entry.status.rawValue)),
            (key: "hash", value: .string(entry.hash)),
            (key: "title", value: .string(entry.title)),
            (key: "url", value: .string(entry.url)),
            (key: "published_at", value: .integer(entry.publishedAt)),
            (key: "created_at", value: .integer(entry.createdAt)),
            (key: "changed_at", value: .integer(entry.updatedAt)),
            (key: "content", value: .string(content)),
            (key: "author", value: .string(entry.author)),
            (key: "starred", value: .boolean(entry.starred))])
    }

    /// `response.JSON(w, r, &entriesResponse{Total: count, Entries: entries})` — the two keys the
    /// response struct declares, in the order it declares them, with the count read without the page.
    /// `content` is the rewrite each row's content goes through before its document is built.
    static func entriesPageDocument(total: Int, entries: [Entry], content: (Entry) -> String) -> JSONValue {
        let documents = entries.map { entryDocument($0, content: content($0)) }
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

    /// `response.JSON(w, r, integrationsStatusResponse{HasIntegrations: hasIntegrations})` — the one key
    /// the response struct declares.
    static func integrationsStatusDocument(_ hasIntegrations: Bool) -> JSONValue {
        .object([(key: "has_integrations", value: .boolean(hasIntegrations))])
    }

    /// `response.JSON(w, r, category)` for one row of the category read.
    ///
    /// The four keys are the fields the struct declares and this port has columns for. The two counts
    /// are pointers with `omitempty`: the half that read them writes them even for a zero, and the
    /// half that did not writes nothing, which is the rule `RestV1ShapeTests` pins.
    static func categoryDocument(_ category: Category, counts: CategoryCounts?) -> JSONValue {
        var keys: [(key: String, value: JSONValue)] = [
            (key: "id", value: .integer(category.id ?? 0)),
            (key: "user_id", value: .integer(category.userID)),
            (key: "title", value: .string(category.title)),
            (key: "hide_globally", value: .boolean(category.hideGlobally)),
        ]
        if let counts {
            keys.append((key: "feed_count", value: .integer(counts.feedCount)))
            keys.append((key: "total_unread", value: .integer(counts.totalUnread)))
        }
        return .object(keys)
    }
}
