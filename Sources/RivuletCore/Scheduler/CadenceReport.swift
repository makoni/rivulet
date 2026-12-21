// Ported from Miniflux internal/cli/scheduler.go `feedScheduler` (Apache-2.0); adapted for
// Swift/SQLite.

/// What one iteration of the cadence loop produced, so the caller reports it.
///
/// The server logs failures and releases the report before the next interval.
/// A caller driving a finite sequence can also collect the reports from ``CadenceLoop/run()``.
public struct CadenceReport: Sendable {
    /// The outcomes the tick produced; empty when the batch answered nothing or when the read
    /// failed.
    public let outcomes: [JobOutcome]

    /// The failure the batch read answered with, `nil` when the read answered a batch.
    public let readFailure: (any Error)?

    /// The retention pass this iteration ran, `nil` when the frequency had not passed since the
    /// previous pass or since the loop started.
    public let cleanup: (read: Int, unread: Int)?

    /// The failure the retention pass answered with, `nil` when it ran or when nothing was due. The
    /// reference logs the failure and goes on to the next firing, so the loop does not stop on one.
    public let cleanupFailure: (any Error)?

    /// Creates the report for one iteration.
    public init(outcomes: [JobOutcome], readFailure: (any Error)?,
        cleanup: (read: Int, unread: Int)? = nil, cleanupFailure: (any Error)? = nil) {
        self.outcomes = outcomes
        self.readFailure = readFailure
        self.cleanup = cleanup
        self.cleanupFailure = cleanupFailure
    }
}

