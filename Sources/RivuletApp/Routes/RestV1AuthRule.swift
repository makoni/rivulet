// Ported from Miniflux internal/api/middleware.go (Apache-2.0); adapted for Swift/SQLite.

/// Which rule of the read answered for a request.
///
/// The names are the port's own, because upstream answers the same status for several of them: a
/// name with no row and a name whose stored hash does not match are the same 401 there, so the pins
/// read which branch fired rather than an answer a client could tell apart.
enum RestV1AuthRule: String, CaseIterable, Sendable {
    /// `parseBasicAuth` did not read the value — no `Authorization` name, or a value that is not
    /// the Basic form, which is what `authOK` says upstream.
    case noAuthorizationValue

    /// `validateBasicAuth`'s guard: an empty name or an empty password ends the read before the
    /// storage layer is read at all.
    case emptyNameOrPassword

    /// The password does not match the stored hash, which is what `CheckPassword` reports.
    case passwordMismatch

    /// The account read answered nothing for the name the compare ran on.
    case noUserRow

    /// The key read answered nothing for the value the token half read.
    case noApiKeyRow

    /// The API key lookup failed. Miniflux and Rivulet both return HTTP 500.
    case apiKeyReadFailed

    /// Rivulet reads the account and password hash together. A failed lookup returns HTTP 500.
    /// Miniflux returns 401 on a failed password read and 500 on a failed account read.
    case userReadFailed

    /// Storage failures return HTTP 500. Invalid credentials return HTTP 401.
    var answersServerError: Bool {
        switch self {
        case .apiKeyReadFailed, .userReadFailed: return true
        default: return false
        }
    }
}
