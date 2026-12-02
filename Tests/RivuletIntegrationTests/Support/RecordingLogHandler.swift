import Foundation
import Logging
import Synchronization

/// A swift-log handler that records every line into a mutex-protected box, so a pin can read the level,
/// the message text and the metadata keys a dispatcher writes.
///
/// `LogHandler` requires a struct, so the recorder is the shared box the struct points at: the handler
/// value a `Logger` holds is copied, and every copy writes into the same recorded lines. The handler
/// keeps the level open (`.debug` and below) so a pin reads every line the code emits rather than the
/// level the global bootstrap sets.
struct RecordingLogHandler: LogHandler, Sendable {
    /// One recorded line: the three things a pin reads.
    struct Line: Equatable {
        let level: Logger.Level
        let message: String
        let metadata: [String: String]
    }

    /// The shared box, which `Mutex` makes Sendable: every copy of the handler writes into this one.
    private final class Recorder: Sendable {
        private let lines = Mutex<[Line]>([])

        func record(_ line: Line) {
            lines.withLock { $0.append(line) }
        }

        func read() -> [Line] {
            lines.withLock { $0 }
        }
    }

    private let recorder = Recorder()

    var logLevel: Logger.Level {
        get { .debug }
        nonmutating set {}
    }

    var metadata: Logger.Metadata {
        get { [:] }
        nonmutating set {}
    }

    var metadataProvider: Logger.MetadataProvider? {
        get { nil }
        nonmutating set {}
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { nil }
        nonmutating set {}
    }

    func log(event: LogEvent) {
        let metadata = event.metadata ?? [:]
        recorder.record(Line(level: event.level, message: event.message.description,
            metadata: metadata.mapValues { $0.description }))
    }

    /// The lines recorded so far, in the order they were emitted.
    func lines() -> [Line] {
        recorder.read()
    }

    /// A logger that writes into this recorder.
    func logger(label: String = "rivulet.test") -> Logger {
        Logger(label: label, factory: { _ in self })
    }
}
