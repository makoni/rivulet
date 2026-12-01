// Ported from Miniflux internal/integration/apprise/apprise.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import NIOHTTP1

/// The Apprise client: the request the reference builds with `http.NewRequest` and sends through
/// `client.NewClientWithOptions`, which is `IntegrationHTTPClient` here.
///
/// The document here is a `map[string]any`, so its keys come out in Go's sorted order — `body`, `title`,
/// `urls` — which is the one provider where the order is not the order a struct declares;
/// `AppriseClientTests` pins that order against the reference's own output. The endpoint is the base URL
/// joined with `/notify` through the port's `URLJoinPath`, so a base with a path keeps it: a base
/// `https://example.com/app` answers `https://example.com/app/notify`, which is what `url.JoinPath`
/// gives and what a plain string append would not.
public struct AppriseClient: Sendable {
    /// The path the reference joins onto the base url with `urllib.JoinBaseURLAndPath`.
    public static let apiPath = "/notify"

    private let servicesURL: String
    private let baseURL: String

    /// Creates a client, as `NewClient` does.
    public init(servicesURL: String, baseURL: String) {
        self.servicesURL = servicesURL
        self.baseURL = baseURL
    }

    /// `SendNotification`: the guard, then one request per entry, stopping at the first failure.
    public func send(feed: NotificationFeed, entries: [NotificationEntry],
        using client: IntegrationHTTPClient) async throws {
        guard !baseURL.isEmpty && !servicesURL.isEmpty else {
            throw IntegrationError.failed("apprise: missing base URL or services URL")
        }

        for entry in entries {
            let message = Self.markdownMessage(for: entry)

            let endpoint: String
            do {
                endpoint = try URLJoinPath.join(baseURL: baseURL, path: Self.apiPath)
            } catch {
                throw IntegrationError.failed("apprise: invalid API endpoint: \(error)")
            }

            let request = IntegrationRequest(url: endpoint, method: .POST)
                .withJSONBody(Data(Self.notificationBody(message: message, title: feed.title,
                    servicesURL: servicesURL).utf8))

            let response: FetchResponse
            do {
                response = try await client.send(request)
            } catch {
                throw IntegrationError.failed("apprise: unable to send request: \(error)")
            }

            if response.status >= 400 {
                throw IntegrationError.failed(
                    "apprise: unable to send a notification: url=\(endpoint) status=\(response.status)")
            }
        }
    }

    /// The message the reference builds inline for each entry: the title as a markdown link, then a
    /// blank line. `AppriseClientTests` pins both halves — the link and the two newlines.
    static func markdownMessage(for entry: NotificationEntry) -> String {
        "[" + entry.title + "](" + entry.url + ")\n\n"
    }

    /// `json.Marshal` of the map. Go sorts a map's keys, which is why this provider's order is
    /// alphabetical and not the order the arguments are named in.
    static func notificationBody(message: String, title: String, servicesURL: String) -> String {
        JSONDocument.object([(key: "body", value: .string(message)),
            (key: "title", value: .string(title)),
            (key: "urls", value: .string(servicesURL))]).written()
    }
}
