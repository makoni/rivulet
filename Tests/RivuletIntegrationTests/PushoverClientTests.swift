import Foundation
import Testing

@testable import RivuletCore

/// `PushoverClient` against the stub server.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the path, which is the
/// prefix plus `/1/messages.json`, so a client that posted to the prefix alone fails on the path read;
/// the body bytes and the struct order, which a sorted write fails on because `priority` would come
/// before `title`; `device` as the only `omitempty` field, pinned present and absent; the clamp, which a
/// client that kept the setting as it was given fails on both sides; the error message, which is the
/// joined `errors` list when there is one — pinned with two entries so a separator or an ordering change
/// shows — and the response status line when there is not, which is Go's `resp.Status`, the code and the
/// reason phrase together, so the code appears twice in the message; the decode-failure fallback, which a
/// client that reported its own decode error instead of the status line fails on; the guard, which covers
/// either half and sends nothing when one half is empty; and the wrap, which is the reference's
/// `pushover: unable to send message: %w` around the request failure, so a message without the outer
/// phrase fails. What these pins cannot fail on: the encoding branch, which cannot arise for a document
/// this type can build.
@Suite struct PushoverClientTests {
    private let feed = NotificationFeed(id: 7, userID: 1, categoryID: 3,
        categoryTitle: "News & <tag>", feedURL: "https://example.com/feed.xml",
        siteURL: "https://example.com", title: "Feed & \"q\" <t>", checkedAt: 1700000000)

    private let first = NotificationEntry(id: 42, userID: 1, feedID: 7, status: "unread", hash: "h42",
        title: "E & <b> \"q\"", url: "https://example.com/e&x",
        publishedAt: 1700000100, createdAt: 1700000110, changedAt: 1700000120,
        content: "c <p> & \"x\"", author: "A & B", starred: true, readingTime: 4, enclosures: [])

    private let second = NotificationEntry(id: 43, userID: 1, feedID: 7, status: "unread", hash: "h43",
        title: "S & <2>", url: "https://example.com/y&z",
        publishedAt: 1700000130, createdAt: 1700000140, changedAt: 1700000150,
        content: "c2", author: "A", starred: false, readingTime: 2, enclosures: [])

    private static let apiPath = "/1/messages.json"

    /// The prefix without the trailing slash, which is what `urlPrefix` holds: the reference appends
    /// `path` to it, so a prefix that ended with a slash would answer a doubled slash.
    private static func prefix(of server: StubFeedServer) -> String {
        String(server.url("/").absoluteString.dropLast())
    }

    private static func json(_ text: String) -> Data { Data(text.utf8) }

    private static let bodyWithDevice = #"{"token":"tok","user":"usr","title":"Feed \u0026 \"q\" \u003ct\u003e","message":"E \u0026 \u003cb\u003e \"q\"","priority":1,"url":"https://example.com/e\u0026x","url_title":"","device":"phone"}"#

    private static let bodyWithoutDevice = #"{"token":"tok","user":"usr","title":"Feed \u0026 \"q\" \u003ct\u003e","message":"E \u0026 \u003cb\u003e \"q\"","priority":-2,"url":"https://example.com/e\u0026x","url_title":""}"#

