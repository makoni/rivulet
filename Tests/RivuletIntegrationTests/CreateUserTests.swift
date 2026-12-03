import Foundation
import Testing
import RivuletApp
@testable import RivuletCore

/// `rivulet create-user`: the port's own command for a regular account. The reference creates one
/// through its web UI or `POST /v1/users` with the rules `ValidateUserCreationWithPassword` reads
/// (`internal/validator/user.go`); the command runs the path `create-admin` runs
/// (`internal/cli/create_admin.go`), with the admin flag off. The rules are pinned by
/// `UserValidationTests`, the hash by `BcryptHasherTests`, and the shared path's other rules — the
/// case-insensitive existence read, the migration gate — by `CreateAdminTests`; these pins are what
/// this command writes and the order its reads happen in.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the row is written
/// with the admin flag off, which a patch that passes it on fails; the name is stored as the
/// storage layer writes it and the stored value is the bcrypt hash at the reference cost of the
/// trimmed password, which a patch that skips the trim, stores the input, or hashes at Vapor's
/// default cost fails; the default "All" category is written with the row, which a patch that
/// creates the row alone fails; the password is the secure read and the name the plain one, which a
/// patch that reads both plainly fails; the existence read runs before the rules, which a patch
/// that validates first fails, because the pin seeds a name the character class rejects and only
/// the skip path ends that run without a failure; and a rule failure writes nothing, which a patch
/// that writes before the rules fails.
///
/// What they cannot fail on: the wording of the lines the run prints, which is the port's own, so
/// the pins read the name carried on the line; and the prompts. Nothing here sleeps or polls.
@Suite struct CreateUserTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test func theRowIsARegularAccountWithItsAllCategory() async throws {
        try await withMigratedStorage { database, storage in
            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["create-user"], inputs: [" Bob ", " secret "])
            #expect(!run.failed, "the run: \(run.output) \(String(describing: run.error))")

            let accounts = try await storedAccounts(storage)
            #expect(accounts.count == 1, "one row: \(accounts)")
            let user = try #require(accounts.first, "the row the command wrote")
            #expect(user.username == "bob", "the name as the storage layer writes it: \(user)")
            #expect(!user.isAdmin, "a regular account: \(user)")
            #expect(try BcryptHasher().verify("secret", hash: user.passwordHash),
                "the stored hash is the hash of the trimmed password: \(user)")
            #expect(!(try BcryptHasher().verify(" secret ", hash: user.passwordHash)),
                "not of the line as read: \(user)")
            #expect(user.passwordHash.split(separator: "$").dropFirst().first == "10",
                "the reference cost: \(user.passwordHash)")
            #expect(try await storedAccountCategories(storage)
                == [StoredAccountCategory(userID: user.id, title: "All")],
                "the default category written with the row")
            #expect(run.secureReads == [false, true],
                "the name through the plain read, the password through the secure one")
            #expect(run.output.contains("bob") && !run.output.contains("Bob"),
                "the run reports the name it stored: \(run.output)")
        }
    }

    @Test func anExistingNameIsSkippedBeforeTheRulesAreApplied() async throws {
        try await withMigratedStorage { database, storage in
            // A name the character class rejects, stored through SQL: only the skip path ends this
            // run without a failure, so a command that validated first fails the run.
            let seeded = try await insertAccount(storage, username: "bad name",
                passwordHash: "seed-hash", isAdmin: true)

            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["create-user"], inputs: ["bad name", "secret"])
            #expect(!run.failed, "the skip path, not a rule failure: \(run.output)")
            #expect(run.output.contains("bad name"), "the run names what it skipped: \(run.output)")

            let accounts = try await storedAccounts(storage)
            #expect(accounts.map(\.id) == [seeded], "nothing was written: \(accounts)")
            #expect(accounts.first?.passwordHash == "seed-hash", "the row was not rewritten")
            #expect(accounts.first?.isAdmin == true, "the stored flag was kept")
            #expect(try await storedAccountCategories(storage).isEmpty, "and no category was written")
        }
    }

    @Test func eachRuleFailureWritesNothing() async throws {
        // One input per rule, then a control that fails none and writes, so the pins cannot be
        // satisfied by a command that writes nothing at all.
        let failures: [(username: String, password: String)] = [
            ("", "secret"),          // the mandatory rule
            ("bad name", "secret"),  // the character class
            ("carol", "short"),      // the length rule
        ]
        try await withMigratedStorage { database, storage in
            for input in failures {
                let run = await runAccountCommand(databasePath: database.path,
                    arguments: ["create-user"], inputs: [input.username, input.password])
                let accounts = try await storedAccounts(storage)
                let categories = try await storedAccountCategories(storage)
                #expect(run.failed, "a rule failure is reported: \(input)")
                #expect(accounts.isEmpty, "no row for \(input): \(accounts)")
                #expect(categories.isEmpty, "no category for \(input): \(categories)")
            }

            let control = await runAccountCommand(databasePath: database.path,
                arguments: ["create-user"], inputs: ["carol", "secret"])
            let written = try await storedAccounts(storage).map(\.username)
            #expect(!control.failed, "the control: \(control.output)")
            #expect(written == ["carol"], "the control writes: \(written)")
        }
    }
}
