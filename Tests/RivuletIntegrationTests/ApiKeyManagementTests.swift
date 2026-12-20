// Ported from Miniflux internal/api/api_integration_test.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import Glibc
import SQLKit
import Testing
import Vapor
import RivuletCore

@Suite struct ApiKeyManagementTests {
    init() { TestLogging.bootstrapOnce() }

    // TestAPIKeysEndpoint through the CLI and the REST endpoint that consumes the token.
    @Test func aRevokedKeyStopsWorkingOnTheRunningServer() async throws {
        try await withServedApp { storage, app, base in
            _ = try await storage.withConnection { try await seedUser($0) }
            func run(_ args: String...) async throws -> RunOutcome {
                try await runCommand(databasePath: storage.path, arguments: args)
            }
            let empty = try await run("api-keys")
            #expect(!empty.failed && empty.output.contains("No API keys."))
            let created = try await run("create-api-key", "Phone App")
            let token = String(try #require(created.output.split(whereSeparator: \.isWhitespace).last))
            let headers: HTTPHeaders = ["X-Auth-Token": token]
            let url = URI(string: base + "/v1/me")
            let before = try await app.client.get(url, headers: headers)
            #expect(before.status == .ok)

            let list = try await run("api-keys")
            #expect(!list.failed && list.output.contains("Phone App"))
            #expect(!list.output.contains(token))
            #expect(!list.output.contains("never"))
            let removed = try await run("remove-api-key", "Phone App")
            #expect(!removed.failed && !removed.output.contains(token))
            let after = try await app.client.get(url, headers: headers)
            #expect(after.status == .unauthorized)
            let again = try await run("remove-api-key", "Phone App")
            #expect(again.failed)
        }
    }

    @Test func listsOnlyTheSelectedAccountsMetadataAndRevokesExactlyOneKey() async throws {
        try await withMigratedStorage { database, storage in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                let bob = try await seedUser(connection, username: "bob")
                try await sqlDatabase(connection).raw("""
                    INSERT INTO api_keys (user_id, token, description, created_at, last_used_at)
                    VALUES (\(bind: alice), 'first-token', 'Phone', 1, NULL),
                           (\(bind: bob), 'other-token', 'Phone', 2, NULL),
                           (\(bind: alice), 'third-token', 'Desk', 3, 4)
                    """).run()
            }
            func run(_ args: String...) async throws -> RunOutcome {
                try await runCommand(databasePath: database.path, arguments: args)
            }
            let ambiguous = try await run("api-keys")
            #expect(ambiguous.failed)
            for args in [["remove-api-key", "Phone"], ["remove-api-key", "Phone", "--user", "absent"],
                         ["remove-api-key", "phone", "--user", "alice"]] {
                let refused = try await runCommand(databasePath: database.path, arguments: args)
                #expect(refused.failed)
            }
            let list = try await run("api-keys", "--user", "alice")
            #expect(!list.failed)
            #expect(list.output.split(separator: "\n") == [
                "Description\tCreated (UTC)\tLast used (UTC)",
                "\"Desk\"\t1970-01-01T00:00:03Z\t1970-01-01T00:00:04Z",
                "\"Phone\"\t1970-01-01T00:00:01Z\tnever"])
            let removed = try await run("remove-api-key", "Phone", "--user", "alice")
            #expect(!removed.failed)
            let tokens = try await storage.withConnection { connection in
                try await sqlDatabase(connection).raw("SELECT token FROM api_keys ORDER BY token")
                    .all().map { try $0.decode(column: "token", as: String.self) }
            }
            #expect(tokens == ["other-token", "third-token"])
        }
    }

    @Test func usageIsSpecificToTheAuthenticatedKeyAndBestEffort() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let id = try await seedUser(connection)
                for name in ["phone", "desktop"] {
                    _ = try await ApiKeyRepository(connection).create(userID: id, token: name, description: name)
                }
            }
            let url = URI(string: base + "/v1/me")
            let response = try await app.client.get(url, headers: ["X-Auth-Token": "phone"])
            #expect(response.status == .ok)
            try await storage.withConnection { connection in
                let sql = try sqlDatabase(connection)
                let rows = try await sql.raw("SELECT description FROM api_keys WHERE last_used_at > 0").all()
                #expect(try rows.map { try $0.decode(column: "description", as: String.self) } == ["phone"])
                try await sql.raw("UPDATE api_keys SET last_used_at = 1 WHERE description = 'phone'").run()
            }
            let repeated = try await app.client.get(url, headers: ["X-Auth-Token": "phone"])
            #expect(repeated.status == .ok)
            try await storage.withConnection { connection in
                let sql = try sqlDatabase(connection)
                let row = try await sql.raw("SELECT last_used_at FROM api_keys WHERE description = 'phone'").first()
                let used = try #require(row).decode(column: "last_used_at", as: Int.self)
                #expect(used > 1)
                try await sql.raw("""
                    CREATE TRIGGER refuse_stamp BEFORE UPDATE OF last_used_at ON api_keys
                    BEGIN SELECT RAISE(ABORT, 'stamp unavailable'); END
                    """).run()
            }
            let second = try await app.client.get(url, headers: ["X-Auth-Token": "desktop"])
            #expect(second.status == .ok)
        }
    }

    @Test func userBeforeDescriptionCannotSwapTheAccountAndKey() async throws {
        try await withMigratedStorage { database, storage in
            try await storage.withConnection { connection in
                _ = try await seedUser(connection)
                _ = try await seedUser(connection, username: "bob")
            }
            func run(_ args: String...) async throws -> RunOutcome {
                try await runCommand(databasePath: database.path, arguments: args)
            }
            let created = try await run("create-api-key", "--user", "alice", "bob")
            #expect(!created.failed)
            let other = try await run("create-api-key", "alice", "--user", "bob")
            #expect(!other.failed)
            let removed = try await run("remove-api-key", "--user", "alice", "bob")
            #expect(!removed.failed)
            let first = try await run("api-keys", "--user", "alice")
            let second = try await run("api-keys", "--user", "bob")
            #expect(first.output.contains("No API keys."))
            #expect(second.output.contains("\"alice\""))
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func debugLoggingPrintsOnlyTheIntentionalCreationOutput() async throws {
        try await SpawnedProcess.withSpawnedProcess(env: ["LOG_LEVEL": "debug"],
            args: { _ in ["create-api-key", "Test key"] }, prepare: Self.createUser) { child in
            let lines = try await Self.remainingOutput(child)
            let output = try #require(lines.first { $0.contains("Api key token: ") })
            let token = String(try #require(output.split(separator: " ").last))
            var copies = 0
            for line in lines where line.contains(token) { copies += 1 }
            #expect(copies == 1)
        }
    }

    @Test(.timeLimit(.minutes(2)))
    func debugLoggingOmitsTheKeyOnAuthenticatedRequests() async throws {
        try await SpawnedProcess.withSpawnedProcess(env: ["LOG_LEVEL": "debug"],
            args: { port in ["serve", "--port", "\(port)"] }, prepare: Self.createUser) { child in
            let port = try await child.servePort()
            let created = try await runCommand(databasePath: child.databasePath, arguments: ["create-api-key", "test"])
            let token = String(try #require(created.output.split(whereSeparator: \.isWhitespace).last))
            try await withMigratedStorage { database, _ in
                let response = try await database.app.client.get(URI(string: "http://127.0.0.1:\(port)/v1/me"),
                    headers: ["X-Auth-Token": token])
                #expect(response.status == .ok)
            }
            #expect(child.send(signal: SIGTERM))
            let lines = try await Self.remainingOutput(child)
            let leaked = lines.contains { $0.contains(token) }
            #expect(!leaked)
        }
    }

    private static func createUser(_ child: SpawnedProcess) async throws {
        let created = try await runCommand(databasePath: child.databasePath,
            arguments: ["create-admin"], inputs: ["alice", "sample-password"])
        try #require(!created.failed)
    }

    private static func remainingOutput(_ child: SpawnedProcess) async throws -> [String] {
        var lines = [String]()
        do {
            while true { lines.append(try await child.line()) }
        } catch SpawnedProcessError.childExited(0) {
            return lines
        }
    }
}
