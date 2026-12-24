import Foundation
import Testing

/// Read complete webhook requests. A stalled upload must fail at the deadline even if it
/// has already sent enough bytes to satisfy a substring assertion.
func receivedBodies(from server: StubFeedServer, path: String, expecting: Int,
    window: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation) async -> [String] {
    let complete = await withTaskGroup(of: Bool.self) { group in
        group.addTask { await server.waitForBodies(for: path, count: expecting) }
        group.addTask {
            try? await Task.sleep(for: window)
            return false
        }
        defer { group.cancelAll() }
        return await group.next() == true
    }
    let requests = server.received(for: path)
    #expect(complete, "Expected \(expecting) complete uploads to \(path), saw \(requests.count) heads",
        sourceLocation: sourceLocation)
    #expect(requests.count == expecting, sourceLocation: sourceLocation)
    #expect(requests.allSatisfy { !$0.body.isEmpty }, sourceLocation: sourceLocation)
    return requests.map { String(decoding: $0.body, as: UTF8.self) }
}

/// Absence and duplicate checks need the whole observation window.
func arrivalCount(from server: StubFeedServer, path: String,
    window: Duration = .milliseconds(400)) async -> Int {
    try? await Task.sleep(for: window)
    return server.received(for: path).count
}

/// Withhold the entire webhook reply until the caller has returned or shutdown has
/// cancelled the send. A caller awaiting delivery would hit the provider timeout.
struct HeldWebhook {
    private let gate = AsyncStream<Void>.makeStream()

    var behavior: StubFeedServer.Behavior {
        .init(body: Data("ok".utf8), responseGate: gate.stream)
    }

    func release() {
        gate.continuation.finish()
    }

    /// Keep the caller's time bound relative to the request, excluding database setup.
    func confirmReturn(at returnedAt: ContinuousClock.Instant, server: StubFeedServer, path: String,
        sourceLocation: SourceLocation = #_sourceLocation) async throws -> [String] {
        let bodies = await receivedBodies(from: server, path: path, expecting: 1, sourceLocation: sourceLocation)
        let request = try #require(server.received(for: path).first, sourceLocation: sourceLocation)
        #expect(returnedAt < request.arrivedAt + .seconds(3),
            "the caller must return before the webhook replies", sourceLocation: sourceLocation)
        return bodies
    }
}
