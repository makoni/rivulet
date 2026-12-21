import AsyncHTTPClient
import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import RivuletCore

@Suite(.timeLimit(.minutes(1)))
struct FetcherRecoveryTests {
    @Test func twoBorrowersOfAReplacementRetireTheExpiredIdleClientExactlyOnce() async throws {
        var cache = FetcherClientCache()
        let start = ContinuousClock.now
        let original = HTTPClient()
        let replacement = HTTPClient()
        let first = cache.checkout(key: "site", now: start) { original }
        #expect(cache.release(first, now: start).isEmpty)

        let later = start + Fetcher.clientTTL
        let one = cache.checkout(key: "site", now: later) { replacement }
        let two = cache.checkout(key: "site", now: later) { replacement }
        #expect(one === two)
        let retired = cache.release(one, now: later) + cache.release(two, now: later)
        #expect(retired.count == 1)
        #expect(retired.first === original)
        let remaining = cache.drain()
        #expect(remaining.count == 1)
        #expect(remaining.first === replacement)
        try await original.shutdown()
        try await replacement.shutdown()
    }

    @Test func expiryWhileBusyKeepsTheOldRequestAndTheReplacementIndependent() async throws {
        let now = NIOLockedValueBox(ContinuousClock.now)
        let gate = AsyncStream<Void>.makeStream()
        try await FetchTestSupport.withServer(behaviors: [
            "/held": .init(body: Data([1]), bodyGate: gate.stream),
        ]) { server in
            defer { gate.continuation.finish() }
            let fetcher = Fetcher(options: FetchTestSupport.options(timeout: .seconds(30)),
                resolver: SystemAddressResolver(), cacheTime: { now.withLockedValue { $0 } })
            do {
                let held = Task { try await fetcher.fetch(FetchRequest(url: server.url("/held"), headers: [:])) }
                await server.waitForRequest(for: "/held")
                now.withLockedValue { $0 += Fetcher.clientTTL }
                let next = FetchRequest(url: server.url("/next"), headers: [:])
                _ = try await fetcher.fetch(next)
                #expect(await fetcher.idleClientCount == 1)
                gate.continuation.finish()
                let original = try await held.value
                #expect(original.body == Data([1]))
                #expect(await fetcher.cachedKeys.count == 1)
                _ = try await fetcher.fetch(next)
                let ports = server.received(for: "/next").compactMap(\.peerPort)
                #expect(ports.count == 2)
                #expect(Set(ports).count == 1)
                now.withLockedValue { $0 += Fetcher.clientTTL }
                _ = try await fetcher.fetch(next)
                #expect(server.received(for: "/next").last?.peerPort != ports.first)
            } catch {
                try? await fetcher.shutdown()
                throw error
            }
            try await fetcher.shutdown()
        }
    }

    @Test func transportFailuresReleaseTheClientAndTheNextRequestSucceeds() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/reset": .init(resetConnection: true),
            "/partial": .init(body: Data("partial".utf8), truncateBody: true),
            "/ok": .init(body: Data("ok".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                for path in ["/partial", "/reset"] {
                    do {
                        _ = try await fetcher.fetch(FetchRequest(url: server.url(path), headers: [:]))
                        Issue.record("The incomplete response was accepted")
                    } catch let error as FetchError {
                        guard case .network = error else {
                            Issue.record("Unexpected transport error: \(error)")
                            continue
                        }
                    }
                    #expect(await fetcher.idleClientCount == 1)
                    let next = try await fetcher.fetch(FetchRequest(url: server.url("/ok"), headers: [:]))
                    #expect(next.body == Data("ok".utf8))
                    #expect(await fetcher.idleClientCount == 1)
                }
            }
        }
    }
}
