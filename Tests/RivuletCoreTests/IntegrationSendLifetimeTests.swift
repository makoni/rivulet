import Synchronization
import Testing
@testable import RivuletCore

@Suite struct IntegrationSendLifetimeTests {
    @Test(.timeLimit(.minutes(1)))
    func overlappingShutdownCallsBothWaitForTheSendToFinish() async throws {
        let sends = IntegrationSends()
        let gate = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
        await sends.start {
            // Simulate cancellation cleanup that has to complete before the client can close.
            await withCheckedContinuation { gate.continuation.yield($0) }
        }
        var iterator = gate.stream.makeAsyncIterator()
        let release = try #require(await iterator.next())
        await checkShutdown(sends, release: release)
    }

    private func checkShutdown(_ sends: isolated IntegrationSends,
        release: CheckedContinuation<Void, Never>) async {
        // Both calls start on the tracker and run to their first suspension before we resume the send.
        let returns = Mutex(0)
        let first = Task.immediate {
            await sends.shutdown()
            returns.withLock { $0 += 1 }
        }
        let second = Task.immediate {
            await sends.shutdown()
            returns.withLock { $0 += 1 }
        }
        #expect(returns.withLock { $0 } == 0)
        release.resume()
        await first.value
        await second.value
        #expect(returns.withLock { $0 } == 2)
    }
}
