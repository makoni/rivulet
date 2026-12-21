// Ported from Miniflux internal/cli/daemon.go (Apache-2.0); adapted for Swift/SQLite.

/// Races the poll interval against a stop signal. Both children finish before the next
/// decision, so a cancelled wait cannot consume a later signal.
public nonisolated final class SystemCadence: Cadence {
    private let signalSource: any SignalSource

    /// Creates a cadence that stops when the supplied source reports shutdown.
    public init(signalSource: any SignalSource) {
        self.signalSource = signalSource
    }

    /// Returns true only when the interval elapsed without a stop or task cancellation.
    public func wait(for interval: Duration) async -> Bool {
        let elapsed = await withTaskGroup(of: Bool.self) { group in
            group.addTask { [signalSource] in
                _ = await signalSource.signal()
                return false
            }
            group.addTask {
                do {
                    try await Task.sleep(for: interval)
                    return true
                } catch {
                    return false
                }
            }
            let first = await group.next()
            group.cancelAll()
            return first == true
        }
        return elapsed && !Task.isCancelled && !signalSource.arrived()
    }
}
