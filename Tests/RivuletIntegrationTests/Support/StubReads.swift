import Foundation

/// The stub reads a request at the head and fills its body from the parts that follow, so a pin that
/// reads while a send is still in flight has to wait for the parts. The stub's own arrival wait is
/// unbounded, so a pin whose condition is an absence cannot use it: these helpers bound the wait, which
/// is the bounded timeout `docs/testing.md` allows for a condition that has to be answered as an absence,
/// and the pins that use it say so in their comments.

/// The bodies the sends carried, read within `window`. The helper answers as soon as `expecting`
/// requests with a non-empty body have arrived, and answers what it has at its window.
func receivedBodies(from server: StubFeedServer, path: String, expecting: Int,
    window: Duration = .seconds(5)) async -> [String] {
    let deadline = ContinuousClock.now + window
    while ContinuousClock.now < deadline {
        let bodies = server.received(for: path).map(\.body)
        if bodies.count == expecting && bodies.contains(where: { !$0.isEmpty }) {
            return bodies.map { String(decoding: $0, as: UTF8.self) }
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return server.received(for: path).map { String(decoding: $0.body, as: UTF8.self) }
}

/// How many requests arrived for `path` within `window`. The helper always uses the whole window: a pin
/// that reads earlier would answer the count it already had rather than the count the window produced,
/// which is what makes the absence of an arrival an answer rather than a hang.
func arrivalCount(from server: StubFeedServer, path: String,
    window: Duration = .milliseconds(400)) async -> Int {
    let deadline = ContinuousClock.now + window
    while ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
    }
    return server.received(for: path).count
}
