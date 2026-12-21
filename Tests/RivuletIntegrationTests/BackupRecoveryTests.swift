import Foundation
import Testing
@testable import RivuletCore

@Suite struct BackupRecoveryTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test
    func backupRequiresAFilePath() async throws {
        try await withMigratedStorage { _, storage in
            for path in [":memory:", "file:\(storage.path)-copy?mode=memory"] {
                await #expect(throws: (any Error).self) { try await storage.backup(to: path) }
            }
        }
    }

    @Test func failedVerificationPreservesPreviousSnapshotAndAllowsRetry() async throws {
        try await withMigratedStorage { database, storage in
            let target = database.directory.appendingPathComponent("previous.db")
            try await storage.backup(to: target.path)
            let previous = try Data(contentsOf: target)
            try await storage.withConnection { connection in
                let feed = try await seedFeed(connection)
                _ = try await seedEntry(connection, userID: feed.userID, feedID: feed.feedID,
                    hash: "recent", content: "<p>Searchable</p>")
            }
            let files = try FileManager.default.contentsOfDirectory(atPath: database.directory.path)
            let arguments = ["backup", "--force", "--verify", target.path]
            let check = RecordingVerifier(problems: ["failed check"])
            let failed = try await runCommand(databasePath: database.path, arguments: arguments, verifier: check)
            #expect(failed.failed)
            #expect(check.all().count == 1)
            #expect(try Data(contentsOf: target) == previous)
            #expect(try FileManager.default.contentsOfDirectory(atPath: database.directory.path).sorted() == files.sorted())

            let retry = try await runCommand(databasePath: database.path, arguments: arguments,
                verifier: SystemDatabaseVerifier())
            #expect(!retry.failed && retry.output.contains("Backup verified: \(target.path)"))
            #expect(try Data(contentsOf: target) != previous)
            let source = try await content(of: storage)
            #expect(try await content(at: target.path, on: database, as: "restored") == source)
        }
    }

    @Test(arguments: ["-wal", "-shm", "-journal"])
    func refusesDestinationWithSidecar(suffix: String) async throws {
        try await withMigratedStorage { database, storage in
            let target = database.directory.appendingPathComponent("saved.db")
            let sidecar = URL(fileURLWithPath: target.path + suffix)
            try Data("keep".utf8).write(to: sidecar)
            let fresh = try await runCommand(databasePath: storage.path, arguments: ["backup", target.path])
            #expect(fresh.failed)
            #expect(!FileManager.default.fileExists(atPath: target.path))
            try Data("previous".utf8).write(to: target)
            let forced = try await runCommand(databasePath: storage.path, arguments: ["backup", "--force", target.path])
            #expect(forced.failed)
            #expect(try Data(contentsOf: target) == Data("previous".utf8))
            #expect(try Data(contentsOf: sidecar) == Data("keep".utf8))
        }
    }

    @Test(arguments: [false, true])
    func missingOrEmptySourceCannotReplaceExistingBackup(emptyFile: Bool) async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let path = directory.path("missing.db")
        if emptyFile { try Data().write(to: URL(fileURLWithPath: path)) }
        let target = URL(fileURLWithPath: directory.path("previous.db"))
        try Data("previous".utf8).write(to: target)
        let outcome = try await runCommand(databasePath: path, arguments: ["backup", "--force", target.path])
        #expect(outcome.failed)
        if emptyFile {
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)).isEmpty)
        } else {
            #expect(!FileManager.default.fileExists(atPath: path))
        }
        #expect(try Data(contentsOf: target) == Data("previous".utf8))
    }

    @Test func databaseURICannotBypassLiveJournalProtection() async throws {
        try await withMigratedStorage { database, storage in
            let source = database.directory.appendingPathComponent("source.db")
            try await storage.backup(to: source.path)
            let original = try Data(contentsOf: source)
            let journal = source.path + "-journal"
            let outcome = try await runCommand(databasePath: "file:" + source.path,
                arguments: ["backup", "--force", journal])
            #expect(outcome.failed)
            #expect(!FileManager.default.fileExists(atPath: journal))
            #expect(try Data(contentsOf: source) == original)
        }
    }

    @Test func verificationRejectsMissingAndEmptyFiles() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let path = directory.path("snapshot.db")
        let verifier = SystemDatabaseVerifier()
        await #expect(throws: StorageError.self) { try await verifier.problems(at: path) }
        #expect(!FileManager.default.fileExists(atPath: path))
        try Data().write(to: URL(fileURLWithPath: path))
        await #expect(throws: StorageError.self) { try await verifier.problems(at: path) }
    }

    @Test(arguments: ["index", "foreign key"])
    func verificationDetectsLogicalDamageEvenWhenQuickCheckPasses(damage: String) async throws {
        try await withMigratedStorage { database, storage in
            let previous = database.directory.appendingPathComponent("previous.db")
            try await storage.backup(to: previous.path)
            let original = try Data(contentsOf: previous)
            try await storage.withConnection { connection in
                let feed = try await seedFeed(connection)
                _ = try await seedEntry(connection, userID: feed.userID, feedID: feed.feedID,
                    hash: "entry", content: "<p>Searchable</p>")
                if damage == "index" {
                    try await RawSQL.run("INSERT INTO entries_fts(entries_fts) VALUES('delete-all')", on: connection)
                } else {
                    try await RawSQL.run("PRAGMA foreign_keys = OFF", on: connection)
                    try await RawSQL.run("UPDATE entries SET feed_id = -1", on: connection)
                    try await RawSQL.run("PRAGMA foreign_keys = ON", on: connection)
                }
            }
            try await storage.quickCheck()
            let target = database.directory.appendingPathComponent("snapshot.db")
            let outcome = try await runCommand(databasePath: database.path,
                arguments: ["backup", "--verify", target.path], verifier: SystemDatabaseVerifier())
            #expect(outcome.failed)
            #expect(!outcome.output.contains("Backup verified"))
            #expect(FileManager.default.fileExists(atPath: target.path))

            let forced = try await runCommand(databasePath: database.path,
                arguments: ["backup", "--force", "--verify", previous.path], verifier: SystemDatabaseVerifier())
            #expect(forced.failed)
            #expect(try Data(contentsOf: previous) == original)
        }
    }
}
