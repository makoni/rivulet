import Foundation
import Testing
@testable import RivuletCore

@Suite(.timeLimit(.minutes(1)))
struct FetcherLifetimeTests {
    private let loopback = NetworkAddress.ipv4([127, 0, 0, 1])

    private func request(_ server: StubFeedServer, _ host: String, _ path: String = "/ok") -> FetchRequest {
        FetchRequest(url: URL(string: "http://\(host):\(server.port)\(path)")!, headers: [:])
    }

    @Test func aHitInAFullCacheReusesTheConnectionAndKeepsEveryEntry() async throws {
        try await FetchTestSupport.withServer(behaviors: ["/ok": .init()]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(),
                resolver: CountingResolver(answer: loopback)) { fetcher in
                for index in 0..<Fetcher.maxCachedClients {
                    _ = try await fetcher.fetch(request(server, "host\(index).example"))
                }
                let before = await fetcher.cachedKeys
                let first = try #require(server.received(for: "/ok").first?.peerPort)
                _ = try await fetcher.fetch(request(server, "host0.example"))
                #expect(server.received(for: "/ok").last?.peerPort == first)
                _ = try await fetcher.fetch(request(server, "host2.example"))
                #expect(await fetcher.cachedKeys == before)
            }
        }
    }

    // A DNS lookup can already be running in libc when its caller goes away.
    // Model that with a continuation which ignores cancellation until released.
    private actor HeldLookup: AddressResolver {
        private let started = AsyncStream<Void>.makeStream()
        private var pending: CheckedContinuation<[NetworkAddress], Never>?

        func resolve(host: String) async throws -> [NetworkAddress] {
            await withCheckedContinuation { continuation in
                pending = continuation
                started.continuation.finish()
                // A bound on a broken implementation that waits for the answer.
                DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                    Task { await self.release() }
                }
            }
        }

        func waitForStart() async {
            for await _ in started.stream {}
        }

        func release() {
            pending?.resume(returning: [.ipv4([127, 0, 0, 1])])
            pending = nil
        }
    }

    @Test(arguments: [true, false])
    func cancellationAndTheDeadlineStopWaitingForDNS(cancel: Bool) async throws {
        let resolver = HeldLookup()
        try await FetchTestSupport.withServer(behaviors: [:]) { server in
            let options = FetchTestSupport.options(timeout: cancel ? .seconds(10) : .seconds(1))
            try await FetchTestSupport.withFetcher(options: options, resolver: resolver) { fetcher in
                let target = request(server, "slow.example")
                let task = Task { try await fetcher.fetch(target) }
                await resolver.waitForStart()
                let start = ContinuousClock.now
                if cancel {
                    task.cancel()
                    await expectCancellation(task)
                } else {
                    // The deadline must fire while the stub still holds the lookup.
                    await #expect(throws: FetchError.timeout) { try await task.value }
                }
                #expect(ContinuousClock.now - start < .seconds(3))
                await resolver.release()
                #expect(await fetcher.cachedKeys.isEmpty)
                #expect(server.received(for: "/ok").isEmpty)
            }
        }
    }

    @Test func cancellingOneBorrowerKeepsTheOtherConnectionAlive() async throws {
        let gate = AsyncStream<Void>.makeStream()
        try await FetchTestSupport.withServer(behaviors: [
            "/one": .init(body: Data([1]), bodyDelay: .seconds(15)),
            "/two": .init(body: Data([2]), bodyGate: gate.stream),
        ]) { server in
            defer { gate.continuation.finish() }
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let one = Task { try await fetcher.fetch(FetchRequest(url: server.url("/one"), headers: [:])) }
                await server.waitForRequest(for: "/one")
                let two = Task { try await fetcher.fetch(FetchRequest(url: server.url("/two"), headers: [:])) }
                await server.waitForRequest(for: "/two")
                one.cancel()
                await expectCancellation(one)
                #expect(await fetcher.idleClientCount == 0)
                gate.continuation.finish()
                let response = try await two.value
                #expect(response.body == Data([2]))
                #expect(await fetcher.idleClientCount == 1)
            }
        }
    }

    @Test func overlappingShutdownCancelsActiveBodiesAndAllowsReuse() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/slow": .init(body: Data("late".utf8), bodyDelay: .seconds(10)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let task = Task { try await fetcher.fetch(FetchRequest(url: server.url("/slow"), headers: [:])) }
                await server.waitForRequest(for: "/slow")
                async let first: Void = fetcher.shutdown()
                async let second: Void = fetcher.shutdown()
                _ = try await (first, second)
                await expectCancellation(task)
                #expect(await fetcher.cachedKeys.isEmpty)
                let next = try await fetcher.fetch(FetchRequest(url: server.url("/ok"), headers: [:]))
                #expect(next.status == 200)
            }
        }
    }

    @Test func aBurstReturnsToTheIdleLimitWithoutAnotherCheckout() async throws {
        try await FetchTestSupport.withServer(behaviors: [:]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(timeout: .seconds(30)),
                resolver: CountingResolver(answer: loopback)) { fetcher in
                var tasks: [Task<FetchResponse, any Error>] = []
                for index in 0..<(Fetcher.maxCachedClients + 3) {
                    let path = "/held-\(index)"
                    server.setBehavior(path, .init(body: Data([1]), bodyDelay: .seconds(20)))
                    let target = request(server, "host\(index).example", path)
                    tasks.append(Task { try await fetcher.fetch(target) })
                    await server.waitForRequest(for: path)
                }
                #expect(await fetcher.cachedKeys.count == tasks.count)
                for task in tasks { task.cancel() }
                for task in tasks { await expectCancellation(task) }
                #expect(await fetcher.cachedKeys.count == Fetcher.maxCachedClients)
            }
        }
    }

    @Test func shutdownDuringRedirectLookupCannotRepopulateTheCache() async throws {
        let resolver = HeldLookup()
        try await FetchTestSupport.withServer(behaviors: ["/ok": .init()]) { server in
            let url = request(server, "redirect.example", "/late").url
            server.setBehavior("/redirect", .init(status: 302, headers: ["Location": url.absoluteString]))
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
                let task = Task { try await fetcher.fetch(FetchRequest(url: server.url("/redirect"), headers: [:])) }
                await resolver.waitForStart()
                try await fetcher.shutdown()
                await resolver.release()
                await expectCancellation(task)
                #expect(await fetcher.cachedKeys.isEmpty)
                #expect(server.received(for: "/late").isEmpty)
                let next = try await fetcher.fetch(FetchRequest(url: server.url("/ok"), headers: [:]))
                #expect(next.status == 200)
            }
        }
    }

    @Test func anAlreadyCancelledFetchDoesNotResolveOrOpenAClient() async throws {
        let resolver = CountingResolver(answer: loopback)
        try await FetchTestSupport.withServer(behaviors: [:]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
                let target = request(server, "cancelled.example")
                let task = Task {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return try await fetcher.fetch(target)
                }
                await expectCancellation(task)
                #expect(await resolver.calls == 0)
                #expect(await fetcher.cachedKeys.isEmpty)
            }
        }
    }

    private func expectCancellation(_ task: Task<FetchResponse, any Error>) async {
        guard case .failure(let error) = await task.result,
            case .network(let reason)? = error as? FetchError, reason.contains("cancelled")
        else {
            Issue.record("Expected a cancelled HTTP request")
            return
        }
    }
}
