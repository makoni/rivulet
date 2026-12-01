// Ported from Miniflux internal/integration/telegrambot (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import NIOHTTP1

/// The Telegram bot client: the request the reference's `SendMessage` builds with `http.NewRequest` and
/// sends through `client.NewClientWithOptions`, which is `IntegrationHTTPClient` here, with the message
/// shape `PushEntry` builds.
///
/// The document is `telegrambot.MessageRequest`, so the key order is the order the struct declares:
/// `chat_id`, `message_thread_id`, `text`, `parse_mode`, `disable_web_page_preview`,
/// `disable_notification`, `reply_markup`. The two booleans are not `omitempty`, so `false` is written
/// rather than dropped, which `TelegramClientTests` pins; the three `omitempty` fields are pinned on both
/// sides — the topic reads nil and zero, which a write that only checked nil answers differently.
///
/// The text is the reference's `fmt.Sprintf` with `%q` over the entry url, so the quotes around the href
/// are `GoQuote`'s and a url that carries a quote keeps the escape. The button row holds only the
/// article button: the reference's Miniflux button needs a web UI this port does not have, and the
/// comments button needs a column this port does not have. Both differences are recorded in
/// `docs/parity.md`. The path is the reference's `url.JoinPath` of the endpoint, `/bot<token>` and
/// `/sendMessage`, through the port's `URLJoinPath`.
public struct TelegramClient: Sendable {
    /// `telegramAPIEndpoint` in the reference, which is a constant there. The endpoint parameter exists so
    /// the tests can point the client at a local server; an empty one keeps this endpoint.
    public static let defaultEndpoint = "https://api.telegram.org"

    /// `HTMLFormatting`, the only parse mode `PushEntry` uses.
    public static let htmlParseMode = "HTML"

    /// The text of the article button, which is the reference's wording.
    public static let articleButtonLabel = "Go to article"

    /// The endpoint the client sends to, with the default applied.
    public let endpoint: String

    private let botToken: String
    private let chatID: String
    private let topicID: Int?
    private let disableWebPagePreview: Bool
    private let disableNotification: Bool
    private let disableButtons: Bool

    /// Creates a client, as `NewClient` does, with the default endpoint when the setting is empty.
    public init(botToken: String, chatID: String, topicID: Int?, endpoint: String = "",
        disableWebPagePreview: Bool = false, disableNotification: Bool = false,
        disableButtons: Bool = false) {
        self.endpoint = endpoint.isEmpty ? Self.defaultEndpoint : endpoint
        self.botToken = botToken
        self.chatID = chatID
        self.topicID = topicID
        self.disableWebPagePreview = disableWebPagePreview
        self.disableNotification = disableNotification
        self.disableButtons = disableButtons
    }

    /// `PushEntry` and `SendMessage` together: the text, the row, the request, and the two failure shapes.
    public func send(feed: NotificationFeed, entry: NotificationEntry,
        using client: IntegrationHTTPClient) async throws {
        // `PushEntry` builds the row here; this port has no web UI for the Miniflux button and no column
        // for the comments button, so the row is the article button alone.
        let buttons: [(text: String, url: String)] = disableButtons ? []
            : [(text: Self.articleButtonLabel, url: entry.url)]

        let path: String
        do {
            path = try Self.path(endpoint: endpoint, botToken: botToken)
        } catch {
            throw IntegrationError.failed("telegram: unable to join base URL and path: \(error)")
        }

        let request = IntegrationRequest(url: path, method: .POST, headers: ["Accept": "application/json"])
            .withJSONBody(Data(Self.messageBody(chatID: chatID, topicID: topicID,
                text: Self.text(feedTitle: feed.title, entryURL: entry.url, entryTitle: entry.title),
                parseMode: Self.htmlParseMode, disableWebPagePreview: disableWebPagePreview,
                disableNotification: disableNotification, buttons: buttons).utf8))

        let response: FetchResponse
        do {
            response = try await client.send(request)
        } catch {
            throw IntegrationError.failed("telegram: unable to send request: \(error)")
        }

        let answer: TelegramAnswer
        do {
            answer = try Self.answer(from: response.body)
        } catch {
            // The reference's phrase keeps the word "discovery" here, which `TelegramClientTests` pins as
            // it is: the body it reads is the message response.
            throw IntegrationError.failed("telegram: unable to decode discovery response: \(error)")
        }

        guard !answer.ok else { return }
        throw IntegrationError.failed(
            "telegram: unable to send message: \(answer.answerDescription) (error code is \(answer.errorCode))")
    }

