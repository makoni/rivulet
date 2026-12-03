import Foundation
import Testing
import RivuletApp
@testable import RivuletCore

/// `rivulet reset-password` (`internal/cli/reset_password.go`): read the name and the password as
/// `askCredentials` does, find the row as `UserByUsername` does, apply `ValidateUserModification`
/// with only the password set — which is `validatePassword` — and store the new hash. The rule is
/// pinned by `UserValidationTests` and the hash by `BcryptHasherTests`; these pins are the command.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the stored hash is
/// the hash of the new trimmed password and no longer of the old one, which a patch that skips the
/// write, skips the trim or stores the input fails; the row is found whatever case the name is read
/// in, which a patch that compares the input as read fails; the write applies only the row that was
/// found, which a patch that drops the row condition fails on the other account's hash; the password
/// is the secure read and the name the plain one; a name with no row ends the run with the
/// reference's `user not found` and nothing written, which a patch that skips the guard fails; a
/// password the rule rejects ends the run with the old hash kept, which a patch that skips the rule
/// fails; the lookup runs before the rule, which a patch that ran the rule first fails; a password the
/// hasher refuses (over 72 bytes) ends the run before the write; and the write leaves the integration credentials on the row as they were, which a patch
/// that writes those columns fails.
///
/// What they cannot fail on: the wording of the rule's error, which is the port's own, so the pin
/// reads that the run failed; the reference's interactive-terminal check, which this port does not
/// have (see `CreateAdminTests`); and the prompts. Nothing here sleeps or polls.
@Suite struct ResetPasswordTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test func theNewHashVerifiesTheNewPasswordAndNotTheOldOne() async throws {
        try await withAccounts { database, storage, before in
            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["reset-password"], inputs: [" ALICE ", " new-secret "])
            #expect(!run.failed, "the run: \(run.output) \(String(describing: run.error))")
            #expect(run.output.contains("Password changed!"), "the reference's line: \(run.output)")
            #expect(run.secureReads == [false, true],
                "the name through the plain read, the password through the secure one")

            let after = try await storedAccounts(storage)
            let alice = try #require(after.first { $0.username == "alice" })
            let hasher = BcryptHasher()
            #expect(try hasher.verify("new-secret", hash: alice.passwordHash), "the new password")
            #expect(!(try hasher.verify(" new-secret ", hash: alice.passwordHash)),
                "the trimmed password is what was hashed")
            #expect(!(try hasher.verify("old-secret", hash: alice.passwordHash)),
                "the old password no longer verifies")
            #expect(alice.passwordHash.split(separator: "$").dropFirst().first == "10",
                "the reference cost: \(alice.passwordHash)")
            #expect(after.first { $0.username == "bob" } == before.first { $0.username == "bob" },
                "the other account's row is as it was")
        }
    }

    @Test func anUnknownNameIsAnErrorAndWritesNothing() async throws {
        try await withAccounts { database, storage, before in
            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["reset-password"], inputs: ["carol", "new-secret"])
            #expect(run.errorMessage == "user not found",
                "the reference's error: \(String(describing: run.error))")
            let after = try await storedAccounts(storage)
            #expect(!run.output.contains("Password changed!"), "no success line: \(run.output)")
            #expect(after == before, "nothing was written")
        }
    }

    @Test func aPasswordTheRuleRejectsKeepsTheOldHash() async throws {
        try await withAccounts { database, storage, before in
            // Five bytes: one short of the rule, and a value the hasher would accept.
            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["reset-password"], inputs: ["alice", "short"])
            #expect(run.failed, "the rule's failure is reported: \(run.output)")
            let after = try await storedAccounts(storage)
            #expect(!run.output.contains("Password changed!"), "no success line: \(run.output)")
            #expect(after == before, "the old hash is kept")
        }
    }

    @Test func theLookupRunsBeforeTheRule() async throws {
        try await withAccounts { database, storage, before in
            // A name with no row and a password the rule rejects: the reference looks the name up
            // first, so the run ends with the lookup's error, which a patch that ran the rule first
            // turns into the rule's.
            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["reset-password"], inputs: ["carol", "short"])
            #expect(run.errorMessage == "user not found",
                "the lookup's error, not the rule's: \(String(describing: run.error))")
            let after = try await storedAccounts(storage)
            #expect(after == before, "nothing was written")
        }
    }

    @Test func aPasswordTheHasherRefusesKeepsTheOldHash() async throws {
        try await withAccounts { database, storage, before in
            // Seventy-three bytes pass the length rule, and the hasher refuses them, as the
            // reference's `bcrypt.GenerateFromPassword` does: the run fails before the write.
            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["reset-password"], inputs: ["alice", String(repeating: "x", count: 73)])
            #expect(run.failed, "the hasher's refusal is reported: \(run.output)")
            #expect(!run.output.contains("Password changed!"), "no success line: \(run.output)")
            let after = try await storedAccounts(storage)
            #expect(after == before, "the old hash is kept")
        }
    }

    @Test func theIntegrationCredentialsAreNotTouched() async throws {
        try await withAccounts { database, storage, before in
            let run = await runAccountCommand(databasePath: database.path,
                arguments: ["reset-password"], inputs: ["alice", "new-secret"])
            #expect(!run.failed, "the run: \(run.output) \(String(describing: run.error))")

            let old = try #require(before.first { $0.username == "alice" })
            let new = try #require(try await storedAccounts(storage).first { $0.username == "alice" })
            #expect(new.passwordHash != old.passwordHash, "the control: the password was changed")
            #expect(new.feverUsername == old.feverUsername && new.feverToken == old.feverToken,
                "the Fever pair as it was: \(new)")
            #expect(new.googleReaderUsername == old.googleReaderUsername
                && new.googleReaderPasswordHash == old.googleReaderPasswordHash,
                "the Google Reader pair as it was: \(new)")
            #expect(new.feverToken != nil && new.googleReaderPasswordHash != nil,
                "the seed set both pairs, so the comparison reads values: \(new)")
        }
    }

    // MARK: - Setup

    /// Seeds alice, an admin with the old password and both integration pairs, and bob, a regular
    /// account with a password of his own, then hands the pins the rows as stored before the run.
    private func withAccounts(
        _ body: (TestDatabase, SQLiteStorage, [StoredAccount]) async throws -> Void
    ) async throws {
        try await withMigratedStorage { database, storage in
            let hasher = BcryptHasher()
            let aliceHash = try hasher.hash("old-secret")
            let bobHash = try hasher.hash("bob-secret")
            let readerHash = try hasher.hash("reader-secret")
            try await storage.withConnection { connection in
                let users = UserRepository(connection)
                let alice = try await users.create(username: "alice", passwordHash: aliceHash,
                    isAdmin: true)
                try await users.updateIntegration(alice, feverUsername: "alice-fever",
                    feverToken: "0123456789abcdef0123456789abcdef", googleReaderUsername: "alice-reader",
                    googleReaderPasswordHash: readerHash)
                _ = try await users.create(username: "bob", passwordHash: bobHash, isAdmin: false)
            }
            try await body(database, storage, try await storedAccounts(storage))
        }
    }
}
