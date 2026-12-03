// The port's own command over Miniflux internal/storage/user.go `RemoveUser` (Apache-2.0); adapted
// for Swift/SQLite. The reference reaches that statement through its web UI and
// `DELETE /v1/users/{userID}`; what is ported is the statement and the schema's cascades it relies on.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet remove-user <name>` — one account and every row it owns away, then exit.
    ///
    /// The name is read as the account lookup reads it, lowercased, and a name with no row ends the
    /// run with `user not found` and nothing removed. Otherwise the row is deleted, and the schema's
    /// cascades take its categories, feeds, entries with their attachments, tombstones and search
    /// rows, API keys and integration settings with it, which `RemoveUserTests` pins against the
    /// tables. There is no confirmation prompt, as the feed command `remove` has none, and no rule
    /// beyond the lookup: the reference's handlers refuse only the signed-in account removing itself,
    /// which a command line has no session for. The migrations run when `RUN_MIGRATIONS` is on, as
    /// `serve` has them gated.
    struct RemoveUser: AsyncCommand {
        struct Signature: CommandSignature {
            @Argument(name: "name", help: "Account to remove")
            var name: String

            init() {}
        }

        let environment: [String: String]

        var help: String {
            "Removes one account and every row it owns, then exits."
        }

        func run(using context: CommandContext, signature: Signature) async throws {
            let console = context.console
            let name = signature.name
            try await AccountCommand.withStorage(environment: environment) { storage in
                let removed = try await storage.withConnection { connection in
                    let users = UserRepository(connection)
                    guard let user = try await users.fetch(username: name), let userID = user.id else {
                        throw CLIError("user not found")
                    }
                    try await users.delete(id: userID)
                    return user.username
                }
                console.print("Removed user \(removed).")
            }
        }
    }
}
