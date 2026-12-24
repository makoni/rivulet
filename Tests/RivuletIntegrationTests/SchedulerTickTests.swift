import Foundation
import SQLKit
import Testing
@testable import RivuletCore

/// Exercise job selection, pool limits, failure isolation and cancellation on real SQLite batches.
@Suite struct SchedulerTickTests {
    /// The injected instant: 2065, after the process clock, so a pin can tell the clock it was
    /// given from the process one. The schedule the pins read is 2061, so the two clocks cannot
    /// answer the same batch.
    private let now = 3_000_000_000
    private let options = SchedulerOptions.defaults

    @Test func tickRunsEveryJobOfTheSelectedBatchExactlyOnceAndNothingElse() async throws {
        try await withMigratedStorage { _, storage in
            let alice = try await seedGraph(storage, username: "alice")
            let bob = try await seedGraph(storage, username: "bob")
            let firstDue = try await seedRow(storage, alice, url: "http://host.test/first",
                nextCheckAt: 2_900_000_000)
            let secondDue = try await seedRow(storage, bob, url: "http://host.test/second",
                nextCheckAt: 2_900_000_001)

            // The three controls are selected out by the batch rules the batch suite pins; here
            // they pin that the tick runs what the batch answered with, not the whole table.
            _ = try await seedRow(storage, alice, url: "http://host.test/equal", nextCheckAt: now)
            _ = try await seedRow(storage, alice, url: "http://host.test/disabled",
                nextCheckAt: 2_900_000_002, disabled: true)
            _ = try await seedRow(storage, alice, url: "http://host.test/at-limit",
                nextCheckAt: 2_900_000_003, errorCount: 3)

            let runner = RecorderRunner()
            let scheduler = Scheduler(storage: storage, clock: FixedClock(now: now),
                options: options, runner: runner)
            let outcomes = try await scheduler.tick()

            #expect(await runner.received().sorted { $0.feedID < $1.feedID } == [
                job(firstDue, alice, "http://host.test/first"),
                job(secondDue, bob, "http://host.test/second"),
            ])
            #expect(outcomes.count == 2)
            #expect(outcomes.allSatisfy(isRefreshed))
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [1, 2])
    func cancelledTickDoesNotStartTheRestOfTheQueue(workers: Int) async throws {
        try await withMigratedStorage { _, storage in
            let user = try await seedGraph(storage, username: "alice")
            for i in 1...3 {
                _ = try await seedRow(storage, user, url: "https://example.com/\(i)", nextCheckAt: now - i)
            }
            let runner = WaitingRunner()
            let limited = SchedulerOptions(pollingFrequency: .seconds(60), batchSize: 3,
                workerPoolSize: workers, parsingErrorLimit: 3, limitPerHost: 0)
            let scheduler = Scheduler(storage: storage, clock: FixedClock(now: now), options: limited, runner: runner)
            let tick = Task { try await scheduler.tick() }
            var starts = runner.starts.stream.makeAsyncIterator()
            for _ in 0..<workers { _ = await starts.next() }
            tick.cancel()
            await #expect(throws: CancellationError.self) { try await tick.value }
            #expect(await runner.count == workers)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelledCycleDoesNotStartRetentionOrReportAReadFailure() async throws {
        try await withMigratedStorage { _, storage in
            let user = try await seedGraph(storage, username: "alice")
            _ = try await seedRow(storage, user, url: "https://example.com/feed", nextCheckAt: now - 1)
            let runner = WaitingRunner()
            let clock = FixedClock(now: now)
            let scheduler = Scheduler(storage: storage, clock: clock, options: options, runner: runner)
            let cleanup = CleanupStep(frequency: .zero, clock: clock) { _ in
                Issue.record("Cancellation must stop the cycle before starting retention")
                return (0, 0)
            }
            let loop = CadenceLoop(scheduler: scheduler, cadence: OneTick(), interval: .seconds(1), cleanup: cleanup)
            let task = Task { try await loop.run() }
            var starts = runner.starts.stream.makeAsyncIterator()
            _ = await starts.next()
            task.cancel()
            let reports = try await task.value
            #expect(reports.isEmpty)
        }
    }

    private actor OneTick: Cadence {
        var ready = true

        func wait(for interval: Duration) async -> Bool {
            defer { ready = false }
            return ready
        }
    }

    private actor WaitingRunner: JobRunner {
        let starts = AsyncStream<Void>.makeStream()
        var count = 0

        func run(job: RefreshJob) async throws {
            count += 1
            starts.continuation.yield()
            let gate = AsyncStream<Void>.makeStream()
            var iterator = gate.stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        }
    }

    @Test func anEmptyBatchRunsNothingAndProducesNoOutcomes() async throws {
        try await withMigratedStorage { _, storage in
            let graph = try await seedGraph(storage, username: "alice")
            // Not due relative to the injected instant, so the batch is empty.
            _ = try await seedRow(storage, graph, url: "http://host.test/not-due",
                nextCheckAt: 3_100_000_000)

            let runner = RecorderRunner()
            let scheduler = Scheduler(storage: storage, clock: FixedClock(now: now),
                options: options, runner: runner)
            let outcomes = try await scheduler.tick()

            #expect(outcomes.isEmpty)
            #expect(await runner.received().isEmpty)
        }
    }

    @Test func aFailingJobDoesNotStopTheRestAndIsReportedAsItsTypedCase() async throws {
        try await withMigratedStorage { _, storage in
            let graph = try await seedGraph(storage, username: "alice")
            let failing = try await seedRow(storage, graph, url: "http://host.test/failing",
                nextCheckAt: 2_900_000_000)
            let succeeding = try await seedRow(storage, graph, url: "http://host.test/succeeding",
                nextCheckAt: 2_900_000_001)

            let runner = RecorderRunner(failures: [failing: FetchError.status(500)])
            let scheduler = Scheduler(storage: storage, clock: FixedClock(now: now),
                options: options, runner: runner)
            let outcomes = try await scheduler.tick()

            // The reference worker logs the failure and keeps reading the channel, so one failed
            // run cannot stop the batch; the failure is reported as the typed case, not as wording.
            #expect(await runner.received().sorted { $0.feedID < $1.feedID } == [
                job(failing, graph, "http://host.test/failing"),
                job(succeeding, graph, "http://host.test/succeeding"),
            ])
            #expect(outcomes.count == 2)

            let failed = try #require(outcomes.compactMap(failureCase).first)
            #expect(failed.job == job(failing, graph, "http://host.test/failing"))
            #expect((failed.error as? FetchError) == FetchError.status(500))
            #expect(outcomes.contains {
                if case .refreshed(let job) = $0 { return job.feedID == succeeding }
                return false
            })
        }
    }

    @Test func theTickTakesTheNonForcedPathAndTheNextTickReadsTheWrittenSchedule() async throws {
        try await withMigratedStorage { _, storage in
            try await FetchTestSupport.withServer(behaviors: ["/feed": answer(rss([
                ("<p>A</p>", "https://example.org/a"),
            ]))]) { server in
                try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) {
                    fetcher in
                    let graph = try await seedGraph(storage, username: "alice")
                    let feedURL = server.url("/feed").absoluteString
                    let feedID = try await seedRow(storage, graph, url: feedURL,
                        nextCheckAt: 2_900_000_000)
                    try await storeValidators(storage, feedID: feedID, etag: "\"stored-etag\"",
                        lastModified: "Fri, 16 Oct 2026 09:00:00 GMT")

                    // One clock for both, so the schedule the pipeline writes is the one the next
                    // tick reads.
                    let clock = FixedClock(now: now)
                    let pipeline = RefreshPipeline(storage: storage, fetcher: fetcher,
                        options: FetchTestSupport.options(), nextCheck: NextCheckPolicy(),
                        clock: clock)
                    let scheduler = Scheduler(storage: storage, clock: clock, options: options,
                        runner: pipeline)

                    let outcomes = try await scheduler.tick()
                    #expect(outcomes.count == 1)
                    let outcome = try #require(outcomes.first)
                    guard case .refreshed(let runJob) = outcome else {
                        Issue.record("expected the refreshed case")
                        return
                    }
                    #expect(runJob == job(feedID, graph, feedURL))

                    // The worker path: `RefreshFeed` with `forceRefresh` false, so the stored
                    // validators reach the request. The forced path sends none, so the header can
                    // only come from the non-forced call.
                    let sent = try #require(server.received(for: "/feed").first)
                    #expect(sent.headers["If-None-Match"] == "\"stored-etag\"")

                    // The pipeline rescheduled to the injected instant plus the policy interval,
                    // which is past it, so the second tick finds nothing due.
                    #expect(try await scheduler.tick().isEmpty)
                }
            }
        }
    }

    // MARK: - Helpers

    /// The runner the selection pins read: it records what the tick handed it and throws the error
    /// the test names for one feed, standing in for the pipeline so the pin reads the selection and
    /// the outcome mapping instead of the fetch path.
    private actor RecorderRunner: JobRunner {
        private var jobs: [RefreshJob] = []
        private let failures: [Int: any Error]

        init(failures: [Int: any Error] = [:]) {
            self.failures = failures
        }

        func run(job: RefreshJob) async throws {
            jobs.append(job)
            if let error = failures[job.feedID] { throw error }
        }

        func received() -> [RefreshJob] { jobs }
    }

    private func isRefreshed(_ outcome: JobOutcome) -> Bool {
        switch outcome {
        case .refreshed:
            return true
        case .failed:
            return false
        }
    }

    private func failureCase(_ outcome: JobOutcome) -> (job: RefreshJob, error: any Error)? {
        switch outcome {
        case .refreshed:
            return nil
        case .failed(let job, let error):
            return (job, error)
        }
    }

    private func storeValidators(_ storage: SQLiteStorage, feedID: Int, etag: String,
        lastModified: String) async throws {
        try await storage.withConnection { connection in
            let feed = try #require(await FeedRepository(connection).fetch(id: feedID))
            feed.etag = etag
            feed.lastModified = lastModified
            try await feed.update(on: connection)
        }
    }

    private func answer(_ body: String) -> StubFeedServer.Behavior {
        StubFeedServer.Behavior(body: Data(body.utf8))
    }
}