    @Test func eachEntryPostsToThePrefixPlusTheApiPath() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/1/messages.json": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await PushoverClient(user: "usr", token: "tok", priority: 1, device: "phone",
                    urlPrefix: Self.prefix(of: server))
                    .send(feed: feed, entries: [first, second], using: client)

                let sent = server.received(for: "/1/messages.json")
                #expect(sent.count == 2, "one request per entry, as the reference's loop sends")
                #expect(sent.first?.method == "POST")
                #expect(sent.first?.target == "/1/messages.json")
                #expect(String(decoding: sent.first?.body ?? Data(), as: UTF8.self) == Self.bodyWithDevice)
                #expect(sent.first?.headers["Content-Type"] == "application/json")
            }
        }
    }

    /// The clamp is read on the client itself, so the two sides of the range are the client's rule and
    /// not only the value on the wire. The wire pin above uses a priority inside the range, so its
    /// golden body is the value the setting gives and not a clamped one.
    @Test func priorityIsClampedToBothEndsOfTheRange() {
        #expect(PushoverClient(user: "usr", token: "tok", priority: -5, device: "").priority == -2)
        #expect(PushoverClient(user: "usr", token: "tok", priority: 9, device: "").priority == 2)
        // A value already inside the range is what the setting gives.
        #expect(PushoverClient(user: "usr", token: "tok", priority: 0, device: "").priority == 0)
        #expect(PushoverClient(user: "usr", token: "tok", priority: -2, device: "").priority == -2)
        #expect(PushoverClient(user: "usr", token: "tok", priority: 2, device: "").priority == 2)
    }

    /// `device` is the only `omitempty` field, so it is written when set and dropped when it is not —
    /// and the two pins read both sides.
    @Test func deviceIsWrittenWhenSetAndDroppedWhenItIsEmpty() {
        #expect(PushoverClient.body(token: "tok", user: "usr", title: feed.title, message: first.title,
            priority: 1, url: first.url, device: "phone") == Self.bodyWithDevice)
        #expect(PushoverClient.body(token: "tok", user: "usr", title: feed.title, message: first.title,
            priority: -2, url: first.url, device: "") == Self.bodyWithoutDevice)
    }

    @Test func theJoinedErrorListIsTheMessageWhenTheBodyCarriesOne() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/1/messages.json": StubFeedServer.Behavior(status: 400,
                body: Self.json(#"{"user":"usr","errors":["bad token","no user"],"status":1,"request":"abc"}"#)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                let prefix = Self.prefix(of: server)
                do {
                    try await PushoverClient(user: "usr", token: "tok", priority: 3, device: "",
                        urlPrefix: prefix).send(feed: feed, entries: [first], using: client)
                    Issue.record("a status over 400 must throw")
                } catch let error as IntegrationError {
                    #expect(error.description ==
                        "pushover: unable to send message: pushover: API error: status=400 bad token,no user")
                }
            }
        }
    }

    /// Without a list, the message is Go's `resp.Status` — the code and the reason phrase — which is why
    /// the code appears twice: `status=%d %s` with `%s` already holding the code.
    @Test func anEmptyErrorListFallsBackToTheStatusLine() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/1/messages.json": StubFeedServer.Behavior(status: 400,
                body: Self.json(#"{"user":"usr","errors":[],"status":1,"request":"abc"}"#)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await PushoverClient(user: "usr", token: "tok", priority: 3, device: "",
                        urlPrefix: Self.prefix(of: server))
                        .send(feed: feed, entries: [first], using: client)
                    Issue.record("a status over 400 must throw")
                } catch let error as IntegrationError {
                    #expect(error.description ==
                        "pushover: unable to send message: pushover: API error: status=400 400 Bad Request")
                }
            }
        }
    }

    /// The same fallback when the body cannot be read at all, which is what the reference's decode error
    /// leaves: the status line, not the decode failure.
    @Test func anUndecodableBodyFallsBackToTheStatusLine() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/1/messages.json": StubFeedServer.Behavior(status: 400, body: Data("not json".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await PushoverClient(user: "usr", token: "tok", priority: 3, device: "",
                        urlPrefix: Self.prefix(of: server))
                        .send(feed: feed, entries: [first], using: client)
                    Issue.record("a status over 400 must throw")
                } catch let error as IntegrationError {
                    #expect(error.description ==
                        "pushover: unable to send message: pushover: API error: status=400 400 Bad Request")
                }
            }
        }
    }

    @Test func eitherHalfOfTheGuardThrowsBeforeAnythingIsSent() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/1/messages.json": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                for (token, user) in [("tok", ""), ("", "usr")] {
                    do {
                        try await PushoverClient(user: user, token: token, priority: 3, device: "",
                            urlPrefix: Self.prefix(of: server))
                            .send(feed: feed, entries: [first], using: client)
                        Issue.record("the guard must throw for an empty \(token.isEmpty ? "token" : "user")")
                    } catch let error as IntegrationError {
                        #expect(error.description == "pushover token and user are required")
                    }
                }
                #expect(server.received(for: "/1/messages.json").isEmpty, "the guard runs before the request")
            }
        }
    }

    /// The default prefix, read because the guard passed and the request went to a host the client
    /// refuses: the message carries the prefix the client kept, which is the default.
    @Test func anEmptyPrefixKeepsTheReferencesDefault() {
        #expect(PushoverClient(user: "usr", token: "tok", priority: 3, device: "").urlPrefix
            == "https://api.pushover.net")
    }

    @Test func aTransportFailureIsWrappedByBothPhrases() async throws {
        try await IntegrationTestSupport.withClient(allowPrivateNetworks: false) { client in
            do {
                try await PushoverClient(user: "usr", token: "tok", priority: 3, device: "",
                    urlPrefix: "http://127.0.0.1")
                    .send(feed: feed, entries: [first], using: client)
                Issue.record("a transport failure must throw")
            } catch let error as IntegrationError {
                #expect(error.description ==
                    "pushover: unable to send message: pushover: unable to send request: "
                    + "fetcher: refusing to access private network host 127.0.0.1")
            }
        }
    }
}
