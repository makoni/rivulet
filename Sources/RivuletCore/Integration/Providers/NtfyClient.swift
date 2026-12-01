// Ported from Miniflux internal/integration/ntfy/ntfy.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import NIOHTTP1

/// The ntfy client: the request the reference builds with `http.NewRequest` and sends through
/// `client.NewClientWithOptions`, which is `IntegrationHTTPClient` here.
///
/// The document shape is the reference's `ntfyMessage`, so the key order is the order the struct
/// declares and the `omitempty` fields are written only when they carry something — which is why a
/// message with no priority and no icon and no click answers three keys and not six. `NtfyClientTests`
/// pins both cases against the reference's own output. The reference points the click at its own
/// `<base>/unread/entry/<id>` page when the account's internal-links setting is on; this port has no web
/// UI to point at, so the click is the entry's url as it is and an empty url stays out of the document.
/// That difference is recorded in `docs/parity.md`.
public struct NtfyClient: Sendable {
    /// `defaultNtfyURL` in the reference: an empty setting keeps this url.
    public static let defaultURL = "https://ntfy.sh"

    /// The url the client sends to, with the default applied.
    public let url: String

    private let topic: String
    private let apiToken: String
    private let username: String
    private let password: String
    private let iconURL: String
    private let priority: Int

    /// Creates a client, as `NewClient` does, with the default url when the setting is empty.
    public init(url: String, topic: String, apiToken: String, username: String, password: String,
        iconURL: String, priority: Int) {
        self.url = url.isEmpty ? Self.defaultURL : url
        self.topic = topic
        self.apiToken = apiToken
        self.username = username
        self.password = password
        self.iconURL = iconURL
        self.priority = priority
    }

    /// `SendMessages`: one request per entry, stopping at the first failure, which is what the pin that
    /// counts requests reads. The reference has no settings guard here — an empty topic still sends, so
    /// this port sends too.
    public func send(feed: NotificationFeed, entries: [NotificationEntry],
        using client: IntegrationHTTPClient) async throws {
        for entry in entries {
            let body = Data(Self.messageBody(topic: topic, message: entry.title, title: feed.title,
                priority: priority, icon: iconURL, click: entry.url).utf8)
            let request = IntegrationRequest(url: url, method: .POST, headers: Self.authHeaders(
                apiToken: apiToken, username: username, password: password)).withJSONBody(body)

            let response: FetchResponse
            do {
                response = try await client.send(request)
            } catch {
                throw IntegrationError.failed("ntfy: unable to send request: \(error)")
            }

            if response.status >= 400 {
                throw IntegrationError.failed(
                    "ntfy: incorrect response status code \(response.status) for url \(url)")
            }
        }
    }

    /// `json.Marshal` of `model.NtfyMessage`: the order the struct declares, with each `omitempty`
    /// field written only when it is not empty. `tags` and `actions` are never written on this path:
    /// the reference builds them as empty slices, and `omitempty` drops an empty slice.
    static func messageBody(topic: String, message: String, title: String, priority: Int,
        icon: String, click: String) -> String {
        var pairs: [(key: String, value: JSONDocument)] = [
            (key: "topic", value: .string(topic)),
            (key: "message", value: .string(message)),
            (key: "title", value: .string(title)),
        ]
        if priority != 0 { pairs.append((key: "priority", value: .integer(priority))) }
        if !icon.isEmpty { pairs.append((key: "icon", value: .string(icon))) }
        if !click.isEmpty { pairs.append((key: "click", value: .string(click))) }
        return JSONDocument.object(pairs).written()
    }

    /// The bearer token then `SetBasicAuth`, in the reference's order: both `Set` the same name, so the
    /// last value wins and the basic credentials are what survives when both are set. Go
    /// canonicalizes the name, which is why both are written under `Authorization` here.
    static func authHeaders(apiToken: String, username: String, password: String) -> [String: String] {
        var headers: [String: String] = [:]
        if !apiToken.isEmpty { headers["Authorization"] = "Bearer \(apiToken)" }
        if !username.isEmpty && !password.isEmpty {
            headers["Authorization"] = "Basic \(Data("\(username):\(password)".utf8).base64EncodedString())"
        }
        return headers
    }
}
