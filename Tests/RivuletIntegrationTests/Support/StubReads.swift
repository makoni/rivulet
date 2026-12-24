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
