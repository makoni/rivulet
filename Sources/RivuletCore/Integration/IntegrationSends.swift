/// The dispatcher owns each send until it finishes, including cancellation cleanup.
actor IntegrationSends {
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var nextID = 0
    private var closed = false

    func start(_ operation: @escaping @Sendable () async -> Void) {
        guard !closed else { return }
        let id = nextID
        nextID += 1
        // The task inherits actor isolation, so registration precedes removal.
        tasks[id] = Task {
            await operation()
            tasks.removeValue(forKey: id)
        }
    }

    /// Keep the handles visible while suspended so overlapping callers join the same sends.
    func shutdown() async {
        closed = true
        let running = tasks.values
        for task in running { task.cancel() }
        for task in running { await task.value }
    }
}
