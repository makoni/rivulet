// Ported from Miniflux internal/cli/scheduler.go `cleanupScheduler` (Apache-2.0); adapted for
// Swift/SQLite.

import Foundation

/// The retention pass the cadence loop runs between ticks, at most once per `frequency`.
///
/// Miniflux runs the cleanup on a ticker of its own; here the cadence loop checks after each tick
/// whether `frequency` has passed since the last pass (or since the loop started), so the pass runs
/// at the polling granularity and never overlaps a tick. `docs/parity.md` records the difference.
public struct CleanupStep: Sendable {
    /// How long the loop waits between passes.
    public let frequency: Duration
    /// The clock the loop reads to decide whether a pass is due.
    public let clock: any Clock
    /// The pass: answers the number of read and unread entries it archived.
    public let run: @Sendable (_ now: Int) async throws -> (read: Int, unread: Int)

    /// Creates the step.
    public init(frequency: Duration, clock: any Clock,
        run: @escaping @Sendable (_ now: Int) async throws -> (read: Int, unread: Int)) {
        self.frequency = frequency
        self.clock = clock
        self.run = run
    }
}
