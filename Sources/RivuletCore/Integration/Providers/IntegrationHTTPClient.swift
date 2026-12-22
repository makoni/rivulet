// Ported from Miniflux internal/http/client/client.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import NIOHTTP1

/// One request a provider sends: the Swift shape of `NewRequestBuilder(endpoint)` with
/// `WithMethod`, `WithHeader` and `WithJSONBody` (`internal/http/client/client.go`).
///
/// The reference is a builder that accumulates into an error and sends at `Do`; here the request is a
/// value the provider copies, so each `with...` answers a new value rather than mutating the builder,
/// which is the same shape as `FetchRequest`'s `withoutRedirects`.
public struct IntegrationRequest: Sendable, Equatable {
    /// Endpoint the request is sent to, as `NewRequestBuilder` holds it.
    public var url: String

    /// Method the request is sent with; `WithMethod` defaults to GET.
    public var method: HTTPMethod

    /// Headers the request carries. `WithHeader` sets one name, so a name the caller sets twice is
    /// the last value it was given, as `Header.Set` answers.
    public var headers: [String: String]

    /// Request body, nil when there is none.
    public var body: Data?

    /// Creates a request.
    public init(url: String, method: HTTPMethod = .GET, headers: [String: String] = [:], body: Data? = nil) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }

    /// `WithJSONBody`: the body, and `Content-Type: application/json`.
    ///
    /// Ported from Miniflux `internal/http/client/client.go` (`WithJSONBody`, Apache-2.0); adapted
    /// for Swift. The reference marshals its payload with this as `WithJSON`, and a provider that
    /// needs the encoded bytes for another purpose — the webhook signature in the reference — passes
    /// them here, so the body is what the caller was given and only the content type is added.
    public func withJSONBody(_ body: Data) -> IntegrationRequest {
        var copy = self
        copy.body = body
        copy.headers["Content-Type"] = "application/json"
        return copy
    }
}

/// `requestBuilder.Do`: one provider request through a fetcher of its own, with the reference's
/// 10-second timeout, `User-Agent: Rivulet/<version>` (the reference writes `Miniflux/<version>`),
/// and the private-network guard `INTEGRATION_ALLOW_PRIVATE_NETWORKS` controls.
///
/// Ported from Miniflux `internal/http/client/client.go` (`Do`, Apache-2.0); adapted for
/// Swift/SQLite. The reference dials through its own transport, so the address rule is the client's
/// rather than the fetcher's, and the differences that follow from that are recorded in
/// `docs/parity.md`: the reference picks the first public answer out of a lookup and dials it, while
/// this port refuses the request when any answer is non-public; the reference has no body cap, here
/// the fetcher's applies; and the reference sends no `Accept`, so this client adds none. The
/// private-network rule is the same one the fetcher applies, read from its own variable rather than
/// from `FETCHER_ALLOW_PRIVATE_NETWORKS`, because the reference keeps the two separate.
public actor IntegrationHTTPClient {
    /// `defaultRequestTimeout` in the reference.
    public static let timeout: Duration = .seconds(10)

    /// The user agent `Do` sets, in the reference's `Name/version` shape with Rivulet's own name.
    public static var userAgent: String { "Rivulet/\(RivuletCore.version)" }

    private let allowPrivateNetworks: Bool
    private let fetcher: Fetcher

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - allowPrivateNetworks: The value `INTEGRATION_ALLOW_PRIVATE_NETWORKS` carries; a private or
    ///     loopback target is refused when it is false.
    ///   - resolver: The address resolver seam, the same one the fetcher uses.
    public init(allowPrivateNetworks: Bool, resolver: any AddressResolver = SystemAddressResolver()) {
        self.allowPrivateNetworks = allowPrivateNetworks
        self.fetcher = Fetcher(options: FetcherOptions(
            timeout: Self.timeout,
            userAgent: Self.userAgent,
            // `send` builds the headers itself, so the agent and accept options are not read on this
            // path; the reference sends no `Accept` here, and `send` adds none.
            acceptHeader: "",
            maxBodySize: FetcherOptions.defaultMaxBodySize,
            maxRedirects: 10,
            decompression: true,
            ignoreHTTPCache: true,
            proxyURL: nil,
            allowPrivateNetworks: allowPrivateNetworks
        ), resolver: resolver)
    }

    /// Sends one request and returns the response as the fetcher reports it.
    ///
    /// Ported from Miniflux `internal/http/client/client.go` (`Do`, Apache-2.0); adapted for
    /// Swift/SQLite. The URL is checked before anything is sent, the way `http.NewRequest` answers an
    /// endpoint it cannot read, and `User-Agent` is set last so it wins over a header the caller
    /// gave, as `req.Header.Set` does. Redirects must stay on the configured origin.
    ///
    /// - Throws: ``FetchError/invalidURL(_:)`` for an endpoint that cannot be read, the fetcher's
    ///   ``FetchError/privateNetworkHost(_:)`` when the target is private and the flag is off, and the
    ///   fetcher's other failures. An HTTP status is a response, not a thrown error, as elsewhere in
    ///   the fetch path.
    public func send(_ request: IntegrationRequest) async throws -> FetchResponse {
        guard let url = URL(string: request.url) else {
            throw FetchError.invalidURL(request.url)
        }

        // `Do` adds the builder's headers and then sets `User-Agent`, so the agent is the last word
        // on that name whatever case the caller spelled it in, as Go canonicalizes a name before
        // `Header.Set`; the other names are what the caller set.
        var headers = request.headers.filter { $0.key.lowercased() != "user-agent" }
        headers["User-Agent"] = Self.userAgent

        return try await fetcher.fetch(FetchRequest(
            url: url,
            headers: headers,
            method: request.method,
            body: request.body
        ), sameOriginRedirectsOnly: true)
    }

    /// Cancels pending sends and closes the cached HTTP clients. Later sends may start again.
    public func shutdown() async throws {
        try await fetcher.shutdown()
    }

    /// Prevents new sends during application teardown.
    package func close() async throws {
        try await fetcher.close()
    }
}
