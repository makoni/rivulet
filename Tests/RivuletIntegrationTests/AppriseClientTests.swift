import Foundation
import Testing
@testable import RivuletCore

/// `AppriseClient` against the stub server.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the path, which a
/// client that posts to the base URL rather than the joined `/notify` endpoint fails on — the base here
/// carries its own path, so the pin also reads Go's `path.Join` cleaning rather than a string append;
/// the message shape `[title](url)` with the two trailing newlines, which a builder that wrote the bare
/// title or one newline fails; the body bytes, where the difference is the key order, because the
/// reference marshals a `map[string]any` and Go sorts a map's keys, so `body`, `title`, `urls` is the
/// order here while the other providers keep their struct order; one request per entry rather than one
/// for the page, which a single-request client fails on by the request count; the status message, which
/// names the joined endpoint and not the base URL, so a message built from the base fails; the guard,
/// which covers either half and sends nothing when one half is empty; the endpoint error, which a client
/// that joined without checking the parse fails to report; and the transport wrap. What these pins cannot
/// fail on: the encoding branch, which cannot arise for a document this type can build.
@Suite struct AppriseClientTests {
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

    private static let apiPath = "/notify"

    // The message as the builder builds it — the characters, not the JSON escapes. The body pins below
    // carry the escaped form, which is what the wire shows.
    private static let firstMessage = "[E & <b> \"q\"](https://example.com/e&x)\n\n"

    private static let secondMessage = "[S & <2>](https://example.com/y&z)\n\n"

    private static let firstBody = #"{"body":"[E \u0026 \u003cb\u003e \"q\"](https://example.com/e\u0026x)\n\n","title":"Feed \u0026 \"q\" \u003ct\u003e","urls":"tgram://bottoken/chatid"}"#

    private static let secondBody = #"{"body":"[S \u0026 \u003c2\u003e](https://example.com/y\u0026z)\n\n","title":"Feed \u0026 \"q\" \u003ct\u003e","urls":"tgram://bottoken/chatid"}"#

    @Test func eachEntryPostsTheMapToTheJoinedEndpointAndNotToTheBaseURL() async throws {
        // A base with its own path, so the join is read as `path.Join` and not as an append: the
        // endpoint is `/app/notify`, and a client that posted to the base would be answered elsewhere.
        try await FetchTestSupport.withServer(behaviors: [
            "/app/notify": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await AppriseClient(servicesURL: "tgram://bottoken/chatid",
                    baseURL: server.url("/app").absoluteString)
                    .send(feed: feed, entries: [first, second], using: client)

                let sent = server.received(for: "/app/notify")
                // `#require` rather than an index, so a client that sends one request or posts
                // somewhere else fails the test with an issue instead of crashing on an empty read.
                let firstRequest = try #require(sent.first, "the first entry must be sent")
                let secondRequest = try #require(sent.last, "the second entry must be sent")
                #expect(sent.count == 2, "one request per entry, as the reference's loop sends")
                #expect(firstRequest.method == "POST")
                #expect(firstRequest.target == "/app/notify")
                #expect(String(decoding: firstRequest.body, as: UTF8.self) == Self.firstBody)
                #expect(String(decoding: secondRequest.body, as: UTF8.self) == Self.secondBody)
                #expect(firstRequest.headers["Content-Type"] == "application/json")
            }
        }
    }

    /// The message rule read on the builder itself, so the markdown link and the blank line are the
    /// builder's own rule and not only the bytes on the wire.
    @Test func theMessageIsTheTitleAsAMarkdownLinkFollowedByABlankLine() {
        #expect(AppriseClient.markdownMessage(for: first) == Self.firstMessage)
        #expect(AppriseClient.markdownMessage(for: second) == Self.secondMessage)
    }

    /// Go sorts a map's keys, which is the only place this provider's order differs from the reference's
    /// structs: `body` before `title` before `urls`.
    @Test func theDocumentIsAMapSoItsKeysComeOutSorted() {
        #expect(AppriseClient.notificationBody(message: Self.firstMessage, title: feed.title,
            servicesURL: "tgram://bottoken/chatid") == Self.firstBody)
    }

    @Test func status400NamesTheJoinedEndpointRatherThanTheBaseURL() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/app/notify": StubFeedServer.Behavior(status: 400, body: Data("no".utf8)),
        ]) { server in
            let base = server.url("/app").absoluteString
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await AppriseClient(servicesURL: "tgram://bottoken/chatid", baseURL: base)
                        .send(feed: feed, entries: [first], using: client)
                    Issue.record("a status over 400 must throw")
                } catch let error as IntegrationError {
                    #expect(error.description ==
                        "apprise: unable to send a notification: url=\(base)\(Self.apiPath) status=400")
                }
                #expect(server.received(for: "/app/notify").count == 1, "the loop returns at the first failure")
            }
        }
    }

    @Test func eitherHalfOfTheGuardThrowsBeforeAnythingIsSent() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/app/notify": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                for (baseURL, servicesURL) in [("", "tgram://bottoken/chatid"),
                    (server.url("/app").absoluteString, "")] {
                    do {
                        try await AppriseClient(servicesURL: servicesURL, baseURL: baseURL)
                            .send(feed: feed, entries: [first], using: client)
                        Issue.record("the guard must throw for \(baseURL.isEmpty ? "base URL" : "services URL")")
                    } catch let error as IntegrationError {
                        #expect(error.description == "apprise: missing base URL or services URL")
                    }
                }
                #expect(server.received(for: "/app/notify").isEmpty, "the guard runs before the request")
            }
        }
    }

    @Test func aBaseThatCannotBeParsedIsReportedAsTheEndpointError() async throws {
        try await IntegrationTestSupport.withClient { client in
            do {
                try await AppriseClient(servicesURL: "tgram://bottoken/chatid", baseURL: "http://[bad")
                    .send(feed: feed, entries: [first], using: client)
                Issue.record("an unparseable base must throw")
            } catch let error as IntegrationError {
                // The join's own error is reported through the reference's phrase, so only the prefix
                // can be pinned: the parse failure's wording is the URL layer's, not the reference's.
                #expect(error.description.hasPrefix("apprise: invalid API endpoint: "),
                    "got \(error.description)")
            }
        }
    }

    /// The transport pin reads a deterministic inner failure — the private-network rule, which is the
    /// fetcher's own message — so the whole wrapped string can be pinned rather than only its prefix.
    @Test func aTransportFailureIsWrappedWithTheProvidersPrefix() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/app/notify": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient(allowPrivateNetworks: false) { client in
                do {
                    try await AppriseClient(servicesURL: "tgram://bottoken/chatid",
                        baseURL: server.url("/app").absoluteString)
                        .send(feed: feed, entries: [first], using: client)
                    Issue.record("a transport failure must throw")
                } catch let error as IntegrationError {
                    #expect(error.description ==
                        "apprise: unable to send request: fetcher: refusing to access private network host 127.0.0.1")
                }
            }
        }
    }
}
