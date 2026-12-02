import Foundation

/// The sends one dispatcher starts, tracked so that no send outlives the dispatcher's `shutdown()`.
///
/// An actor rather than a `Mutex`: `Package.swift` declares macOS 13, where `Synchronization.Mutex` is
/// not available, and `shutdown()` awaits the tasks, which no lock could hold across its own awaits. The
/// sends are the reference's goroutines; this bookkeeping is the port's own, recorded in
/// `docs/parity.md`.
actor IntegrationSends {
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var nextID = 0
    private var closed = false

    /// Starts one send, and does nothing when the tracker is closed.
    ///
    /// The task is scheduled on the actor, so `start` runs to its end before the task can call
    /// ``finish(_:)``, which is what makes the entry always stored before it can be removed.
    ///
    /// - Parameter operation: The send itself, tracked under a new id.
    func start(_ operation: @escaping @Sendable () async -> Void) {
        if closed { return }

        let id = nextID
        nextID += 1
        // The task inherits the actor's isolation, so `finish` is a plain call once the send — which
        // is not isolated and runs off the actor — has returned.
        let task = Task {
            await operation()
            self.finish(id)
        }
        tasks[id] = task
    }

    /// Removes the send that finished.
    ///
    /// - Parameter id: The id ``start(_:)_`` stored the task under; a missing entry is tolerated, because
    ///   ``shutdown()`` can have taken it before the send finished.
    func finish(_ id: Int) {
        tasks.removeValue(forKey: id)
    }

    /// Drops the sends that would start after it, then cancels and awaits the running ones, so no send
    /// outlives this call.
    ///
    /// A cancelled send fails and is logged like any failed send, by the send's own failure path; that is
    /// the reference's goroutines being cut short at exit.
    func shutdown() async {
        closed = true
        let running = Array(tasks.values)
        tasks.removeAll()

        for task in running {
            task.cancel()
        }
        for task in running {
            await task.value
        }
    }
}
