// Ported from Miniflux internal/cli/scheduler.go `feedScheduler` (Apache-2.0); adapted for
// Swift/SQLite.

import Foundation

/// The cadence loop the reference's `feedScheduler` goroutine is: wait for the interval, run one
/// tick, and go on while the seam answers that the loop runs again.
///
/// Each iteration awaits the entire batch and any due cleanup before the next wait.
/// A failed read or cleanup reaches the report and the next iteration can still run.
public actor CadenceLoop {
    private let scheduler: Scheduler
    private let cadence: any Cadence
    private let interval: Duration

    private let cleanup: CleanupStep?

    /// Builds the loop around the tick it runs and the seam it waits through.
    ///
    /// - Parameters:   - scheduler: The tick the loop runs, one per interval.   - cadence: The seam
    /// the loop waits through.   - interval: The cadence the loop hands to the seam on every
    /// iteration, which is     `SchedulerOptions.pollingFrequency`.   - cleanup: The retention pass
    /// the loop runs after a tick when its frequency has passed, or `nil` when the loop has no pass
    /// to run.
    public init(scheduler: Scheduler, cadence: any Cadence, interval: Duration,
        cleanup: CleanupStep? = nil) {
        self.scheduler = scheduler
        self.cadence = cadence
        self.interval = interval
        self.cleanup = cleanup
    }

    /// Runs the loop until the seam answers that it stops.
    ///
    /// - Returns: One report per iteration the loop ran, in the order the iterations ran. A report
    /// carries   the failure the read answered with, so a caller reports it; the loop does not stop
    /// on one, and it does not stop on a failing retention pass either.
    public func run() async throws -> [CadenceReport] {
        var reports: [CadenceReport] = []
        await forEachReport { reports.append($0) }
        return reports
    }

    /// Consume each tick before waiting again. A server never needs the history.
    func forEachReport(_ report: (CadenceReport) -> Void) async {
        var lastCleanup = cleanup?.clock.now()

        while await cadence.wait(for: interval) {
            let outcomes: [JobOutcome]
            var readFailure: (any Error)?
            do {
                outcomes = try await scheduler.tick()
            } catch {
                outcomes = []
                readFailure = error
            }

            let pass = await runCleanup(from: &lastCleanup)
            report(CadenceReport(outcomes: outcomes, readFailure: readFailure,
                cleanup: pass.ran, cleanupFailure: pass.failure))
        }
    }

    /// The pass one iteration runs after its tick: nothing when the frequency has not passed since
    /// the last pass or since the loop started, otherwise the counts the pass answered with, or the
    /// error it failed with. The loop goes on either way, which is the reference logging a failure
    /// and waiting for the next firing.
    private func runCleanup(from lastCleanup: inout Int?) async
        -> (ran: (read: Int, unread: Int)?, failure: (any Error)?) {
        guard let cleanup, let previous = lastCleanup else { return (nil, nil) }

        let now = cleanup.clock.now()
        guard now - previous >= Int(cleanup.frequency.components.seconds) else { return (nil, nil) }
        lastCleanup = now

        do {
            return (try await cleanup.run(now), nil)
        } catch {
            return (nil, error)
        }
    }
}

