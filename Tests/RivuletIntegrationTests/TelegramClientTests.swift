import Foundation
import Testing
@testable import RivuletCore

/// `TelegramClient` against the stub server.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the path, which is the
/// endpoint joined with `/bot<token>/sendMessage`, so a client that left the token or the method out
/// fails on the path read, and a base path that is kept with one slash before the token, which a client
/// that appended the elements to an endpoint ending in a slash fails; the body bytes for an input whose
/// titles carry `<`, `&` and `"`, which a write that sorted the struct's keys fails on because `text`
/// would move after `parse_mode`; the text itself, which is the reference's `%q` over the entry url —
/// the quotes around the href are `GoQuote`'s, so a builder that wrote the url bare fails; the three
/// `omitempty` classes, each pinned present and absent: the topic on both sides (nil and zero both drop
/// the key, which a write that only checked nil fails on), the parse mode, and the reply markup when
/// buttons are disabled; a button whose url is empty, which is the case that keeps `url` out of the
/// button; the two plain booleans, which are written whatever they are, so a write that treated them as
/// `omitempty` fails; the `ok` branches, where a false answer names the description and the error code;
/// a `null` body, which is the zero answer and not a decode failure, and a top-level array, which is
/// the type error; the decode failure, whose message is the reference's phrase with the reader's error
/// after it; and the transport wrap. What these pins cannot fail on: the encoding branch, which cannot
/// arise for a document this type can build. The row holds only the article button: the reference's
/// Miniflux button needs a web UI this port does not have, and the comments button needs a column this
/// port does not have — both are recorded in `docs/parity.md`.
@Suite struct TelegramClientTests {
    private let feed = NotificationFeed(id: 7, userID: 1, categoryID: 3,
        categoryTitle: "News & <tag>", feedURL: "https://example.com/feed.xml",
        siteURL: "https://example.com", title: "Feed & \"q\" <t>", checkedAt: 1700000000)

    private let first = NotificationEntry(id: 42, userID: 1, feedID: 7, status: "unread", hash: "h42",
        title: "E & <b> \"q\"", url: "https://example.com/e&x",
        publishedAt: 1700000100, createdAt: 1700000110, changedAt: 1700000120,
        content: "c <p> & \"x\"", author: "A & B", starred: true, readingTime: 4, enclosures: [])

    /// An entry with no url, which is the case that keeps `url` out of the button and writes the href as
    /// the two quotes `GoQuote` gives for an empty value.
    private let noURL = NotificationEntry(id: 43, userID: 1, feedID: 7, status: "unread", hash: "h43",
        title: "E & <b> \"q\"", url: "", publishedAt: 1700000130, createdAt: 1700000140,
        changedAt: 1700000150, content: "c2", author: "A", starred: false, readingTime: 2, enclosures: [])

    // The text as the builder writes it, with the characters; the bodies below carry the escaped form,
    // which is what the wire shows.
    private static let textOfFirst = #"<b>Feed & "q" <t></b> - <a href="https://example.com/e&x">E & <b> "q"</a>"#
    private static let textOfNoURL = #"<b>Feed & "q" <t></b> - <a href="">E & <b> "q"</a>"#

    private static let bodyNoTopic = #"{"chat_id":"chatid","text":"\u003cb\u003eFeed \u0026 \"q\" \u003ct\u003e\u003c/b\u003e - \u003ca href=\"https://example.com/e\u0026x\"\u003eE \u0026 \u003cb\u003e \"q\"\u003c/a\u003e","parse_mode":"HTML","disable_web_page_preview":false,"disable_notification":false,"reply_markup":{"inline_keyboard":[[{"text":"Go to article","url":"https://example.com/e\u0026x"}]]}}"#

    private static let bodyWithTopic = #"{"chat_id":"chatid","message_thread_id":5,"text":"\u003cb\u003eFeed \u0026 \"q\" \u003ct\u003e\u003c/b\u003e - \u003ca href=\"https://example.com/e\u0026x\"\u003eE \u0026 \u003cb\u003e \"q\"\u003c/a\u003e","parse_mode":"HTML","disable_web_page_preview":true,"disable_notification":false,"reply_markup":{"inline_keyboard":[[{"text":"Go to article","url":"https://example.com/e\u0026x"}]]}}"#

