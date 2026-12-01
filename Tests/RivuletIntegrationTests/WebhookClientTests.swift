// The five providers, against the stub server. Each file pins the request the provider sends: the
// method and the path, the exact body bytes for an input whose titles carry `<`, `&` and `"`, so the
// HTML escaping and the key order are read, the headers, the optional keys present and absent, and
// the failures the reference reports — the status check where it has one (Telegram reads the answer's
// `ok` instead) and the settings guard where it has one (ntfy and Telegram have none). Each file's own
// header lists what its pins read. The goldens are Go's own output for the same input, produced from
// the reference's structs.

import Foundation
import Testing
import Crypto
@testable import RivuletCore

/// `WebhookClient` against the stub server.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the method and the
/// path, which a GET builder fails; the body bytes, which a write that sorted the keys instead of
/// keeping the order `WebhookNewEntriesEvent` declares them in fails — `entries` before `event_type`
/// is the difference — and which a write that left `&` and `<` unescaped fails; the enclosure and tag
/// lists written as `[]` rather than `null`, which a nil-carrying write fails; the `feed` key written
/// last in the save-entry document, which the new-entries order fails; the three headers, which a
/// missing header or a header named without the reference's `X-Miniflux-` prefix fails; the signature,
/// which an uppercase hex or a key swapped with the body fails; the no-entries rule, which a client
/// that sends an empty document fails, and its place before the url guard, which a client that checked
/// the url first fails; the guard, which a client that sends before checking fails on
/// the "nothing was sent" read; and the two failure messages, which a message without the provider's
/// prefix or with a different wording fails. What these pins cannot fail on: the encoding-failure
/// branch, which cannot arise for a document this type can build.
@Suite struct WebhookClientTests {
    private let feed = NotificationFeed(id: 7, userID: 1, categoryID: 3,
        categoryTitle: "News & <tag>", feedURL: "https://example.com/feed.xml",
        siteURL: "https://example.com", title: "Feed & \"q\" <t>", checkedAt: 1700000000)

    private let first = NotificationEntry(id: 42, userID: 1, feedID: 7, status: "unread", hash: "h42",
        title: "E & <b> \"q\"", url: "https://example.com/e&x",
        publishedAt: 1700000100, createdAt: 1700000110, changedAt: 1700000120,
        content: "c <p> & \"x\"", author: "A & B", starred: true, readingTime: 4,
        enclosures: [NotificationEnclosure(id: 5, userID: 1, entryID: 42,
            url: "https://example.com/media&z", mimeType: "image/png", size: 128)])

    /// An entry with no enclosures and no tags, which is the case that decides `[]` against `null`.
    private let second = NotificationEntry(id: 43, userID: 1, feedID: 7, status: "unread", hash: "h43",
        title: "S & <2>", url: "https://example.com/y&z",
        publishedAt: 1700000130, createdAt: 1700000140, changedAt: 1700000150,
        content: "c2", author: "A", starred: false, readingTime: 2, enclosures: [])

    private static let newEntriesBody = #"{"event_type":"new_entries","feed":{"id":7,"user_id":1,"category_id":3,"category":{"id":3,"title":"News \u0026 \u003ctag\u003e"},"feed_url":"https://example.com/feed.xml","site_url":"https://example.com","title":"Feed \u0026 \"q\" \u003ct\u003e","checked_at":"2023-11-14T22:13:20Z"},"entries":[{"id":42,"user_id":1,"feed_id":7,"status":"unread","hash":"h42","title":"E \u0026 \u003cb\u003e \"q\"","url":"https://example.com/e\u0026x","comments_url":"","published_at":"2023-11-14T22:15:00Z","created_at":"2023-11-14T22:15:10Z","changed_at":"2023-11-14T22:15:20Z","content":"c \u003cp\u003e \u0026 \"x\"","author":"A \u0026 B","share_code":"","starred":true,"reading_time":4,"enclosures":[{"id":5,"user_id":1,"entry_id":42,"url":"https://example.com/media\u0026z","mime_type":"image/png","size":128,"media_progression":0}],"tags":[]},{"id":43,"user_id":1,"feed_id":7,"status":"unread","hash":"h43","title":"S \u0026 \u003c2\u003e","url":"https://example.com/y\u0026z","comments_url":"","published_at":"2023-11-14T22:15:30Z","created_at":"2023-11-14T22:15:40Z","changed_at":"2023-11-14T22:15:50Z","content":"c2","author":"A","share_code":"","starred":false,"reading_time":2,"enclosures":[],"tags":[]}]}"#

    private static let saveEntryBody = #"{"event_type":"save_entry","entry":{"id":42,"user_id":1,"feed_id":7,"status":"unread","hash":"h42","title":"E \u0026 \u003cb\u003e \"q\"","url":"https://example.com/e\u0026x","comments_url":"","published_at":"2023-11-14T22:15:00Z","created_at":"2023-11-14T22:15:10Z","changed_at":"2023-11-14T22:15:20Z","content":"c \u003cp\u003e \u0026 \"x\"","author":"A \u0026 B","share_code":"","starred":true,"reading_time":4,"enclosures":[{"id":5,"user_id":1,"entry_id":42,"url":"https://example.com/media\u0026z","mime_type":"image/png","size":128,"media_progression":0}],"tags":[],"feed":{"id":7,"user_id":1,"category_id":3,"category":{"id":3,"title":"News \u0026 \u003ctag\u003e"},"feed_url":"https://example.com/feed.xml","site_url":"https://example.com","title":"Feed \u0026 \"q\" \u003ct\u003e","checked_at":"2023-11-14T22:13:20Z"}}}"#

