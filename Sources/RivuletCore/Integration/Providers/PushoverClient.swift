// Ported from Miniflux internal/integration/pushover/pushover.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import NIOHTTP1

/// The Pushover client: the request the reference builds with `http.NewRequest` and sends through
/// `client.NewClientWithOptions`, which is `IntegrationHTTPClient` here.
///
/// The document shape is `pushover.message`, so the key order is the order the struct declares —
/// `token`, `user`, `title`, `message`, `priority`, `url`, `url_title`, `device` — and `device` is the
/// only `omitempty` field. `PushoverClientTests` pins the order against the reference's own output, and
/// pins `device` on both sides.
///
/// The failure message is the reference's shape in two parts: `makeRequest` answers
/// `pushover: API error: status=<code> <message>`, where the message is the joined `errors` list when
/// the body carries one and Go's `resp.Status` otherwise, and `SendMessages` wraps whatever
/// `makeRequest` answered with `pushover: unable to send message:`. So a status failure carries the
/// provider's name twice, which is what the pin reads. `resp.Status` is Go's status line — the code and
/// the reason phrase — so the code appears twice in the message; the port reads the reason phrase from
/// NIO's `HTTPResponseStatus.reasonPhrase`, which matches Go's canonical `http.StatusText` table for the
/// codes these providers see.
public struct PushoverClient: Sendable {
    /// `defaultPushoverURL` in the reference: an empty setting keeps this prefix.
    public static let defaultURL = "https://api.pushover.net"

    /// The path `makeRequest` adds to the prefix.
    public static let apiPath = "/1/messages.json"

    /// The prefix, with the default applied.
    public let urlPrefix: String

    /// The priority after `NewClient`'s clamp, which is what the document writes.
    public let priority: Int

    private let user: String
    private let token: String
    private let device: String

    /// Creates a client, as `NewClient` does: the default prefix for an empty setting, and the priority
    /// clamped to the range Pushover accepts.
    public init(user: String, token: String, priority: Int, device: String, urlPrefix: String = "") {
        self.urlPrefix = urlPrefix.isEmpty ? Self.defaultURL : urlPrefix
        self.priority = min(max(priority, -2), 2)
        self.user = user
        self.token = token
        self.device = device
    }

    /// `SendMessages`: the guard, then one request per entry, stopping at the first failure, and the
    /// outer phrase around whatever `makeRequest` answered.
    public func send(feed: NotificationFeed, entries: [NotificationEntry],
        using client: IntegrationHTTPClient) async throws {
        guard !token.isEmpty && !user.isEmpty else {
            throw IntegrationError.failed("pushover token and user are required")
        }

        for entry in entries {
            do {
                try await Self.makeRequest(Self.body(token: token, user: user, title: feed.title,
                    message: entry.title, priority: priority, url: entry.url, device: device),
                    urlPrefix: urlPrefix, using: client)
            } catch let error as IntegrationError {
                throw IntegrationError.failed("pushover: unable to send message: \(error)")
            }
        }
    }

    /// `json.Marshal` of `pushover.message`, in the order the struct declares it; `device` is the only
    /// `omitempty` field, so an empty device is dropped. `url_title` is not `omitempty`, so the empty
    /// string the reference leaves it with is written.
    static func body(token: String, user: String, title: String, message: String, priority: Int,
        url: String, device: String) -> String {
        var pairs: [(key: String, value: JSONDocument)] = [
            (key: "token", value: .string(token)),
            (key: "user", value: .string(user)),
            (key: "title", value: .string(title)),
            (key: "message", value: .string(message)),
            (key: "priority", value: .integer(priority)),
            (key: "url", value: .string(url)),
            (key: "url_title", value: .string("")),
        ]
        if !device.isEmpty { pairs.append((key: "device", value: .string(device))) }
        return JSONDocument.object(pairs).written()
    }

    /// `makeRequest`, with the guard, the status line, the joined `errors` list, and the two failure
    /// shapes. One entry here is the whole request for that entry; `SendMessages` is what loops.
    private static func makeRequest(_ body: String, urlPrefix: String,
        using client: IntegrationHTTPClient) async throws {
        let endpoint = urlPrefix + Self.apiPath
        let response: FetchResponse
        do {
            response = try await client.send(IntegrationRequest(url: endpoint, method: .POST)
                .withJSONBody(Data(body.utf8)))
        } catch {
            throw IntegrationError.failed("pushover: unable to send request: \(error)")
        }

        guard response.status >= 400 else { return }

        // `json.NewDecoder(resp.Body).Decode(&errResp)`: when the decode fails, or the list is empty,
        // the message is the status line rather than the decode failure. Go's `resp.Status` is the code
        // with the reason phrase, so the code is written twice in the reference's message.
        var errorMessage = "\(response.status) \(HTTPResponseStatus(statusCode: response.status).reasonPhrase)"
        // `len(errResp.Errors) > 0`: an empty list is not a message, so the status line stays.
        if let errors = Self.errorList(from: response.body), !errors.isEmpty {
            errorMessage = errors.joined(separator: ",")
        }

        throw IntegrationError.failed("pushover: API error: status=\(response.status) \(errorMessage)")
    }

    /// The `errors` field as the reference's decoder reads it: a list of strings, and nothing when the
    /// document cannot be read or the field is not a list of strings — which is the decode error Go
    /// reports for a field of the wrong type, and which leaves the status line as the message.
    private static func errorList(from body: Data) -> [String]? {
        guard let document = try? JSONReader.read(body) else { return nil }
        guard case .object(let members) = document else { return nil }
        guard let errors = members.first(where: { $0.key == "errors" })?.value else { return nil }
        guard case .array(let values) = errors else { return nil }

        var strings: [String] = []
        for value in values {
            guard case .string(let text) = value else { return nil }
            strings.append(text)
        }
        return strings
    }
}