    private static let bodyNoButtons = #"{"chat_id":"chatid","text":"\u003cb\u003eFeed \u0026 \"q\" \u003ct\u003e\u003c/b\u003e - \u003ca href=\"https://example.com/e\u0026x\"\u003eE \u0026 \u003cb\u003e \"q\"\u003c/a\u003e","parse_mode":"HTML","disable_web_page_preview":false,"disable_notification":false}"#

    private static let bodyNoParseMode = #"{"chat_id":"chatid","text":"\u003cb\u003eFeed \u0026 \"q\" \u003ct\u003e\u003c/b\u003e - \u003ca href=\"https://example.com/e\u0026x\"\u003eE \u0026 \u003cb\u003e \"q\"\u003c/a\u003e","disable_web_page_preview":false,"disable_notification":false,"reply_markup":{"inline_keyboard":[[{"text":"Go to article","url":"https://example.com/e\u0026x"}]]}}"#

    private static let bodyButtonWithoutURL = #"{"chat_id":"chatid","text":"\u003cb\u003eFeed \u0026 \"q\" \u003ct\u003e\u003c/b\u003e - \u003ca href=\"\"\u003eE \u0026 \u003cb\u003e \"q\"\u003c/a\u003e","parse_mode":"HTML","disable_web_page_preview":false,"disable_notification":true,"reply_markup":{"inline_keyboard":[[{"text":"Go to article"}]]}}"#

    /// The same document without `parse_mode`, which is what `omitempty` gives for no formatting: the two
    /// booleans are still written, so `false` is not the same as absent.
    private static let bodyNoButtonsNoParseMode = #"{"chat_id":"chatid","text":"\u003cb\u003eFeed \u0026 \"q\" \u003ct\u003e\u003c/b\u003e - \u003ca href=\"https://example.com/e\u0026x\"\u003eE \u0026 \u003cb\u003e \"q\"\u003c/a\u003e","disable_web_page_preview":false,"disable_notification":false}"#

    private static func json(_ text: String) -> Data { Data(text.utf8) }

