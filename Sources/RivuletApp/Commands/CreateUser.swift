// The port's own command: the reference creates a regular account through its web UI or
// `POST /v1/users` (`internal/api/user_handlers.go`), with the rules
// `ValidateUserCreationWithPassword` reads (`internal/validator/user.go`). The path is
// `create-admin`'s (`internal/cli/create_admin.go`) with the admin flag off.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet create-user` — a regular account, then exit.
    ///
    /// The same run as `create-admin` with one difference, the admin flag the row is written with:
    /// the name as plain console input and the password as the secure input, both trimmed; the
    /// existence read first, so a stored name is skipped whatever its characters are, then the
    /// rules, then the write, with the hash at the reference cost and the default "All" category. A
    /// rule failure ends the command with nothing written. The reference's API answers a stored
    /// name with the rule's error rather than a skip; this command keeps `create-admin`'s skip,
    /// which `docs/parity.md` records. The migrations run when `RUN_MIGRATIONS` is on, as `serve`
    /// has them gated.
    struct CreateUser: AsyncCommand {
        struct Signature: CommandSignature {
            init() {}
        }

        let environment: [String: String]

        var help: String {
            "Creates a regular account and its default category, then exits."
        }

        func run(using context: CommandContext, signature: Signature) async throws {
            let console = context.console
            try await CommandRuntime.withStorage(environment: environment) { storage in
                let credentials = try AccountCommand.askCredentials(console)
                try await AccountCommand.create(isAdmin: false, username: credentials.username,
                    password: credentials.password, storage: storage, console: console)
            }
        }
    }
}
