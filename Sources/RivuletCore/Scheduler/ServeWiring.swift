// Ported from Miniflux internal/cli/daemon.go `startDaemon` (Apache-2.0); adapted for Swift/SQLite.

import Logging

/// Runs each scheduled batch, any due retention pass and then, on stop, the shutdown hook.
/// Failures are logged per iteration so the server never retains the history of a long run.
public actor ServeWiring {
    private let loop: CadenceLoop
    private let logger: Logger
    private let hook: any ShutdownHook

    /// Creates the scheduler and retention loop for a running server.
    ///
    /// - Parameters:
    ///   - config: Polling, worker and retention settings.
    ///   - storage: Database used to select due feeds and archive old entries.
    ///   - cadence: Waits for the next interval or a stop request.
    ///   - runner: Refreshes a selected feed.
    ///   - hook: Runs after the last batch and cleanup pass finish.
    ///   - clock: Supplies the time for selecting feeds and scheduling cleanup.
    ///   - logger: Receives failures without feed URLs or response data.
    public init(config: Config, storage: SQLiteStorage, cadence: any Cadence,
        runner: any JobRunner, hook: any ShutdownHook, clock: any Clock = SystemClock(),
        logger: Logger = Logger(label: "rivulet.scheduler")) {
        self.logger = logger
        let scheduler = Scheduler(storage: storage, clock: clock, options: config.scheduler, runner: runner)
        loop = CadenceLoop(scheduler: scheduler, cadence: cadence,
            interval: config.scheduler.pollingFrequency,
            cleanup: CleanupStep(frequency: config.cleanup.frequency, clock: clock) { now in
                try await Retention(policy: config.cleanup.retention).run(on: storage, now: now)
            })
        self.hook = hook
    }

    /// Runs the loop to its end and the hook once after it returns.
    /// - Throws: The shutdown hook's failure.
    public func run() async throws {
        await loop.forEachReport { [logger] report in
            if report.readFailure != nil { logger.error("Unable to read the scheduled batch") }
            for case .failed(let job, let error) in report.outcomes {
                logger.warning("Scheduled refresh failed", metadata: [
                    "feed_id": "\(job.feedID)", "error_type": "\(type(of: error))",
                ])
            }
            if report.cleanupFailure != nil { logger.error("Scheduled cleanup failed") }
        }
        try await hook.run()
    }
}