    @Test func theMessagePostsToTheEndpointWithTheTokenInThePath() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/bot123/sendMessage": StubFeedServer.Behavior(body: Self.json(
                #"{"ok":true,"error_code":0,"description":"","result":{"message_id":1}}"#)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                try await TelegramClient(botToken: "123", chatID: "chatid", topicID: nil,
                    endpoint: Self.prefix(of: server)).send(feed: feed, entry: first, using: client)

                let sent = try #require(server.received(for: "/bot123/sendMessage").first)
                #expect(sent.method == "POST")
                #expect(sent.target == "/bot123/sendMessage")
                #expect(String(decoding: sent.body, as: UTF8.self) == Self.bodyNoTopic)
                #expect(sent.headers["Content-Type"] == "application/json")
                // The reference sets `Accept` here, which is the name the integration client does not
                // add on its own path.
                #expect(sent.headers["Accept"] == "application/json")
                #expect(sent.headers["User-Agent"] == "Rivulet/\(RivuletCore.version)")
            }
        }
    }

    /// The text read on the builder itself, so the shape and the quoting are the builder's rule and not
    /// only the bytes on the wire.
    @Test func theTextIsTheReferenceShapeWithTheQuotedURL() {
        // `%q` is `GoQuote`, so the href carries the quotes the reference writes.
        #expect(TelegramClient.text(feedTitle: feed.title, entryURL: first.url, entryTitle: first.title)
            == Self.textOfFirst)
        #expect(TelegramClient.text(feedTitle: feed.title, entryURL: "", entryTitle: first.title)
            == Self.textOfNoURL)
        // A url that carries a quote keeps the escape Go's `%q` gives it.
        #expect(TelegramClient.text(feedTitle: feed.title, entryURL: "https://example.com/a\"b",
            entryTitle: first.title) == #"<b>Feed & "q" <t></b> - <a href="https://example.com/a\"b">E & <b> "q"</a>"#)
    }

    @Test func theOptionalKeysArePinnedOnBothSides() {
        // Topic: nil and zero both drop the key, five writes it.
        #expect(TelegramClient.messageBody(chatID: "chatid", topicID: nil, text: Self.textOfFirst,
            parseMode: "HTML", disableWebPagePreview: false, disableNotification: false,
            buttons: [(text: "Go to article", url: first.url)]) == Self.bodyNoTopic)
        #expect(TelegramClient.messageBody(chatID: "chatid", topicID: 0, text: Self.textOfFirst,
            parseMode: "HTML", disableWebPagePreview: false, disableNotification: false,
            buttons: [(text: "Go to article", url: first.url)]) == Self.bodyNoTopic)
        #expect(TelegramClient.messageBody(chatID: "chatid", topicID: 5, text: Self.textOfFirst,
            parseMode: "HTML", disableWebPagePreview: true, disableNotification: false,
            buttons: [(text: "Go to article", url: first.url)]) == Self.bodyWithTopic)

        // Buttons disabled: no `reply_markup` at all, which is the reference's `omitempty` pointer.
        #expect(TelegramClient.messageBody(chatID: "chatid", topicID: nil, text: Self.textOfFirst,
            parseMode: "HTML", disableWebPagePreview: false, disableNotification: false, buttons: [])
            == Self.bodyNoButtons)

        // A button with an empty url keeps `text` and drops `url`; the entry with no url is the input.
        let noURLText = TelegramClient.text(feedTitle: feed.title, entryURL: noURL.url,
            entryTitle: noURL.title)
        #expect(noURLText == Self.textOfNoURL)
        #expect(TelegramClient.messageBody(chatID: "chatid", topicID: nil, text: noURLText,
            parseMode: "HTML", disableWebPagePreview: false, disableNotification: true,
            buttons: [(text: "Go to article", url: noURL.url)]) == Self.bodyButtonWithoutURL)

        // An empty parse mode is dropped, which is what `omitempty` gives for no formatting.
        #expect(TelegramClient.messageBody(chatID: "chatid", topicID: nil, text: Self.textOfFirst,
            parseMode: "", disableWebPagePreview: false, disableNotification: false,
            buttons: [(text: "Go to article", url: first.url)]) == Self.bodyNoParseMode)

        // The two booleans are written whatever they are, so `false` is not the same as absent.
        #expect(TelegramClient.messageBody(chatID: "chatid", topicID: nil, text: Self.textOfFirst,
            parseMode: "", disableWebPagePreview: false, disableNotification: false, buttons: [])
            == Self.bodyNoButtonsNoParseMode)
    }

    @Test func aFalseAnswerNamesTheDescriptionAndTheErrorCode() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/bot123/sendMessage": StubFeedServer.Behavior(body: Self.json(
                #"{"ok":false,"error_code":403,"description":"bot was blocked by the user","result":null}"#)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await TelegramClient(botToken: "123", chatID: "chatid", topicID: nil,
                        endpoint: Self.prefix(of: server)).send(feed: feed, entry: first, using: client)
                    Issue.record("a false answer must throw")
                } catch let error as IntegrationError {
                    #expect(error.description ==
                        "telegram: unable to send message: bot was blocked by the user (error code is 403)")
                }
            }
        }
    }

    /// `Decode` of `null` into the reference's struct succeeds and leaves every field at its zero value,
    /// so the answer is a false `ok` with an empty description and code 0 — not a decode failure. A
    /// top-level value of another type is the decode failure, as the reference's `UnmarshalTypeError`.
    @Test func aNullBodyIsTheZeroAnswerAndAnArrayIsTheDecodeFailure() throws {
        #expect(try TelegramClient.answer(from: Self.json("null")) == TelegramAnswer())
        #expect(throws: JSONError.unmarshalTypeError(value: "array",
            target: "telegrambot.MessageResponse")) {
            try TelegramClient.answer(from: Self.json("[]"))
        }
        // A number the `int` field cannot take is named with its literal, as `literalStore` names it.
        #expect(throws: JSONError.unmarshalTypeError(value: "number 1.5", target: "int")) {
            try TelegramClient.answer(from: Self.json(#"{"ok":false,"error_code":1.5}"#))
        }
    }

    /// The decode failure keeps the reference's phrase, which reads oddly: `SendMessage` says "discovery
    /// response" although it is the message response, and the pin reads the phrase as the reference has
    /// it. The error after it is the reader's, pinned through an empty body.
    @Test func anUndecodableBodyIsReportedAsTheDecodeFailure() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/bot123/sendMessage": StubFeedServer.Behavior(body: Data()),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await TelegramClient(botToken: "123", chatID: "chatid", topicID: nil,
                        endpoint: Self.prefix(of: server)).send(feed: feed, entry: first, using: client)
                    Issue.record("an empty body must throw")
                } catch let error as IntegrationError {
                    #expect(error.description
                        == "telegram: unable to decode discovery response: unexpectedEnd")
                }
                #expect(server.received(for: "/bot123/sendMessage").count == 1)
            }
        }

        // A field of the wrong type is the decode failure as well, which a read that skipped the type
        // check would answer as an answer with the field left as it started, and so as `ok: false` with an
        // empty description rather than as a decode failure. Only the phrase is pinned: the wording after
        // it is the reader's, not the reference's.
        try await FetchTestSupport.withServer(behaviors: [
            "/bot123/sendMessage": StubFeedServer.Behavior(body: Self.json(#"{"ok":"true"}"#)),
        ]) { server in
            try await IntegrationTestSupport.withClient { client in
                do {
                    try await TelegramClient(botToken: "123", chatID: "chatid", topicID: nil,
                        endpoint: Self.prefix(of: server)).send(feed: feed, entry: first, using: client)
                    Issue.record("a field of the wrong type must throw")
                } catch let error as IntegrationError {
                    #expect(error.description.hasPrefix("telegram: unable to decode discovery response: "),
                        "got \(error.description)")
                }
            }
        }
    }

    @Test func aTransportFailureIsWrappedWithTheProvidersPrefix() async throws {
        try await IntegrationTestSupport.withClient(allowPrivateNetworks: false) { client in
            do {
                try await TelegramClient(botToken: "123", chatID: "chatid", topicID: nil,
                    endpoint: "http://127.0.0.1").send(feed: feed, entry: first, using: client)
                Issue.record("a transport failure must throw")
            } catch let error as IntegrationError {
                #expect(error.description ==
                    "telegram: unable to send request: fetcher: refusing to access private network host 127.0.0.1")
            }
        }
    }

    /// `url.JoinPath` keeps the endpoint's own path and joins the token and the method after it with one
    /// slash, which a plain append over an endpoint ending in a slash does not.
    @Test func anEndpointWithAPathKeepsItBeforeTheToken() throws {
        #expect(try TelegramClient.path(endpoint: "https://example.com/proxy/", botToken: "123:abc")
            == "https://example.com/proxy/bot123:abc/sendMessage")
    }

    /// `url.JoinPath` refuses an element with an invalid escape, before anything is sent.
    @Test func aTokenTheJoinRefusesIsReportedWithTheJoinPhrase() async throws {
        try await IntegrationTestSupport.withClient { client in
            do {
                try await TelegramClient(botToken: "12%zz", chatID: "chatid", topicID: nil,
                    endpoint: "https://example.com").send(feed: feed, entry: first, using: client)
                Issue.record("a token the join refuses must throw")
            } catch let error as IntegrationError {
                #expect(error.description.hasPrefix("telegram: unable to join base URL and path: "),
                    "got \(error.description)")
            }
        }
    }

    @Test func anEmptyEndpointKeepsTheReferencesDefault() {
        #expect(TelegramClient(botToken: "123", chatID: "chatid", topicID: nil).endpoint
            == "https://api.telegram.org")
    }

    private static func prefix(of server: StubFeedServer) -> String {
        String(server.url("/").absoluteString.dropLast())
    }
}
