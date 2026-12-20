// Ported from Miniflux internal/storage/user.go (Apache-2.0); adapted for Swift/SQLite.

import Vapor

/// Runs HTTP password checks on Vapor's worker threads after the database checkout ends.
struct RequestPasswordVerifier: Sendable {
    /// Miniflux's cost-10 dummyBcryptHash. Missing credentials still incur one comparison.
    static let dummyHash = "$2a$10$N9qo8uLOickgx2ZMRZoMyeIjZAgcfl7p92ldGxad68LJZdL17lhWy"

    let threadPool: NIOThreadPool
    let compare: @Sendable (String, String) throws -> Bool

    /// A dummy match, invalid hash or cancelled comparison must never grant access.
    func matches(_ password: String, hash: String?) async -> Bool {
        do {
            let matched = try await threadPool.runIfActive {
                try compare(password, hash ?? Self.dummyHash)
            }
            return hash != nil && matched
        } catch {
            return false
        }
    }
}
