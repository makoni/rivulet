// Ported from Miniflux internal/api/middleware.go's validateAPIKeyAuth and validateBasicAuth
// (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import RivuletCore
import Vapor

/// The read every request of this path runs through before it reaches a handler.
///
/// The two halves run in the reference's order, which `RestV1AuthTests` pins: the key half first,
/// and the basic half only when the key half read nothing. Upstream's `IsAuthenticated` guard is
/// the answer the first half already gives, so it is not repeated here. The `WWW-Authenticate`
/// name the reference's basic half writes before its guards is written here by the response half,
/// and both that name's rule and the status each answer gets are pinned as pure logic by
/// `RestV1ResponseTests` and read again over a socket by `RestV1RouteTests`.
struct RestV1Auth: Sendable {
    private let storage: SQLiteStorage

    /// The comparison the basic half runs: `BcryptHasher.verify` in production. It is a seam so
    /// `RestV1AuthTests` can read which stored hash each request was compared against.
    private let verify: @Sendable (_ password: String, _ hash: String) throws -> Bool

    init(storage: SQLiteStorage, hasher: BcryptHasher,
        verify: (@Sendable (_ password: String, _ hash: String) throws -> Bool)? = nil) {
        self.storage = storage
        self.verify = verify ?? { password, hash in try hasher.verify(password, hash: hash) }
    }

    /// `dummyBcryptHash` (`internal/storage/user.go`): the hash `CheckPassword` compares the password
    /// against when the name has no row, so that answer takes the time a real compare takes and the
    /// timing does not tell which names exist.
    static let dummyHash = "$2a$10$N9qo8uLOickgx2ZMRZoMyeIjZAgcfl7p92ldGxad68LJZdL17lhWy"

    /// The wrapper the reference's chain puts on every route of this path: the read runs before the
    /// handler, and the answer it gives for a request it did not authenticate is written by the
    /// response half, which is the half that adds the names every answer of this path carries.
    func withAuth(_ handler: @Sendable @escaping (Request, Int) async throws -> Response)
        -> @Sendable (Request) async throws -> Response {
        { request in
            let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })
            switch try await authenticate(headers: headers) {
            case .authenticated(let userID): return try await handler(request, userID)
            case .unauthorized(let rule), .storageFailure(let rule):
                return RestV1Response.answer(for: rule, headers: headers)
            }
        }
    }

    /// `validateAPIKeyAuth`: an empty value is not read against the storage layer at all, which is
    /// the rule the pin reads; a value is read against the key table by the token and compared as
    /// read, and the row the join reaches is the account the key belongs to. For "no row" the
    /// answer is the failure rule.
    ///
    /// Like Miniflux, a failed timestamp update does not invalidate a successful lookup.
    func authenticate(headers: RestV1Headers) async throws -> RestV1AuthOutcome {
        let token = headers.value(named: "X-Auth-Token")
        if token.isEmpty { return try await basicHalf(headers) }

        let user: User?
        do {
            user = try await storage.withConnection { connection in
                let keys = ApiKeyRepository(connection)
                let user = try await keys.userByAPIKey(token)
                if let id = user?.id {
                    try? await keys.recordUse(userID: id, token: token)
                }
                return user
            }
        } catch {
            // Upstream answers the JSON 500 shape for a read that fails, which no input this suite
            // can build reaches, so the branch is stated rather than pinned.
            return .storageFailure(rule: .apiKeyReadFailed)
        }
        guard let user, let userID = user.id else { return .unauthorized(rule: .noApiKeyRow) }
        return .authenticated(userID: userID)
    }

    /// `validateBasicAuth`: the guard that an empty name or an empty password ends the read before
    /// the storage layer is read, the compare with the stored bcrypt hash, and the row read for the
    /// name. The name is read as the account lookup reads it, lowercase, which
    /// `UserRepositoryTests` pins and the auth pin reads again here.
    private func basicHalf(_ headers: RestV1Headers) async throws -> RestV1AuthOutcome {
        let credentials = headers.basicCredentials()
        guard credentials.read else { return .unauthorized(rule: .noAuthorizationValue) }
        guard !credentials.name.isEmpty, !credentials.password.isEmpty else {
            return .unauthorized(rule: .emptyNameOrPassword)
        }

        // Upstream reads the stored hash, compares, and then reads the row. One read serves both
        // here, so the order between the compare and the read has nothing to pin, and the two
        // failure branches share one status upstream: what the pins read is which branch fired, and
        // the names are the port's own.
        let user: User?
        do {
            user = try await storage.withConnection { connection in
                try await UserRepository(connection).fetch(username: credentials.name)
            }
        } catch {
            return .storageFailure(rule: .userReadFailed)
        }
        guard let user, let userID = user.id else {
            // `CheckPassword`'s dummy comparison: the answer is the same, and the time is a compare's,
            // so the timing does not tell which names exist. Its result, and a hash the hasher
            // refuses, are ignored, as the reference ignores both.
            _ = try? verify(credentials.password, Self.dummyHash)
            return .unauthorized(rule: .noUserRow)
        }

        do {
            if try verify(credentials.password, user.passwordHash) {
                return .authenticated(userID: userID)
            }
        } catch {
            // A stored value that is not a hash is the error upstream's compare reports, which is
            // the same answer as a mismatch.
        }
        return .unauthorized(rule: .passwordMismatch)
    }
}
