import Foundation

/// A fetch request ready to send: the URL, the headers the fetcher will use, and the proxy to send
/// it through when the feed asks for one.
public struct FetchRequest: Sendable, Equatable {
    /// Request target.
    public let url: URL

    /// Headers sent with the request.
    public let headers: [String: String]

    /// Proxy to send this request through, resolved by the builder; nil means a direct request.
    public let proxyURL: URL?

    /// Whether the fetcher follows the redirects this request answers. The discovery probes send a
    /// request with it false, so a known path that redirects is answered as the redirect it is.
    public let followsRedirects: Bool

    /// Creates a request.
    public init(url: URL, headers: [String: String], proxyURL: URL? = nil,
        followsRedirects: Bool = true) {
        self.url = url
        self.headers = headers
        self.proxyURL = proxyURL
        self.followsRedirects = followsRedirects
    }

    /// A copy of this request that does not follow redirects.
    ///
    /// Ported from Miniflux `internal/reader/fetcher/request_builder.go`
    /// (`RequestBuilder.WithoutRedirects`, Apache-2.0); adapted for Swift. The reference builds each
    /// well-known discovery probe on a clone of the builder, so the flag is carried by the copy rather
    /// than by the shared builder; this is the same shape — the request the copy answers with is a
    /// new value, and the request it was given is unchanged.
    public func withoutRedirects() -> FetchRequest {
        FetchRequest(url: url, headers: headers, proxyURL: proxyURL, followsRedirects: false)
    }
}
