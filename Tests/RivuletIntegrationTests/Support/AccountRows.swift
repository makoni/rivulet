import Fluent
import SQLKit
import RivuletApp
@testable import RivuletCore

/// One `users` row as the account command pins read it back: the columns the three account
/// commands write or must leave alone.
struct StoredAccount: Sendable, Equatable {
    let id: Int
    let username: String
    let passwordHash: String
    let isAdmin: Bool
    let feverUsername: String?
    let feverToken: String?
    let googleReaderUsername: String?
    let googleReaderPasswordHash: String?
}

/// One `categories` row: the account it belongs to and its title.
struct StoredAccountCategory: Sendable, Equatable {
    let userID: Int
    let title: String
}

/// What one account command run left behind on the console: what it printed, the flag of each
/// read in the order the run made them, and the error it ended with, if any.
struct AccountCommandRun: Sendable {
    let output: String
    let secureReads: [Bool]
    let error: (any Error)?

    /// Whether the run ended with an error.
    var failed: Bool { error != nil }

    /// The message of the error the run ended with, when it was a ``CLIError``.
    var errorMessage: String? { (error as? CLIError)?.message }
}

/// Runs one command against the file at `databasePath`, with `inputs` pushed for the prompts in the
/// order the run reads them, and answers what the console recorded and the error the run threw.
///
/// The error is kept rather than folded into a flag, because the reference's wording for a missing
/// account (`user not found`) is the one string these pins read.
func runAccountCommand(databasePath: String, arguments: [String],
    inputs: [String] = []) async -> AccountCommandRun {
    let console = TestConsole()
    for input in inputs {
        console.pushInput(input)
    }
    var thrown: (any Error)?
    do {
        try await RivuletCLI.run(console: console, environment: ["DATABASE_URL": databasePath],
            arguments: ["rivulet"] + arguments)
    } catch {
        thrown = error
    }
    return AccountCommandRun(output: console.output, secureReads: console.secureReads, error: thrown)
}

/// Every `users` row, ordered by id, read through SQL so a pin is not satisfied by the repository
/// read it is testing.
func storedAccounts(_ storage: SQLiteStorage) async throws -> [StoredAccount] {
    try await storage.withConnection { connection in
        try await sqlDatabase(connection).raw("""
            SELECT id, username, password_hash, is_admin, fever_username, fever_token,
                google_reader_username, google_reader_password_hash
            FROM users ORDER BY id
            """).all().map {
            try StoredAccount(id: $0.decode(column: "id", as: Int.self),
                username: $0.decode(column: "username", as: String.self),
                passwordHash: $0.decode(column: "password_hash", as: String.self),
                isAdmin: $0.decode(column: "is_admin", as: Int.self) == 1,
                feverUsername: $0.decode(column: "fever_username", as: String?.self),
                feverToken: $0.decode(column: "fever_token", as: String?.self),
                googleReaderUsername: $0.decode(column: "google_reader_username", as: String?.self),
                googleReaderPasswordHash: $0.decode(column: "google_reader_password_hash",
                    as: String?.self))
        }
    }
}

/// Every `categories` row, ordered by id, read through SQL.
func storedAccountCategories(_ storage: SQLiteStorage) async throws -> [StoredAccountCategory] {
    try await storage.withConnection { connection in
        try await sqlDatabase(connection).raw("""
            SELECT user_id, title FROM categories ORDER BY id
            """).all().map {
            try StoredAccountCategory(userID: $0.decode(column: "user_id", as: Int.self),
                title: $0.decode(column: "title", as: String.self))
        }
    }
}

/// Inserts a `users` row through SQL with the hash as given, so a pin can store a name the rules
/// would reject, and answers its id.
func insertAccount(_ storage: SQLiteStorage, username: String, passwordHash: String,
    isAdmin: Bool = false) async throws -> Int {
    try await storage.withConnection { connection in
        let sql = try sqlDatabase(connection)
        try await sql.raw("""
            INSERT INTO users (username, password_hash, is_admin, created_at, updated_at)
            VALUES (\(bind: username), \(bind: passwordHash), \(bind: isAdmin ? 1 : 0),
                \(bind: 1_000_000_000), \(bind: 1_000_000_000))
            """).run()
        let row = try await sql.raw("SELECT last_insert_rowid() AS id").first()
        guard let id = try row?.decode(column: "id", as: Int.self) else {
            throw MissingRow(table: "users")
        }
        return id
    }
}
