import Testing
@testable import RivuletCore

/// The real interval race with a controllable signal.
@Suite struct SystemCadenceTests {
    @Test func cancelledWaitDoesNotStartAnotherTick() async {
        let cadence = SystemCadence(signalSource: TestSignal(armed: false))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await cadence.wait(for: .zero)
        }
        #expect(await task.value == false)
        #expect(await cadence.wait(for: .zero))
    }

    @Test func signalPresentAtTheDecisionAnswersStop() async throws {
        let signal = TestSignal(armed: true)
        let cadence = SystemCadence(signalSource: signal)

        // The pin arms the signal before the decision, so the decision reads it without waiting. A
        // patch that ignored the seam's signal answered keep-going here.
        let again = await cadence.wait(for: .zero)
        #expect(!again, "the decision the armed seam answered: \(again)")
    }

    @Test func noSignalAtTheDecisionAnswersKeepGoing() async throws {
        let signal = TestSignal(armed: false)
        let cadence = SystemCadence(signalSource: signal)

        // The seam has no signal to read, so the decision is made without one, on the interval the
        // pin names as zero. A patch that always answered stop failed here, and on the pin above
        // the armed seam would have answered the same thing both ways.
        let again = await cadence.wait(for: .zero)
        #expect(again, "the decision the unarmed seam answered: \(again)")
    }

    /// An unarmed signal waits for the interval to win. AsyncStream ends the
    /// suspended iteration on cancellation, including cancellation before next().
    private struct TestSignal: SignalSource {
        let armed: Bool

        func signal() async -> Bool {
            if armed { return true }
            let stream = AsyncStream<Bool> { _ in }
            var iterator = stream.makeAsyncIterator()
            return await iterator.next() ?? false
        }

        func arrived() -> Bool { armed }
    }
}
