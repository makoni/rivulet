// Ported from Miniflux internal/integration/telegrambot (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// What `SendMessage` reads out of the response: `BaseResponse`, as far as the answer is read.
public struct TelegramAnswer: Sendable, Equatable {
    /// `BaseResponse.Ok`.
    public var ok = false

    /// `BaseResponse.ErrorCode`.
    public var errorCode = 0

    /// `BaseResponse.Description`, named so it does not read as the error's own wording.
    public var answerDescription = ""

    /// Creates an answer as the zero value of the reference's struct does.
    public init() {}
}
