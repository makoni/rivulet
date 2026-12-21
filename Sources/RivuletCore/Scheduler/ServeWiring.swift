// Ported from Miniflux internal/cli/daemon.go `startDaemon` (Apache-2.0); adapted for Swift/SQLite.

import Logging

/// Runs each scheduled batch, any due retention pass and then, on stop, the shutdown hook.
/// Failures are logged per iteration so the server never retains the history of a long run.
public actor ServeWiring {
    private let loop: CadenceLoop
    private let logger: Logger
    private let hook: any ShutdownHook

    /// Builds the wiring from the values the environment gives, the storage it reads, and the seams
    /// it runs through.
    /// - Parameters: - config: The loaded configuration; the wiring uses its scheduler values,
    /// which is what the pins read as the environment reaching the loop. - storage: The storage the
    /// batch is read from. - cadence: The seam the loop waits through. - runner: The seam each job
    /// of a tick runs through. - hook: The shutdown the wiring runs once after the loop returns.
    /// - clock: The clock the tick and the cleanup check read, which is the process clock when the
    /// caller does not name one.
    /// - Parameter logger: Receives failures without feed URLs or response data.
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