    /// The url `url.JoinPath(endpoint, "/bot"+token, "/sendMessage")` answers. Go joins the elements with
    /// `path.Join`, which gives the same path for the two elements as for their concatenation, so the port
    /// joins one element; a base path is kept, and an invalid escape in the token is the join's error.
    static func path(endpoint: String, botToken: String) throws -> String {
        try URLJoinPath.join(baseURL: endpoint, path: "/bot" + botToken + "/sendMessage")
    }

    /// `fmt.Sprintf(`<b>%s</b> - <a href=%q>%s</a>`, feed.Title, entry.URL, entry.Title)`.
    static func text(feedTitle: String, entryURL: String, entryTitle: String) -> String {
        "<b>" + feedTitle + "</b> - <a href=" + GoQuote.quote(entryURL) + ">" + entryTitle + "</a>"
    }

    /// `json.Marshal` of `MessageRequest`, in the order the struct declares it. `reply_markup` is a
    /// pointer, so no row means the key is not written at all.
    static func messageBody(chatID: String, topicID: Int?, text: String, parseMode: String,
        disableWebPagePreview: Bool, disableNotification: Bool,
        buttons: [(text: String, url: String)]) -> String {
        var pairs: [(key: String, value: JSONDocument)] = [(key: "chat_id", value: .string(chatID))]
        if let topicID, topicID != 0 { pairs.append((key: "message_thread_id", value: .integer(topicID))) }
        pairs.append((key: "text", value: .string(text)))
        if !parseMode.isEmpty { pairs.append((key: "parse_mode", value: .string(parseMode))) }
        pairs.append((key: "disable_web_page_preview", value: .boolean(disableWebPagePreview)))
        pairs.append((key: "disable_notification", value: .boolean(disableNotification)))
        if !buttons.isEmpty {
            let row: [JSONDocument] = buttons.map { button -> JSONDocument in
                var buttonPairs: [(key: String, value: JSONDocument)] = [
                    (key: "text", value: .string(button.text))
                ]
                if !button.url.isEmpty { buttonPairs.append((key: "url", value: .string(button.url))) }
                return .object(buttonPairs)
            }
            let markupPairs: [(key: String, value: JSONDocument)] = [
                (key: "inline_keyboard", value: .array([.array(row)]))
            ]
            pairs.append((key: "reply_markup", value: .object(markupPairs)))
        }
        return JSONDocument.object(pairs).written()
    }

    /// `json.NewDecoder(response.Body).Decode(&messageResponse)` for the three fields the answer reads. A
    /// `null` document is the zero answer and any other non-object the type error, as for the struct.
    /// The field read is `JSONFieldRead`'s rule: `null` leaves a field as it started, a value of the wrong
    /// type is `UnmarshalTypeError` — which is what the decode failure reports — and a key written twice
    /// keeps the last assignment, with a rejected one the failure. `result` is not read because the caller returns
    /// the message and the provider does not use it.
    static func answer(from body: Data) throws -> TelegramAnswer {
        var answer = TelegramAnswer()
        let document = try JSONReader.read(body)
        let members: [JSONMember]
        switch document {
        case .object(let read): members = read
        // `literalStore` ignores `null` for a struct, so the decode succeeds with every field at zero.
        case .null: return answer
        default:
            throw JSONError.unmarshalTypeError(value: Self.word(document),
                target: "telegrambot.MessageResponse")
        }

        for member in members {
            switch member.key {
            case "ok":
                switch member.value {
                case .boolean(let value): answer.ok = value
                case .null: break
                default: throw JSONError.unmarshalTypeError(value: Self.word(member.value), target: "bool")
                }
            case "error_code":
                switch member.value {
                case .number(let text):
                    guard let value = try? GoParseInt.parse(text) else {
                        throw JSONError.unmarshalTypeError(value: "number " + text, target: "int")
                    }
                    answer.errorCode = Int(value)
                case .null: break
                default: throw JSONError.unmarshalTypeError(value: Self.word(member.value), target: "int")
                }
            case "description":
                switch member.value {
                case .string(let value): answer.answerDescription = value
                case .null: break
                default: throw JSONError.unmarshalTypeError(value: Self.word(member.value), target: "string")
                }
            default: break
            }
        }
        return answer
    }

    /// The word Go names a value with in `UnmarshalTypeError`: the kind the literal is, which is
    /// `JSONFieldRead`'s rule for the same message.
    private static func word(_ value: JSONValue) -> String {
        switch value {
        case .number: return "number"
        case .boolean: return "bool"
        case .string: return "string"
        case .array: return "array"
        case .object: return "object"
        case .null: return "null"
        }
    }
}
