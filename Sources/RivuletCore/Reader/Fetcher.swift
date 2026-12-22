import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1

/// Fetches feed documents.
///
/// Ported from Miniflux `internal/reader/fetcher` (Apache-2.0); adapted for Swift, with the
/// differences recorded in `docs/reference-notes.md`: the body cap goes through the response
/// accumulator, which counts the same bytes the reference's `MaxBytesReader` counts; the
/// private-network check runs on the address the fetcher gets for a direct hop: the seam's answers
/// for a name, or the URL's own address when it is already one, and the client is pinned with
/// `dnsOverride` to an address validated when it was built, so a later lookup cannot steer the
/// connection — the guarantee the reference's dialer `Control` callback gives it, by another
/// mechanism; and redirects are followed hop by hop so the check runs on every direct hop, as the
/// reference's dialer does — which also skips it for the dial to an explicitly configured proxy.
public actor Fetcher {
    /// An expired pool is retired after its last borrower returns.
    static let clientTTL: Duration = .seconds(60)

    /// Busy clients are never evicted. The idle limit applies as soon as a request finishes.
    static let maxCachedClients = 8

    /// The clock the TTL is measured on. A monotonic clock, so a step in the wall clock — an NTP
    /// adjustment — cannot make a client live for years or expire at once.
    private let cacheTime: @Sendable () -> ContinuousClock.Instant

    private let options: FetcherOptions
    private let resolver: any AddressResolver
    private var cache = FetcherClientCache()
    private var requests: [Int: Task<FetchResponse, any Error>] = [:]
    private var nextRequestID = 0
    private var stopping: Task<Void, any Error>?
    private var closed = false

    /// Creates a fetcher.
    ///
    /// - Parameters:
    ///   - options: Timeouts, size cap, redirect limit and the flags the request is built from.
    ///   - resolver: The address resolver seam; the system resolver applies when it is omitted.
    public init(options: FetcherOptions, resolver: any AddressResolver = SystemAddressResolver()) {
        self.init(options: options, resolver: resolver, cacheTime: { ContinuousClock.now })
    }

    init(options: FetcherOptions, resolver: any AddressResolver,
        cacheTime: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.cacheTime = cacheTime
        self.options = options
        self.resolver = resolver
    }

    /// Fetches one document and returns the response as the reference handler would see it.
    ///
    /// A conditional hit comes back as a response with status 304 and no body. A transport or limit
    /// failure throws ``FetchError`` — the reference's wording where the reference writes one, the
    /// client's wording for a failure the mapping does not classify; an HTTP status does not throw,
    /// it is a response whose ``FetchResponse/error()`` reports the failure, so the status stays
    /// visible.
    ///
    /// Redirects are followed hop by hop instead of by the client, because the address policy has
    /// to run on every direct hop: upstream checks the address on each direct dial, and a client
    /// that follows redirects resolves the next host itself, outside the policy. A request built
    /// without redirects is answered by the first response it got — the address check, the deadline
    /// and the body cap are the same for it, because it goes through the same `send`.
    public func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        try await fetch(request, sameOriginRedirectsOnly: false)
    }

    func fetch(_ request: FetchRequest, sameOriginRedirectsOnly: Bool) async throws -> FetchResponse {
        try checkRunning()
        let deadline = NIODeadline.now() + Self.amount(for: options.timeout)
        let id = nextRequestID
        nextRequestID += 1
        let requestTask = Task {
            try await followRedirects(request, deadline: deadline, sameOriginRedirectsOnly: sameOriginRedirectsOnly)
        }
        requests[id] = requestTask
        defer { requests.removeValue(forKey: id) }
        return try await withTaskCancellationHandler {
            try await requestTask.value
        } onCancel: {
            requestTask.cancel()
        }
    }

    private func checkRunning() throws {
        if closed || stopping != nil || Task.isCancelled {
            throw mapError(HTTPClientError.cancelled)
        }
    }

    private func followRedirects(_ request: FetchRequest, deadline: NIODeadline,
        sameOriginRedirectsOnly: Bool) async throws -> FetchResponse {
        var hop = request
        var followed = 0
        // Go's headers copier reads the initial request's headers on every hop and makes the strip
        // decision against the initial URL, so the original host is what the rule compares; once the
        // decision is made it stands for the rest of the chain, so it is remembered here.
        let originalHost = request.url.host?.lowercased()
        var sensitiveHeadersDropped = false
        while true {
            let response = try await send(hop, deadline: deadline)

            // A request built with `withoutRedirects()` answers the response it got, which is what the
            // well-known discovery probes read: they decide from the response itself rather than from
            // the target a hop would have landed on.
            guard request.followsRedirects else { return response }

            // Upstream follows 301, 302, 303, 307 and 308, and it counts requests, so it refuses
            // the hop that would make the count reach the limit; here the limit is the hops
            // followed. A redirect status with no usable `Location` is the response, as Go's `do`
            // returns it.
            guard response.isRedirect, let location = response.header("Location"), !location.isEmpty else {
                return response
            }
            guard followed < options.maxRedirects else {
                throw FetchError.redirectLimit(options.maxRedirects)
            }
            guard let target = URL(string: location, relativeTo: hop.url) else {
                throw FetchError.redirectTargetUnparseable(location)
            }

            if sameOriginRedirectsOnly && !Self.sameOrigin(request.url, target.absoluteURL) {
                throw FetchError.network("notification redirect changed origin")
            }
            followed += 1

            // The next hop is built as Go's `Client.do` builds it: `redirectBehavior` decides the
            // method and the body, and the copier keeps the headers except the sensitive ones once
            // a hop leaves the original host or its subdomains, and the body ones once the body goes. Go also sets `Referer` on a
            // redirect; this port does not, recorded in `docs/parity.md`.
            let nextHost = target.absoluteURL.host?.lowercased()
            if !sensitiveHeadersDropped
                && !Self.shouldCopySensitiveHeaders(originalHost: originalHost, nextHost: nextHost) {
                sensitiveHeadersDropped = true
            }

            let nextMethodAndBody = Self.redirectBehavior(status: response.status, method: hop.method)
            // Go strips the body headers on the hop that drops the body; the body never comes back
            // once dropped, so the headers stripped here stay stripped for the rest of the chain.
            let stripsBodyHeaders = !nextMethodAndBody.keepsBody
            hop = FetchRequest(
                url: target.absoluteURL,
                headers: hop.headers.filter { name, _ in
                    !(sensitiveHeadersDropped && Self.isSensitiveHeader(name))
                        && !(stripsBodyHeaders && Self.isBodyHeader(name))
                },
                proxyURL: request.proxyURL,
                followsRedirects: request.followsRedirects,
                method: nextMethodAndBody.method,
                body: nextMethodAndBody.keepsBody ? hop.body : nil
            )
        }
    }

    /// Sends one hop: its address is checked — the seam's answers for a name, or the URL's own
    /// address when it is already one — and the request goes out on the client for this host and
    /// proxy decision, one built from a validated address or a cached one that keeps the address it
    /// was built with, under the deadline the whole fetch shares. A proxied hop is answered by the
    /// proxy, which resolves the target itself, so nothing is checked or pinned for it.
    private func send(_ request: FetchRequest, deadline: NIODeadline) async throws -> FetchResponse {
        try checkRunning()
        guard NIODeadline.now() < deadline else { throw FetchError.timeout }
        guard let scheme = request.url.scheme, let host = request.url.host, !host.isEmpty,
            (1...65535).contains(request.url.port ?? 80) else {
            // A provider URL can carry credentials in its path or query.
            throw FetchError.network("invalid HTTP host or port")
        }

        guard ["http", "https"].contains(scheme.lowercased()) else {
            throw mapError(HTTPClientError.unsupportedScheme(scheme))
        }
        let proxy = try request.proxyURL.map(Self.proxyTarget)

        // A proxied hop is answered by the proxy, which resolves the target itself, so there is
        // nothing to pin: upstream treats an explicitly configured proxy as a trusted hop and keeps
        // the private-network check for direct connections.
        let pinned: NetworkAddress?
        do {
            pinned = request.proxyURL == nil ? try await resolveAndPin(host: host, deadline: deadline) : nil
        } catch is CancellationError {
            throw mapError(HTTPClientError.cancelled)
        }
        try checkRunning()
        guard NIODeadline.now() < deadline else { throw FetchError.timeout }
        let key = Self.cacheKey(host: host, proxyURL: request.proxyURL)
        let entry = cache.checkout(key: key, now: cacheTime()) {
            makeClient(host: host, pinned: pinned, proxy: proxy)
        }
        let response: FetchResponse
        do {
            response = try await execute(request, on: entry.client, deadline: deadline)
        } catch {
            // Preserve the request failure even if retiring an idle client also fails.
            try? await closeClients(cache.release(entry, now: cacheTime()))
            throw error
        }
        try await closeClients(cache.release(entry, now: cacheTime()))
        return response
    }

    private func execute(_ request: FetchRequest, on client: HTTPClient,
        deadline: NIODeadline) async throws -> FetchResponse {
        // Everything the client can fail with is mapped here, including what fails before a
        // connection: turning the URL into a client request refuses a scheme it will not serve.
        let response: HTTPClient.Response
        do {
            var ahcRequest = try HTTPClient.Request(url: request.url, method: request.method)
            // AsyncHTTPClient writes Content-Length from the body it is given, which is what Go's
            // `http.NewRequest` does for the reader body the reference builds on.
            if let body = request.body {
                ahcRequest.body = .bytes(body)
            }
            for (name, value) in request.headers {
                ahcRequest.headers.add(name: name, value: value)
            }
            let task = client.execute(
                request: ahcRequest,
                delegate: ResponseAccumulator(request: ahcRequest, maxBodySize: options.maxBodySize),
                deadline: deadline
            )
            // NIO's `get()` ignores the cancellation of the calling task, so the handler cancels the
            // request itself: the client closes the connection and the future fails with
            // `HTTPClientError.cancelled`, so the cache entry is released only once the request has
            // ended. That is what lets `IntegrationSends.shutdown()` cut a send in flight short.
            response = try await withTaskCancellationHandler {
                try await task.futureResult.get()
            } onCancel: {
                task.cancel()
            }
        } catch {
            throw mapError(error)
        }

        // A name that appears twice keeps the first value, as the reference's `Header.Get` answers,
        // and a name is one name whatever case the wire gave it, as Go canonicalizes the key before
        // storing it. The value is stored in the spelling the client delivered.
        var headers: [String: String] = [:]
        var seen: Set<String> = []
        for (name, value) in response.headers {
            guard !seen.contains(name.lowercased()) else {
                continue
            }
            seen.insert(name.lowercased())
            headers[name] = value
        }

        return FetchResponse(
            status: Int(response.status.code),
            headers: headers,
            body: bytes(from: response.body),
            effectiveURL: request.url
        )
    }

    /// Cancels active requests, waits for their clients to be returned and closes the pool.
    /// Overlapping calls wait for the same shutdown. New requests can start again once it finishes.
    public func shutdown() async throws {
        try await shutdownPooledClients()
    }

    /// Application teardown is final. Late route handlers must not reopen a closed pool.
    package func close() async throws {
        closed = true
        try await shutdownPooledClients()
    }

    private func shutdownPooledClients() async throws {
        if let stopping { return try await stopping.value }
        let running = Array(requests.values)
        for request in running { request.cancel() }
        let stop = Task {
            defer { stopping = nil }
            for request in running { _ = await request.result }
            try await closeClients(cache.drain())
        }
        stopping = stop
        try await stop.value
    }

    private func closeClients(_ clients: [HTTPClient]) async throws {
        var failure: (any Error)?
        for client in clients {
            do {
                try await client.shutdown()
            } catch {
                failure = failure ?? error
            }
        }
        if let failure { throw failure }
    }

    /// Resolves `host`, or classifies it when it is already an address, refuses any non-public
    /// answer, and returns the address a new client is pinned to. The client connects to that
    /// address through `dnsOverride`, so a lookup that answers differently later cannot change the
    /// target — the DNS-rebinding case upstream guards with its dialer. A cached client keeps the
    /// address it was built with; the answers found here are what the policy checks on this hop
    /// either way.
    ///
    /// `host` here is what `URL.host` gives, which is the address without its brackets for an IPv6
    /// URL, and that is also the key AsyncHTTPClient looks up in `dnsOverride`, so the pin and the
    /// key agree.
    func resolveAndPin(host: String, deadline: NIODeadline = .distantFuture) async throws -> NetworkAddress {
        let policy = NetworkAddressPolicy(allowPrivateNetworks: options.allowPrivateNetworks)

        // An address host is classified directly: there is nothing to look up.
        if let address = NetworkAddress.parse(host) {
            guard policy.allows(address) else {
                throw FetchError.privateNetworkHost(host)
            }
            return address
        }

        let answers = try await resolver.resolve(host: host, before: deadline)
        guard !answers.isEmpty else {
            throw FetchError.hostnameResolution(host)
        }
        // Rivulet is stricter than upstream here, and the difference is recorded in
        // `docs/reference-notes.md`: upstream checks the address it dials one attempt at a time, so
        // a private answer later in the list is never reached when a public answer connects first.
        // Rivulet refuses the request when any answer is non-public.
        for answer in answers where !policy.allows(answer) {
            throw FetchError.privateNetworkHost(host)
        }
        return answers[0]
    }

    // MARK: - Client

    private func makeClient(host: String, pinned: NetworkAddress?,
        proxy: HTTPClient.Configuration.Proxy?) -> HTTPClient {
        var configuration = HTTPClient.Configuration()
        if let pinned {
            configuration.dnsOverride = [host: pinned.text]
        }
        // Redirects are left to `fetch`, which validates the address for every direct hop. Cycles
        // are allowed up to the limit, as upstream does: its CheckRedirect counts requests rather
        // than refusing a repeated URL.
        configuration.redirectConfiguration = .disallow
        // No limit on how far a stream may expand: the reference has none, and the body cap is the
        // only limit, counted on the bytes the decoder produced. `.none` is safe here because the
        // accumulator applies that cap to the parts the decompression handler passes on, so a stream
        // that inflates past the cap is refused by the cap rather than by a ratio guard.
        configuration.decompression = options.decompression ? .enabled(limit: .none) : .disabled
        // Only the connect timeout is a separate limit: the request deadline is the one the whole
        // fetch shares, passed to `execute` per hop, the way the reference's client timeout covers
        // the whole call including redirects.
        configuration.timeout = .init(connect: Self.amount(for: FetcherOptions.defaultConnectTimeout))
        configuration.proxy = proxy

        // AsyncHTTPClient 1.37.1 can release a reused HTTP/1 connection after shutdown
        // if the upload delegate runs on another loop (#173). Give each pool one shared
        // loop so the final write and idle notification stay on the channel's loop.
        return HTTPClient(eventLoopGroup: HTTPClient.defaultEventLoopGroup.next(),
            configuration: configuration)
    }

    /// Clients are keyed by host and proxy, so a proxied request never reuses a direct client and
    /// the pin stored in a client's configuration is never applied to another host. Internal so the
    /// key itself can be tested — the guarantee is a property of the key, not of a connection.
    static func cacheKey(host: String, proxyURL: URL?) -> String {
        "\(host)|\(proxyURL?.absoluteString ?? "direct")"
    }

    // Observe pool state in tests without exposing the clients themselves.
    var idleClientCount: Int { cache.idleCount }
    var cachedKeys: [String] { cache.keys }
    var cachedClientLoopCounts: [Int] { cache.loopCounts }

    /// AsyncHTTPClient negotiates TLS with the destination after CONNECT. It cannot
    /// negotiate TLS with the proxy itself, so never downgrade an HTTPS proxy to HTTP.
    static func proxyTarget(from url: URL) throws -> HTTPClient.Configuration.Proxy {
        guard let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
            (1...65535).contains(url.port ?? 80) else {
            throw FetchError.invalidProxyURL(url.absoluteString)
        }
        switch url.scheme?.lowercased() {
        case "socks5", "socks5h":
            return .socksServer(host: host, port: url.port ?? 1080)
        case "http", nil:
            return .server(host: host, port: url.port ?? 80)
        default:
            throw FetchError.invalidProxyURL(url.absoluteString)
        }
    }

    // MARK: - Errors and bytes

    /// Maps a client failure to the fetcher's error, using the categories the reference reports.
    ///
    /// The redirect limit is not part of this mapping: the client is configured not to follow
    /// redirects, so the limit is reported by the hop loop in `fetch`. Everything the client can
    /// fail with is mapped here, including what fails before a connection.
    ///
    /// A client error with no category here is reported as a network failure: Rivulet's own phrase
    /// with the client's wording after it. The reference puts the same failure in its network
    /// category as well — `isNetworkError` is true for `*url.Error`, which is what `net/http`'s
    /// `Client.do` wraps every failure in — so only the wording differs on that path: Go prints its
    /// `url.Error` wrapper.
    ///
    /// Three of the reference's categories are effectively unreachable, though not for one reason.
    /// `error.network_timeout` and `error.http_empty_response` sit behind `isNetworkError`, so what
    /// Rivulet reports as a timeout or as a connection closed by the peer is a network failure
    /// upstream; and `error.http_client_error` needs an error that is not a `*url.Error`, which the
    /// fetch path does not produce. Rivulet therefore reports a deadline itself instead of calling
    /// it a network failure.
    ///
    /// A body the decoder cannot finish is one of the errors this mapping reports as a network
    /// failure, and that is a divergence: the reference reports it as `error.http_body_read`, because
    /// its decompression reader sits inside the body read, while here the decoder is part of the
    /// client's pipeline, so the failure arrives through the client path. Same failure, another
    /// category; recorded in `docs/reference-notes.md` and pinned as the category the size cap does
    /// not own.
    private func mapError(_ error: any Error) -> FetchError {
        if let clientError = error as? HTTPClientError {
            switch clientError {
            case HTTPClientError.deadlineExceeded,
                HTTPClientError.readTimeout,
                HTTPClientError.connectTimeout:
                return .timeout
            case HTTPClientError.remoteConnectionClosed:
                return .network("connection closed by the peer")
            default:
                return .network(String(describing: error))
            }
        }
        if error is ResponseAccumulator.ResponseTooBigError {
            return .bodyTooLarge(options.maxBodySize)
        }
        return .network(String(describing: error))
    }

    private func bytes(from buffer: ByteBuffer?) -> Data {
        guard let buffer else {
            return Data()
        }
        return Data(buffer.readableBytesView)
    }

    /// A `TimeAmount` from a Duration. `components.seconds` alone would drop a sub-second duration,
    /// which the timeout tests depend on. The value is clamped at both ends because `attoseconds`
    /// is Int128 and the conversion to Int64 traps outside it — a public ``FetcherOptions`` takes
    /// any `Duration`, and an environment value can be that large. Half of `Int64.max` either way
    /// leaves room for `NIODeadline.now()` to add the amount without overflowing. A
    /// clamped-negative amount is a deadline already in the past — NIO clamps the deadline it
    /// computes to the start of its uptime — so the fetch times out at once instead of trapping.
    /// Internal so the guard can be tested.
    static func amount(for duration: Duration) -> TimeAmount {
        let nanoseconds = duration.attoseconds / 1_000_000_000
        let cap = Int128(Int64.max / 2)
        return TimeAmount.nanoseconds(Int64(min(max(nanoseconds, -cap), cap)))
    }
}
