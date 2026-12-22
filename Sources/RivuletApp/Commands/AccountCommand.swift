// Ported from Miniflux internal/cli/ask_credentials.go and internal/cli/create_admin.go
// (Apache-2.0); adapted for Swift/SQLite.

import ConsoleKit
import Foundation
import RivuletCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

/// What the account commands share: the storage they open, the console reads `askCredentials`
/// makes, the wording the port prints for a user rule, and the creation path `create-admin` and
/// `create-user` run with the admin flag as the only difference.
enum AccountCommand {
    /// Loads the configuration, opens the storage, runs the migrations when `RUN_MIGRATIONS` is on,
    /// as `serve` has them gated, then runs `body` and shuts the application down on both paths.
    ///
    /// - Parameters:
    ///   - environment: Environment variables used for configuration.
    ///   - body: The command's work on the prepared storage.
    static func withStorage(environment: [String: String],
        _ body: (SQLiteStorage) async throws -> Void) async throws {
        let config = try Config.load(environment: environment)
        LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)

        let rivulet = try await ApplicationFactory.makePrepared(config: config)
        do {
            try await body(rivulet.storage)
        } catch {
            try? await rivulet.shutdown()
            throw error
        }
        try await rivulet.shutdown()
    }

    /// `askCredentials`: the name as plain console input, then the password as the secure input,
    /// both trimmed.
    ///
    /// The reference refuses to read when the input is not a terminal; this port reads through the
    /// console seam, where a captured console has no terminal to test, so that check is not ported.
    /// The trim is Swift's `whitespaces` (the space separators and the tab), which is narrower than
    /// Go's `TrimSpace`: Go's also trims the carriage return, the line and form feeds, the vertical
    /// tab, `U+0085`, `U+2028` and `U+2029`. A console read returns one line without its ending, so
    /// only a name or password that carries one of those characters at an end reads differently. The
    /// prompt wording is the port's own.
    static func askCredentials(_ console: any Console) throws -> (username: String, password: String) {
        let username = try read(console, prompt: "Username: ", secure: false)
        let password = try read(console, prompt: "Password: ", secure: true)
        return (username, password)
    }

    /// `createAdminUser` with the admin flag as a parameter.
    ///
    /// The order is the reference's: the existence read first, so a name that already has a row is
    /// skipped whatever its characters are, then the rules, then the write. The hash is the
    /// hasher's at the reference cost, and the row is written with the default "All" category,
    /// which is the storage layer's rule. A rule failure ends the command with nothing written,
    /// which is what `printErrorAndExit` does there. The reference reports both outcomes through
    /// `slog`; `RivuletCore` has no logging layer, so the reports go to the console and their
    /// wording is the port's own.
    ///
    /// - Parameters:
    ///   - isAdmin: The flag the row is written with: `create-admin` sets it, `create-user` does not.
    ///   - username: The name as `askCredentials` read it.
    ///   - password: The password as `askCredentials` read it.
    ///   - storage: The prepared storage.
    ///   - console: The console the outcome is reported to.
    static func create(isAdmin: Bool, username: String, password: String,
        storage: SQLiteStorage, console: any Console) async throws {
        let hasher = BcryptHasher()
        try await storage.withConnection { connection in
            let users = UserRepository(connection)

            // The existence read runs before the rules, as the reference's create-admin has it, so
            // a stored name is skipped even when the rules would reject it.
            if try await users.userExists(username: username) {
                console.print("Skipping: a user named \(username) already exists.")
                return
            }

            if let rule = UserValidation.validateCreation(username: username,
                password: password, userExists: false) {
                throw CLIError(message(for: rule))
            }

            let user = try await users.create(username: username,
                passwordHash: try hasher.hash(password), isAdmin: isAdmin)
            console.print("Created \(isAdmin ? "admin user" : "user") \(user.username).")
        }
    }

    /// The wording the port prints for a rule; the reference's locale strings are not ported.
    static func message(for rule: UserValidationRule) -> String {
        switch rule {
        case .mandatoryFields:
            return "The username is required."
        case .alreadyExists:
            return "A user with that username already exists."
        case .invalidUsername:
            return "The username has a character the reference's class does not admit."
        case .passwordMinLength:
            return "The password must be at least \(UserValidation.passwordMinimumBytes) bytes."
        }
    }

    /// ConsoleKit's plain Terminal input traps on EOF. Let the command unwind and close
    /// its storage instead. Passwords still use the console's secure input path.
    static func read(_ console: any Console, prompt: String, secure: Bool) throws -> String {
        console.print(prompt, newLine: false)
        if !secure, console is Terminal {
            guard let line = readLine() else {
                throw CLIError("Unexpected end of input. Run this command in an interactive terminal.")
            }
            return line.trimmingCharacters(in: .whitespaces)
        }
        if secure, console is Terminal {
            // ConsoleKit treats failure to open the controlling terminal as a blank
            // password. A blank prompt can retain credentials and still commit other edits.
            guard isatty(STDIN_FILENO) == 1,
                let terminal = FileHandle(forUpdatingAtPath: "/dev/tty") else {
                throw CLIError("Secure input requires an interactive terminal.")
            }
            try terminal.close()
        }
        let input = console.input(isSecure: secure)
        // ConsoleKit reserves one byte of its 1024-byte buffer for the terminator.
        // A full buffer cannot distinguish an exact fit from a truncated credential.
        if secure && input.utf8.count >= 1023 {
            throw CLIError("Secure input exceeds 1022 bytes. No changes were saved.")
        }
        return input.trimmingCharacters(in: .whitespaces)
    }
}
