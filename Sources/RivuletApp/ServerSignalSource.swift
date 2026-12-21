@preconcurrency import Dispatch
import Foundation
import RivuletCore
import Synchronization
import Vapor

/// Records SIGINT, SIGTERM or Vapor's stop event, including arrivals between ticks.
///
/// Dispatch delivers signals on a queue, where locking and resuming tasks are safe.
/// The server command installs its own sources only after it has started listening.
public nonisolated final class ServerSignalSource: SignalSource, Sendable {
    private struct State {
        var joined = false
        var stopped = false
        var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    }

    private let state = Mutex(State())
    private let application: Application
    private let sources: [DispatchSourceSignal]

    /// Starts observing shutdown before the application binds its listening socket.
    public init(_ application: Application) {
        self.application = application
        sources = [SIGINT, SIGTERM].map { number in
            #if canImport(Darwin)
            Darwin.signal(number, SIG_IGN)
            #endif
            return DispatchSource.makeSignalSource(signal: number, queue: .global())
        }
        for source in sources {
            source.setEventHandler { [weak self] in self?.stop() }
            source.activate()
        }
    }

    deinit {
        for source in sources { source.cancel() }
    }

    /// Returns true on shutdown, or false if this particular wait was cancelled.
    public func signal() async -> Bool {
        // Vapor creates this event when its server command runs, after our initialization.
        let join = state.withLock { state in
            defer { state.joined = true }
            return !state.joined
        }
        if join {
            application.running?.onStop.whenComplete { [weak self] _ in self?.stop() }
        }

        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let answer: Bool? = state.withLock { state in
                    if state.stopped { return true }
                    if Task.isCancelled { return false }
                    state.waiters[id] = continuation
                    return nil
                }
                if let answer { continuation.resume(returning: answer) }
            }
        } onCancel: {
            let waiter = self.state.withLock { $0.waiters.removeValue(forKey: id) }
            waiter?.resume(returning: false)
        }
    }

    /// Whether the server has received a stop request.
    public func arrived() -> Bool {
        state.withLock { $0.stopped }
    }

    private func stop() {
        let waiters = state.withLock { state in
            state.stopped = true
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        for waiter in waiters.values { waiter.resume(returning: true) }
    }
}
