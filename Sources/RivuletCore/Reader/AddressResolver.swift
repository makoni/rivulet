import NIOCore

/// Resolves a host to addresses.
///
/// The seam exists so the address policy can be tested without a network: production uses the
/// system resolver, tests inject one. The fetcher resolves a named host through this seam — a URL
/// that already carries an address is classified from it without a lookup — and pins the client it
/// builds to the address it validated, so the connection cannot be redirected by a later lookup. A
/// proxied hop is not resolved here: the proxy resolves the target.
public protocol AddressResolver: Sendable {
    /// Returns the addresses `host` resolves to, in the order the resolver answers.
    ///
    /// - Throws: ``FetchError/hostnameResolution(_:)`` when the name does not resolve.
    func resolve(host: String) async throws -> [NetworkAddress]
}

extension AddressResolver {
    /// The system lookup can already be inside getaddrinfo when its caller stops waiting.
    /// Only the first answer or timeout reaches the fetcher. Late results cannot open a pool.
    func resolve(host: String, before deadline: NIODeadline) async throws -> [NetworkAddress] {
        let (answers, continuation) = AsyncThrowingStream<[NetworkAddress], any Error>.makeStream()
        let lookup = Task {
            do {
                try Task.checkCancellation()
                continuation.yield(try await resolve(host: host))
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        let timer = Task {
            let remaining = deadline - NIODeadline.now()
            if remaining.nanoseconds > 0 {
                try await Task.sleep(for: .nanoseconds(remaining.nanoseconds))
            }
            continuation.finish(throwing: FetchError.timeout)
        }
        defer {
            lookup.cancel()
            timer.cancel()
            continuation.finish()
        }
        var iterator = answers.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        return result
    }
}
