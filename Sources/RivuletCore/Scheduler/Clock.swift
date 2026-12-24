import Foundation

/// Supplies the instant used for refresh timestamps and scheduling.
/// Tests inject a fixed clock so the two calculations share the same time.
public protocol Clock: Sendable {
    /// The current instant, in Unix seconds, the unit the stored timestamps use.
    func now() -> Int
}
