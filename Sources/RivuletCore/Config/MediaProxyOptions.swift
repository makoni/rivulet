// Ported from Miniflux internal/config/options.go and parser.go (MEDIA_PROXY_* options)
// (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// The values the media proxy reads: which links it rewrites, where it points them, the key that
/// signs them and how long the proxy waits for the origin.
public struct MediaProxyOptions: Sendable, Equatable {
    /// `MEDIA_PROXY_MODE`: which media links are rewritten.
    public enum Mode: String, Sendable, CaseIterable {
        /// Nothing is rewritten.
        case none
        /// Only `http` links are rewritten, so a page served over https loads no insecure media.
        case httpOnly = "http-only"
        /// Every `http` and `https` link is rewritten.
        case all
    }

    /// The resource types `MEDIA_PROXY_RESOURCE_TYPES` accepts.
    public static let resourceTypeChoices = ["image", "video", "audio"]

    /// Which media links are rewritten (`MEDIA_PROXY_MODE`, default `http-only`).
    public let mode: Mode

    /// The proxy the links point to instead of this server's own `/proxy/` route
    /// (`MEDIA_PROXY_CUSTOM_URL`), or `nil` for the built-in route.
    public let customURL: String?

    /// The media kinds that are rewritten (`MEDIA_PROXY_RESOURCE_TYPES`, default `image`): the
    /// listed values in their order, each once.
    public let resourceTypes: [String]

    /// The HMAC key the built-in route's links are signed with (`MEDIA_PROXY_PRIVATE_KEY`); 16
    /// random bytes when the variable is unset, so links do not survive a restart.
    public let privateKey: [UInt8]

    /// How long the built-in route waits for the origin (`MEDIA_PROXY_HTTP_CLIENT_TIMEOUT`,
    /// default 120 seconds).
    public let httpClientTimeout: Duration

    /// Creates the options.
    public init(mode: Mode, customURL: String?, resourceTypes: [String], privateKey: [UInt8],
        httpClientTimeout: Duration) {
        self.mode = mode
        self.customURL = customURL
        self.resourceTypes = resourceTypes
        self.privateKey = privateKey
        self.httpClientTimeout = httpClientTimeout
    }

    /// Miniflux's defaults, with a key drawn once per process.
    public static let defaults = MediaProxyOptions(mode: .httpOnly, customURL: nil,
        resourceTypes: ["image"], privateKey: randomKey(), httpClientTimeout: .seconds(120))

    /// The 16 random bytes the reference draws when no key is configured.
    static func randomKey() -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    }

    /// `parseStringListValue`: the comma-separated items, trimmed, without the empty ones and
    /// without repeats, in the order they are first read.
    static func parseList(_ value: String) -> [String] {
        var items: [String] = []
        for item in value.split(separator: ",", omittingEmptySubsequences: false) {
            let trimmed = item.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty && !items.contains(trimmed) {
                items.append(trimmed)
            }
        }
        return items
    }
}
