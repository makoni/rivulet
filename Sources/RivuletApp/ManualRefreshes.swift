import RivuletCore

/// Owns REST refreshes while the server is running. Stop accepting work before
/// cancelling active requests and waiting for any write already under way.
actor ManualRefreshes: FeedRefreshRunner {
    private let runner: any FeedRefreshRunner
    private var tasks: [Int: Task<RefreshOutcome, any Error>] = [:]
    private var nextID = 0
    private var closed = false

    init(_ runner: any FeedRefreshRunner) {
        self.runner = runner
    }

    func run(userID: Int, feedID: Int) async throws -> RefreshOutcome {
        guard !closed else { throw CancellationError() }
        let id = nextID
        nextID += 1
        let task = Task { try await runner.run(userID: userID, feedID: feedID) }
        tasks[id] = task
        defer { tasks.removeValue(forKey: id) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func shutdown() async {
        closed = true
        let active = tasks.values
        for task in active { task.cancel() }
        for task in active { _ = await task.result }
    }
}
