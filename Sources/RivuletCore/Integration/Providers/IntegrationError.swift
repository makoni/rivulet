import Foundation

/// A provider's failure.
///
/// The reference builds these with `fmt.Errorf`, so the message is the whole failure: the provider's
/// prefix, the phrase, and the error it wrapped, when there was one. This port keeps one case so a caller
/// can read the message without knowing which provider wrote it, and the message is what the reference's
/// wording gives, as `NotificationModelsTests` and the provider pins read.
public enum IntegrationError: Error, Equatable, Sendable, CustomStringConvertible {
    /// A failure with the message the reference would print.
    case failed(String)

    /// The message itself.
    public var description: String {
        switch self {
        case .failed(let message): return message
        }
    }
}
