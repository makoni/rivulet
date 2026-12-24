// Ported from Miniflux internal/cli/scheduler.go `feedScheduler` and internal/worker/pool.go
// (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// Selects a due batch and runs at most one refresh per worker slot at a time.
/// The parent task owns the queue and joins all started jobs before returning.
public actor Scheduler {
    private let storage: SQLiteStorage
    private let clock: any Clock
    private let options: SchedulerOptions
    private let runner: any JobRunner

    /// Creates the scheduler around the seams it runs through.
    public init(storage: SQLiteStorage, clock: any Clock, options: SchedulerOptions,
        runner: any JobRunner) {
        self.storage = storage
        self.clock = clock
        self.options = options
        self.runner = runner
    }

    /// Runs a batch, giving the next job to each available slot.
    /// - Returns: One outcome per job, in completion order. A failed job leaves its slot available.
    /// - Throws: A database error if selection fails, or cancellation if the caller cancels the tick.
    public func tick() async throws -> [JobOutcome] {
        try Task.checkCancellation()
        let jobs = try await storage.withConnection { connection in
            try await FeedRepository(connection).dueBatch(now: self.clock.now(), options: self.options)
        }
        let limit = min(options.workerPoolSize, jobs.count)
        let runner = self.runner
        let outcomes = await withTaskGroup(of: JobOutcome.self) { group in
            var results: [JobOutcome] = []
            var remaining = jobs.makeIterator()
            func submit(_ job: RefreshJob) {
                _ = group.addTaskUnlessCancelled {
                    do {
                        try await runner.run(job: job)
                        return .refreshed(job)
                    } catch {
                        return .failed(job, error)
                    }
                }
            }
            for _ in 0..<max(0, limit) {
                if let job = remaining.next() { submit(job) }
            }
            while let outcome = await group.next() {
                results.append(outcome)
                if let job = remaining.next() { submit(job) }
            }
            return results
        }
        try Task.checkCancellation()
        return outcomes
    }
}
