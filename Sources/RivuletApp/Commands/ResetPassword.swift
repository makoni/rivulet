// Ported from Miniflux internal/cli/reset_password.go (Apache-2.0); adapted for Swift/SQLite.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet reset-password` — a new password for an existing account, then exit.
    ///
    /// The reference's order: `askCredentials` (the name as plain console input, the password as
    /// the secure input, both trimmed), then `UserByUsername`, whose lookup lowercases the name as
    /// the storage layer stores it. A name with no row ends the run with the reference's
    /// `user not found` and nothing written. `ValidateUserModification` with only the password set
    /// is `validatePassword`, the same rule `create-admin` applies, and a password it rejects ends
    /// the run with the old hash kept; the rule's wording is the port's own. The write stores the
    /// bcrypt hash at the reference cost and nothing else, so the integration credentials on the row
    /// stay as they were, and the run prints the reference's `Password changed!`. The migrations run
    /// when `RUN_MIGRATIONS` is on, as `serve` has them gated.
    struct ResetPassword: AsyncCommand {
        struct Signature: CommandSignature {
            init() {}
        }

        let environment: [String: String]

        var help: String {
            "Sets a new password for an existing account, then exits."
        }

        func run(using context: CommandContext, signature: Signature) async throws {
            let console = context.console
            try await CommandRuntime.withStorage(environment: environment) { storage in
                let credentials = try AccountCommand.askCredentials(console)
                try await Self.reset(username: credentials.username, password: credentials.password,
                    storage: storage)
                console.print("Password changed!")
            }
        }

        /// The lookup, the rule and the write, on one checkout.
        private static func reset(username: String, password: String,
            storage: SQLiteStorage) async throws {
            let hasher = BcryptHasher()
            try await storage.withConnection { connection in
                let users = UserRepository(connection)
                guard let user = try await users.fetch(username: username), let userID = user.id else {
                    throw CLIError("user not found")
                }
                if let rule = UserValidation.validatePassword(password) {
                    throw CLIError(AccountCommand.message(for: rule))
                }
                try await users.updatePassword(userID: userID, passwordHash: try hasher.hash(password))
            }
        }
    }
}
