import Foundation
import Testing
@testable import RivuletCore

/// Socket behavior and eviction order for the fetcher's pool. The earliest expiry wins
/// regardless of recent use. The order among entries with identical expiry is unspecified.
@Suite struct FetcherClientCacheTests {
    /// Answers every name with the loopback address, so one stub can serve several host names.
    private struct LoopbackResolver: AddressResolver {
        func resolve(host: String) async throws -> [NetworkAddress] {
            [.ipv4([127, 0, 0, 1])]
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aClientInFlightIsNotClosedToMakeRoomInTheCache() async throws {
        // The regression: a second fetch could prune the cache while the first was waiting for its
        // body, close the client the first was using, and fail that request with a cancellation.
        // The stub holds the body for a second so that request is still in flight while the eight
        // fillers run; if they took longer than that it would have finished and the test would pass
        // without exercising the bug, which is the margin those eight local round trips have. The
        // wait has no bound of its own, so the test carries a one-minute `timeLimit`: a fetch that
        // never reached the stub fails at the limit instead of hanging the job. The fetch is local
        // with a valid URL, so the head arrives well inside the margin.
        try await FetchTestSupport.withServer(behaviors: [
            "/slow": StubFeedServer.Behavior(body: Data("slow".utf8), bodyDelay: .seconds(1)),
            "/fast": StubFeedServer.Behavior(body: Data("fast".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(
                options: FetchTestSupport.options(),
                resolver: LoopbackResolver()
            ) { fetcher in
                let slow = Task {
                    try await fetcher.fetch(
                        FetchRequest(url: URL(string: "http://slow.example:\(server.port)/slow")!, headers: [:])
                    )
                }

                // The request is on the wire only after the client was taken from the cache, so
                // waiting for the head means the cache is holding that client while the fillers
                // run. Waiting on the server is what keeps the ordering deterministic without a
                // sleep.
                await server.waitForRequest(for: "/slow")

                for index in 0..<Fetcher.maxCachedClients {
                    let url = URL(string: "http://filler\(index).example:\(server.port)/fast")!
                    _ = try await fetcher.fetch(FetchRequest(url: url, headers: [:]))
                }

                let response = try await slow.value
                #expect(response.status == 200)
                #expect(response.body == Data("slow".utf8))
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theCacheStaysAtTheCapAfterACheckoutThatGoesOverIt() async throws {
        // Nine hosts under a cap of eight, which is the security half of the cache: without the
        // trim the number of entries grows with every name a fetch is given, and nothing bounds it.
        // The trim runs at a checkout, so the ninth request is the one that trims, and the count is
        // what the pin reads — a closed client cannot be seen through a fetch, because the response
        // the next request for that host gets is the same whether its entry was closed or kept.
        try await FetchTestSupport.withServer(behaviors: [
            "/fast": StubFeedServer.Behavior(body: Data("fast".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(
                options: FetchTestSupport.options(),
                resolver: LoopbackResolver()
            ) { fetcher in
                for index in 0..<9 {
                    let url = URL(string: "http://host\(index).example:\(server.port)/fast")!
                    _ = try await fetcher.fetch(FetchRequest(url: url, headers: [:]))
                }

                let keys = await fetcher.cachedKeys
                #expect(keys.count == Fetcher.maxCachedClients)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theTrimClosesTheEntryWhoseExpiryComesFirst() async throws {
        // Which entry the trim picks is only readable through the cache itself, for the same reason
        // the count is: nothing a fetch answers changes when a different entry is closed. This is
        // an expiry cache, not an LRU, so the entry closed is the one created first here — each
        // entry is created by its own request, and the `await` in the loop keeps that order.
        try await FetchTestSupport.withServer(behaviors: [
            "/fast": StubFeedServer.Behavior(body: Data("fast".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(
                options: FetchTestSupport.options(),
                resolver: LoopbackResolver()
            ) { fetcher in
                for index in 0..<9 {
                    let url = URL(string: "http://host\(index).example:\(server.port)/fast")!
                    _ = try await fetcher.fetch(FetchRequest(url: url, headers: [:]))
                }

                // The first host is the one whose entry was closed, so the keys left are the eight
                // created after it, read in the form the cache keys them in.
                let kept = (1...8).map { Fetcher.cacheKey(host: "host\($0).example", proxyURL: nil) }.sorted()
                let keys = await fetcher.cachedKeys
                #expect(keys == kept)
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingTheFetchTaskCancelsItsRequestAndTheClientStillServes() async throws {
        let held = Duration.seconds(3)
        try await FetchTestSupport.withServer(behaviors: [
            "/slow": StubFeedServer.Behavior(body: Data("slow".utf8), bodyDelay: held),
            "/fast": StubFeedServer.Behavior(body: Data("fast".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(
                options: FetchTestSupport.options(),
                resolver: LoopbackResolver()
            ) { fetcher in
                let slow = Task {
                    try await fetcher.fetch(
                        FetchRequest(url: URL(string: "http://example:\(server.port)/slow")!, headers: [:])
                    )
                }
                // The request is on the wire once the stub has its head, so the cancellation below
                // reaches a request in flight rather than one that has not started.
                await server.waitForRequest(for: "/slow")

                let started = ContinuousClock.now
                slow.cancel()
                let result = await slow.result
                #expect(ContinuousClock.now - started < .seconds(2),
                    "the request is cancelled rather than read to the end of the hold")
                guard case .failure(let error) = result, case .network(let detail)? = error as? FetchError
                else {
                    Issue.record("a cancelled fetch fails with the network category, got \(result)")
                    return
                }
                #expect(detail.contains("cancelled"), "the client's own cancellation, mapped as a network failure")

                let next = try await fetcher.fetch(
                    FetchRequest(url: URL(string: "http://example:\(server.port)/fast")!, headers: [:]))
                #expect(next.body == Data("fast".utf8), "the cached client still serves the next request")
            }
        }
    }

    @Test func reusedPOSTConnectionCanShutDownAfterTheSecondResponse() async throws {
        // A failed webhook followed by a successful ntfy POST to the same origin.
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": .init(status: 500, body: Data("no".utf8)),
            "/ntfy": .init(body: Data("ok".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let first = try await fetcher.fetch(FetchRequest(
                    url: server.url("/hook"), headers: [:], method: .POST, body: Data("first".utf8)))
                // With two loops the second upload can report an idle connection after
                // shutdown has removed it. Check the invariant without timing the race.
                let loopCounts = await fetcher.cachedClientLoopCounts
                let second = try await fetcher.fetch(FetchRequest(
                    url: server.url("/ntfy"), headers: [:], method: .POST, body: Data("second".utf8)))
                try await fetcher.shutdown()

                #expect(loopCounts == [1])
                #expect(first.status == 500)
                #expect(second.status == 200)
                #expect(second.body == Data("ok".utf8))
                let port = try #require(server.received(for: "/hook").first?.peerPort)
                #expect(server.received(for: "/ntfy").map(\.peerPort) == [port])
            }
        }
    }

    @Test func aSecondShutdownDoesNothingAndTheFetcherWorksAgain() async throws {
        // `shutdown()` takes the entries out of the cache before closing them, so the second call
        // finds nothing to close. Only the observable half is asserted here, and it is the failure
        // mode the change is about: an implementation that left closed entries in the cache would
        // close the same client twice and fail this second call with AsyncHTTPClient's
        // `alreadyShutdown`, and the fetch after it would fail if a closed client were still in the
        // cache. That the entries are taken out before anything is awaited is not asserted — it
        // needs a client-creation seam the plan does not have — so the ordering is documented
        // rather than tested.
        try await FetchTestSupport.withServer(behaviors: [
            "/one": StubFeedServer.Behavior(body: Data("one".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(
                options: FetchTestSupport.options(),
                resolver: LoopbackResolver()
            ) { fetcher in
                let url = URL(string: "http://example:\(server.port)/one")!
                _ = try await fetcher.fetch(FetchRequest(url: url, headers: [:]))

                try await fetcher.shutdown()
                try await fetcher.shutdown()

                let response = try await fetcher.fetch(FetchRequest(url: url, headers: [:]))
                #expect(response.body == Data("one".utf8))
            }
        }
    }
}