    /// The reference's `crypto.GenerateSHA256Hmac`: the lowercase hex digest, recomputed here so the
    /// pin does not compare the value under test against itself.
    private static func signature(secret: String, body: Data) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: body, using: SymmetricKey(data: Data(secret.utf8))))
            .map { String(format: "%02x", $0) }.joined()
    }

    @Test func newEntriesSendTheDocumentAndTheThreeHeadersToThePathTheClientWasGiven() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            let url = server.url("/hook").absoluteString
            try await IntegrationTestSupport.withClient { client in
                try await WebhookClient(url: url, secret: "s3cret")
                    .sendNewEntries(feed: feed, entries: [first, second], using: client)

                let sent = try #require(server.received(for: "/hook").first)
                #expect(sent.method == "POST")
                #expect(sent.target == "/hook")
                #expect(String(decoding: sent.body, as: UTF8.self) == Self.newEntriesBody)
                #expect(sent.headers["Content-Type"] == "application/json")
                #expect(sent.headers["X-Miniflux-Event-Type"] == "new_entries")
                #expect(sent.headers["X-Miniflux-Signature"]
                    == Self.signature(secret: "s3cret", body: sent.body))
                #expect(sent.headers["User-Agent"] == "Rivulet/\(RivuletCore.version)")
            }
        }
    }

    @Test func saveEntrySendsItsOwnEventWithTheFeedWrittenLast() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            let url = server.url("/hook").absoluteString
            try await IntegrationTestSupport.withClient { client in
                try await WebhookClient(url: url, secret: "s3cret")
                    .sendSaveEntry(first, feed: feed, using: client)

                let sent = try #require(server.received(for: "/hook").first)
                #expect(sent.method == "POST")
                // The save-entry document declares `feed` last, which is where `omitempty` keeps it
                // here because the pointer is set; the new-entries document has no feed key at the
                // entry level at all.
                #expect(String(decoding: sent.body, as: UTF8.self) == Self.saveEntryBody)
                #expect(sent.headers["X-Miniflux-Event-Type"] == "save_entry")
                #expect(sent.headers["X-Miniflux-Signature"]
                    == Self.signature(secret: "s3cret", body: sent.body))
            }
        }
    }

    @Test func theBodyBuildersAnswerTheReferenceDocumentsForTheirOwnInput() {
        // Pinned on the builders themselves, so the key order is read as the builder's rule rather
        // than only as the bytes on the wire.
        #expect(WebhookClient.newEntriesBody(feed: feed, entries: [first, second]) == Self.newEntriesBody)
        #expect(WebhookClient.saveEntryBody(entry: first, feed: feed) == Self.saveEntryBody)
    }

    @Test func noEntriesSendNothing() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await WebhookClient(url: server.url("/hook").absoluteString, secret: "s3cret")
                    .sendNewEntries(feed: feed, entries: [], using: client)
                #expect(server.received(for: "/hook").isEmpty, "the reference returns before it builds")
            }
        }
    }

    /// The reference answers for no entries before the url guard, so no entries with no url is not
    /// the guard's failure.
    @Test func noEntriesAnswerBeforeTheURLGuard() async throws {
        try await IntegrationTestSupport.withClient { client in
            try await WebhookClient(url: "", secret: "s3cret")
                .sendNewEntries(feed: feed, entries: [], using: client)
        }
    }

    @Test func theMissingURLGuardThrowsBeforeAnythingIsSent() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await WebhookClient(url: "", secret: "s3cret")
                        .sendNewEntries(feed: feed, entries: [first], using: client)
                    Issue.record("the guard must throw")
                } catch let error as IntegrationError {
                    #expect(error.description == "webhook: missing webhook URL")
                }
                #expect(server.received(for: "/hook").isEmpty, "the guard runs before the request")
            }
        }
    }

    @Test func status400AnswersTheReferencesMessageWithTheUrlTheClientWasGiven() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(status: 400, body: Data("no".utf8)),
        ]) { server in
            let url = server.url("/hook").absoluteString
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await WebhookClient(url: url, secret: "s3cret")
                        .sendNewEntries(feed: feed, entries: [second], using: client)
                    Issue.record("a status over 400 must throw")
                } catch let error as IntegrationError {
                    #expect(error.description
                        == "webhook: incorrect response status code 400 for url \(url)")
                }
            }
        }
    }

    @Test func aTransportFailureIsWrappedWithTheProvidersPrefix() async throws {
        try await IntegrationTestSupport.withClient { client in
            do {
                try await WebhookClient(url: "http://[bad", secret: "s3cret")
                    .sendNewEntries(feed: feed, entries: [second], using: client)
                Issue.record("a transport failure must throw")
            } catch let error as IntegrationError {
                // The request builder's own phrase, with the provider's prefix in front of it, which
                // is the shape `fmt.Errorf("webhook: %w", err)` answers.
                #expect(error.description ==
                    "webhook: unable to send request: fetcher: http://[bad is not an http(s) URL")
            }
        }
    }
}
