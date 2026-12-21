// Ported from Miniflux internal/cli/create_admin.go (Apache-2.0); adapted for Swift/SQLite.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet create-admin` — the first account, then exit.
    ///
    /// Reads the username as plain console input and the password as the secure input, and trims
    /// both before using them, which is what `askCredentials` does. Two things the reference does
    /// here are not ported: the check that the input is an interactive terminal, because this port
    /// reads through the console seam where a captured console has no terminal to test, and the
    /// environment path (`ADMIN_USERNAME` and `ADMIN_PASSWORD` with `CREATE_ADMIN`).
    ///
    /// The path is `AccountCommand.create` with the admin flag on, which `create-user` runs with it
    /// off: the existence read first, so a name that already has a row is skipped whatever its
    /// characters are, then the rules, then the write, with the hash at the reference cost and the
    /// default "All" category. A validation failure ends the command with nothing written, which is
    /// what `printErrorAndExit` does there. The reports go to the console and their wording is the
    /// port's own — `CreateAdminTests` reads the outcome and the name carried on the line, not the
    /// sentence. The migrations run when `RUN_MIGRATIONS` is on, as `serve` has them gated.
    struct CreateAdmin: AsyncCommand {
        struct Signature: CommandSignature {
            init() {}
        }

        let environment: [String: String]

        var help: String {
            "Creates the admin account and its default category, then exits."
        }

        func run(using context: CommandContext, signature: Signature) async throws {
            let console = context.console
            try await AccountCommand.withStorage(environment: environment) { storage in
                let credentials = try AccountCommand.askCredentials(console)
                try await AccountCommand.create(isAdmin: true, username: credentials.username,
                    password: credentials.password, storage: storage, console: console)
            }
        }
    }
}
