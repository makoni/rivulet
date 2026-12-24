// Ported from Miniflux internal/cli/daemon.go stop branch (Apache-2.0); adapted for
// Swift/SQLite.

/// Runs once after the cadence loop finishes. A stop signal lets the current batch
/// finish before this hook stops the server. Miniflux stops the HTTP servers first,
/// then waits for workers (`internal/cli/daemon.go` at `c4d54f87`).
///
/// A failing hook is the error the wiring propagates, which is the shape the CLI reads as the exit
/// code: the reference's clean stop returns and `main.go` exits 1 only on an error, so the pins
/// read the propagation and not the code itself, and the process suite reads the code as the event
/// the child exits on.
public protocol ShutdownHook: Sendable {
    /// Runs the shutdown once, after the loop returns.
    func run() async throws
}

