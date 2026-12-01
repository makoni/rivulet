// Ported from Miniflux internal/integration/webhook/webhook.go (Apache-2.0); adapted for
// Swift/SQLite.

import Foundation
import Crypto
import NIOHTTP1

/// The webhook client: the request the reference builds with `NewRequestBuilder` and sends with `Do`.
///
/// The document shapes are the reference's structs — `WebhookNewEntriesEvent`, `WebhookSaveEntryEvent`,
/// `WebhookFeed`, `WebhookCategory`, `WebhookEntry`, `model.Enclosure` — so the key order is the order
/// each struct declares, which `WebhookClientTests` pins against the reference's own output. The two
/// `omitempty` pointers (`category` and the entry's `feed`) are set whenever the reference sets them,
/// so they are written here as it writes them: `category` always, and `feed` only for the save-entry
/// event, last, which is the position its struct declares.
public struct WebhookClient: Sendable {
    /// The event name the reference's `X-Miniflux-Event-Type` header carries for new entries. Receivers
    /// written for Miniflux read these names, so the port keeps them.
    public static let newEntriesEventType = "new_entries"

    /// The event name the same header carries for a saved entry.
    public static let saveEntryEventType = "save_entry"

    private let url: String
    private let secret: String

    /// Creates a client, as `NewClient` does.
    public init(url: String, secret: String) {
        self.url = url
        self.secret = secret
    }

    /// `SendNewEntriesWebhookEvent`: the reference answers nothing for no entries, before the URL
    /// guard, so an empty page sends nothing whatever the settings say.
    public func sendNewEntries(feed: NotificationFeed, entries: [NotificationEntry],
        using client: IntegrationHTTPClient) async throws {
        if entries.isEmpty { return }
        try await makeRequest(eventType: Self.newEntriesEventType,
            body: Self.newEntriesBody(feed: feed, entries: entries), using: client)
    }

    /// `SendSaveEntryWebhookEvent` for one entry.
    public func sendSaveEntry(_ entry: NotificationEntry, feed: NotificationFeed,
        using client: IntegrationHTTPClient) async throws {
        try await makeRequest(eventType: Self.saveEntryEventType,
            body: Self.saveEntryBody(entry: entry, feed: feed), using: client)
    }

    /// `json.Marshal` of `WebhookNewEntriesEvent`: the three fields in the order the struct declares
    /// them, which is where it differs from an alphabetical write.
    static func newEntriesBody(feed: NotificationFeed, entries: [NotificationEntry]) -> String {
        let documents = entries.map { entryDocument($0, feed: nil) }
        return JSONDocument.object([(key: "event_type", value: .string(newEntriesEventType)),
            (key: "feed", value: feedDocument(feed)),
            (key: "entries", value: .array(documents))]).written()
    }

    /// `json.Marshal` of `WebhookSaveEntryEvent`.
    static func saveEntryBody(entry: NotificationEntry, feed: NotificationFeed) -> String {
        return JSONDocument.object([(key: "event_type", value: .string(saveEntryEventType)),
            (key: "entry", value: entryDocument(entry, feed: feed))]).written()
    }

    /// `WebhookFeed`: the eight fields the struct declares, in the order it declares them. The
    /// `category` pointer is `omitempty` but the reference always builds it, so it is written.
    private static func feedDocument(_ feed: NotificationFeed) -> JSONDocument {
        .object([(key: "id", value: .integer(feed.id)),
            (key: "user_id", value: .integer(feed.userID)),
            (key: "category_id", value: .integer(feed.categoryID)),
            (key: "category", value: .object([(key: "id", value: .integer(feed.categoryID)),
                (key: "title", value: .string(feed.categoryTitle))])),
            (key: "feed_url", value: .string(feed.feedURL)),
            (key: "site_url", value: .string(feed.siteURL)),
            (key: "title", value: .string(feed.title)),
            (key: "checked_at", value: .string(GoTime.format(seconds: feed.checkedAt)))])
    }

    /// `WebhookEntry` and `model.Enclosure`. `comments_url` and `share_code` are the empty string and
    /// `tags` the empty list, because this port has no columns for them; `media_progression` is zero
    /// for the same reason. An entry built by `model.NewEntry` has both collections as empty slices,
    /// which is why the reference writes `[]` rather than `null`, so the lists are always written.
    private static func entryDocument(_ entry: NotificationEntry, feed: NotificationFeed?) -> JSONDocument {
        var pairs: [(key: String, value: JSONDocument)] = [
            (key: "id", value: .integer(entry.id)),
            (key: "user_id", value: .integer(entry.userID)),
            (key: "feed_id", value: .integer(entry.feedID)),
            (key: "status", value: .string(entry.status)),
            (key: "hash", value: .string(entry.hash)),
            (key: "title", value: .string(entry.title)),
            (key: "url", value: .string(entry.url)),
            (key: "comments_url", value: .string("")),
            (key: "published_at", value: .string(GoTime.format(seconds: entry.publishedAt))),
            (key: "created_at", value: .string(GoTime.format(seconds: entry.createdAt))),
            (key: "changed_at", value: .string(GoTime.format(seconds: entry.changedAt))),
            (key: "content", value: .string(entry.content)),
            (key: "author", value: .string(entry.author)),
            (key: "share_code", value: .string("")),
            (key: "starred", value: .boolean(entry.starred)),
            (key: "reading_time", value: .integer(entry.readingTime)),
            (key: "enclosures", value: .array(entry.enclosures.map { enclosure in
                JSONDocument.object([(key: "id", value: .integer(enclosure.id)),
                    (key: "user_id", value: .integer(enclosure.userID)),
                    (key: "entry_id", value: .integer(enclosure.entryID)),
                    (key: "url", value: .string(enclosure.url)),
                    (key: "mime_type", value: .string(enclosure.mimeType)),
                    (key: "size", value: .integer(enclosure.size)),
                    (key: "media_progression", value: .integer(0))])
            })),
            (key: "tags", value: .array([])),
        ]
        if let feed { pairs.append((key: "feed", value: feedDocument(feed))) }
        return .object(pairs)
    }

    /// `makeRequest`, with the guard, the signature, the event header, and the two failure shapes.
    private func makeRequest(eventType: String, body: String,
        using client: IntegrationHTTPClient) async throws {
        guard !url.isEmpty else {
            throw IntegrationError.failed("webhook: missing webhook URL")
        }

        let bytes = Data(body.utf8)
        let signature = Data(HMAC<SHA256>.authenticationCode(for: bytes,
            using: SymmetricKey(data: Data(secret.utf8))))
            .map { String(format: "%02x", $0) }.joined()

        let response: FetchResponse
        do {
            response = try await client.send(IntegrationRequest(url: url, method: .POST,
                headers: ["X-Miniflux-Signature": signature, "X-Miniflux-Event-Type": eventType])
                .withJSONBody(bytes))
        } catch {
            throw IntegrationError.failed("webhook: unable to send request: \(error)")
        }

        if response.status >= 400 {
            throw IntegrationError.failed(
                "webhook: incorrect response status code \(response.status) for url \(url)")
        }
    }
}
