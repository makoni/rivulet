// Ported from Miniflux internal/storage/api_key.go and the UserByAPIKey half of
// internal/storage/user.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import FluentKit

/// Creates, lists and revokes REST API keys and records their use.
///
/// - See: ``SQLiteStorage/withConnection(_:)`` — the repository takes the checked-out connection
/// and lives inside that checkout.
public struct ApiKeyRepository {
    private let database: any Database

    /// Creates the repository around a checked-out connection.
    public init(_ database: any Database) {
        self.database = database
    }

    /// Metadata safe to display. The query never retrieves the token.
    package struct Summary: Decodable, Sendable {
        package let description: String
        package let createdAt: Int
        package let lastUsedAt: Int?
    }

    /// Lists one account's keys in Miniflux's description order.
    package func list(userID: Int) async throws -> [Summary] {
        try await RawSQL.sql(on: database).raw("""
            SELECT description, created_at AS createdAt, last_used_at AS lastUsedAt
            FROM api_keys WHERE user_id = \(bind: userID) ORDER BY description
            """).all(decoding: Summary.self)
    }

    /// Deletes at most one key by the account's unique description. Returns false for no match.
    package func remove(userID: Int, description: String) async throws -> Bool {
        try await RawSQL.sql(on: database).raw("""
            DELETE FROM api_keys WHERE user_id = \(bind: userID) AND description = \(bind: description)
            RETURNING id
            """).first() != nil
    }

    /// Records successful key authentication to the same precision as the creation time.
    package func recordUse(userID: Int, token: String) async throws {
        let now = Int(Date.now.timeIntervalSince1970)
        try await RawSQL.sql(on: database).raw("""
            UPDATE api_keys SET last_used_at = \(bind: now)
            WHERE user_id = \(bind: userID) AND token = \(bind: token)
              AND (last_used_at IS NULL OR last_used_at < \(bind: now))
            """).run()
    }

    /// Creates a key with its exact description and no recorded use.
    public func create(userID: Int, token: String, description: String) async throws -> ApiKey {
        let key = ApiKey()
        key.userID = userID
        key.token = token
        key.description = description
        key.createdAt = Int(Date.now.timeIntervalSince1970)
        try await key.create(on: database)
        return key
    }

    /// `APIKeyExists`: the duplicate answer for one account, read as the reference's `SELECT true
    /// FROM api_keys WHERE user_id=$1 AND lower(description)=lower($2) LIMIT 1` reads it — both
    /// sides lowercase, which `ApiKeyRepositoryTests` pins, and the check is for the account it is
    /// given, which the same pin reads against a row of another user. `LOWER` on SQLite is
    /// ASCII-only, which the stage-5 auth header records. The single row is what the reference
    /// reads; no pin can tell a single-row read from one that read every match, so the limit is
    /// stated here.
    public func apiKeyExists(userID: Int, description: String) async throws -> Bool {
        let row = try await RawSQL.sql(on: database).raw("""
            SELECT true AS found FROM api_keys
            WHERE user_id = \(bind: userID) AND LOWER(description) = LOWER(\(bind: description))
            LIMIT 1
            """).first()
        guard let row else { return false }
        return try row.decode(column: "found", as: Int.self) == 1
    }

    /// `UserByAPIKey`: the account the key belongs to, reached through the join, with the token
    /// compared as read — the statement carries no `LOWER`, unlike the account-name lookup, which
    /// `UserRepositoryTests` pins through the control. Which row the join reaches is the rule
    /// `ApiKeyRepositoryTests` pins. For "no row" the port answers `nil`, which is what the
    /// reference answers too. The single row is what the reference reads through `QueryRow`, so the
    /// limit is stated here rather than pinned.
    public func userByAPIKey(_ token: String) async throws -> User? {
        let row = try await RawSQL.sql(on: database).raw("""
            SELECT u.id FROM users u
            INNER JOIN api_keys ON api_keys.user_id = u.id
            WHERE api_keys.token = \(bind: token)
            LIMIT 1
            """).first()
        guard let row else { return nil }
        return try await UserRepository(database).fetch(id: try row.decode(column: "id", as: Int.self))
    }
}
