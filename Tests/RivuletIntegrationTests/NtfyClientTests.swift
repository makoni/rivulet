import Foundation
import Testing
@testable import RivuletCore

/// `NtfyClient` against the stub server.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the post to the url
/// the client was given rather than to `url/topic`, which a builder that appends the topic to the path
/// fails on — the path read is the pin for that rule; the body bytes, which a write that sorted the
/// keys or escaped nothing fails; the three `omitempty` classes, each pinned present and absent; the
/// bearer name, the basic name, the basic written only when both of its halves are set, which a client
/// that wrote it for either half fails, and the basic winning over the bearer when both are set, which a
/// client that wrote the basic first fails; the stop at the first failure, which a loop that kept going fails
/// on the request count; the status message; and the default url, which an empty url that stayed empty
/// fails. What these pins cannot fail on: the internal-links rule, which is not ported because this port
/// has no web UI to point the click at, as `docs/parity.md` records.
@Suite struct NtfyClientTests {
    private let feed = NotificationFeed(id: 7, userID: 1, categoryID: 3,
        categoryTitle: "News & <tag>", feedURL: "https://example.com/feed.xml",
        siteURL: "https://example.com", title: "Feed & \"q\" <t>", checkedAt: 1700000000)

    private let first = NotificationEntry(id: 42, userID: 1, feedID: 7, status: "unread", hash: "h42",
        title: "E & <b> \"q\"", url: "https://example.com/e&x",
        publishedAt: 1700000100, createdAt: 1700000110, changedAt: 1700000120,
        content: "c <p> & \"x\"", author: "A & B", starred: true, readingTime: 4, enclosures: [])

    /// An entry with no url, which is the case that keeps `click` out of the document.
    private let noURL = NotificationEntry(id: 43, userID: 1, feedID: 7, status: "unread", hash: "h43",
        title: "S & <2>", url: "", publishedAt: 1700000130, createdAt: 1700000140, changedAt: 1700000150,
        content: "c2", author: "A", starred: false, readingTime: 2, enclosures: [])

    private static let fullBody = #"{"topic":"mytopic","message":"E \u0026 \u003cb\u003e \"q\"","title":"Feed \u0026 \"q\" \u003ct\u003e","priority":3,"icon":"https://example.com/icon.png","click":"https://example.com/e\u0026x"}"#

    private static let omittedBody = #"{"topic":"mytopic","message":"S \u0026 \u003c2\u003e","title":"Feed \u0026 \"q\" \u003ct\u003e"}"#

    @Test func oneEntryPerCallPostsTheDocumentToTheUrlAndNotToTheTopicPath() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/publish": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await NtfyClient(url: server.url("/publish").absoluteString, topic: "mytopic",
                    apiToken: "", username: "", password: "",
                    iconURL: "https://example.com/icon.png", priority: 3)
                    .send(feed: feed, entries: [first], using: client)

                let sent = try #require(server.received(for: "/publish").first)
                #expect(sent.method == "POST")
                // The topic travels in the document, not in the path.
                #expect(sent.target == "/publish")
                #expect(String(decoding: sent.body, as: UTF8.self) == Self.fullBody)
                #expect(sent.headers["Content-Type"] == "application/json")
                #expect(sent.headers["Authorization"] == nil)
            }
        }
    }

    @Test func theOptionalKeysAreWrittenWhenTheyAreSetAndLeftOutWhenTheyAreNot() {
        // `tags` and `actions` are never written here: the reference builds them empty, and `omitempty`
        // drops an empty slice.
        #expect(NtfyClient.messageBody(topic: "mytopic", message: first.title, title: feed.title,
            priority: 3, icon: "https://example.com/icon.png", click: first.url) == Self.fullBody)
        #expect(NtfyClient.messageBody(topic: "mytopic", message: noURL.title, title: feed.title,
            priority: 0, icon: "", click: "") == Self.omittedBody)
    }

    @Test func theBearerTokenIsSentWhenItIsTheOnlyCredential() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/publish": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await NtfyClient(url: server.url("/publish").absoluteString, topic: "mytopic",
                    apiToken: "tok123", username: "", password: "", iconURL: "", priority: 0)
                    .send(feed: feed, entries: [first], using: client)

                let sent = try #require(server.received(for: "/publish").first)
                #expect(sent.headers["Authorization"] == "Bearer tok123")
            }
        }
    }

    @Test func basicAuthIsSentWhenUserAndPasswordAreBothSet() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/publish": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await NtfyClient(url: server.url("/publish").absoluteString, topic: "mytopic",
                    apiToken: "", username: "usr", password: "pass", iconURL: "", priority: 0)
                    .send(feed: feed, entries: [first], using: client)

                let sent = try #require(server.received(for: "/publish").first)
                #expect(sent.headers["Authorization"] == "Basic dXNyOnBhc3M=")
            }
        }
    }

    /// `SetBasicAuth` runs only when both halves are set, so a user name or a password alone leaves the
    /// bearer token, or nothing, as the header.
    @Test func oneHalfOfTheBasicPairIsNotSent() {
        #expect(NtfyClient.authHeaders(apiToken: "", username: "usr", password: "") == [:])
        #expect(NtfyClient.authHeaders(apiToken: "", username: "", password: "pass") == [:])
        #expect(NtfyClient.authHeaders(apiToken: "tok123", username: "usr", password: "")
            == ["Authorization": "Bearer tok123"])
    }

    @Test func basicWinsWhenBothCredentialsAreSet() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/publish": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await NtfyClient(url: server.url("/publish").absoluteString, topic: "mytopic",
                    apiToken: "tok123", username: "usr", password: "pass", iconURL: "", priority: 0)
                    .send(feed: feed, entries: [first], using: client)

                let sent = try #require(server.received(for: "/publish").first)
                // `SetBasicAuth` writes the same name after the bearer, so one value survives.
                let auth = sent.headers.filter { $0.key.lowercased() == "authorization" }
                #expect(auth.count == 1, "one authorization header on the wire: \(auth)")
                #expect(auth.values.first == "Basic dXNyOnBhc3M=")
            }
        }
    }

    @Test func theFirstFailureStopsTheLoop() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/publish": StubFeedServer.Behavior(status: 400, body: Data("no".utf8)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await NtfyClient(url: server.url("/publish").absoluteString, topic: "mytopic",
                        apiToken: "", username: "", password: "", iconURL: "", priority: 0)
                        .send(feed: feed, entries: [first, noURL], using: client)
                    Issue.record("a status over 400 must throw")
                } catch let error as IntegrationError {
                    #expect(error.description ==
                        "ntfy: incorrect response status code 400 for url \(server.url("/publish").absoluteString)")
                }
                #expect(server.received(for: "/publish").count == 1, "the loop returns at the first failure")
            }
        }
    }

    @Test func anEmptyUrlKeepsTheReferencesDefault() {
        #expect(NtfyClient(url: "", topic: "mytopic", apiToken: "", username: "", password: "",
            iconURL: "", priority: 0).url == "https://ntfy.sh")
    }

    @Test func aTransportFailureIsWrappedWithTheProvidersPrefix() async throws {
        try await IntegrationTestSupport.withClient { client in
            do {
                try await NtfyClient(url: "http://[bad", topic: "mytopic", apiToken: "", username: "",
                    password: "", iconURL: "", priority: 0)
                    .send(feed: feed, entries: [first], using: client)
                Issue.record("a transport failure must throw")
            } catch let error as IntegrationError {
                #expect(error.description ==
                    "ntfy: unable to send request: fetcher: http://[bad is not an http(s) URL")
            }
        }
    }
}
