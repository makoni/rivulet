import Foundation
import Testing
import RivuletApp
@testable import RivuletCore

/// `rivulet cleanup` as a run through the in-process console over a temp database: the retention pass
/// once, then exit (reference `internal/cli/cli.go` `-run-cleanup-tasks`, limited to the archive step
/// because this port has no web sessions to remove). The archive rules themselves are pinned as storage
/// rules by `RetentionTests`, so what is new here is the command's own surface: the settings it reads
/// from the environment, that it runs the pass at all, and the report it prints.
///
/// What these pins can fail on, each checked by patching the rule and reverting: pin 1 fails on a patch
/// that prints the counts without running the archive (the row it names is still in the table and no
/// tombstone was written), on a patch that swaps the two numbers in the report, and on a patch that
/// drops the star guard (the starred row is archived as well, so both the report and the row read go
/// red); pin 2 fails on a patch that reads the reference default instead of the environment value, and on
/// a patch that clamps a negative age to that default rather than reading it as the value that keeps the
/// status for a feed without an age of its own — pin 1 is the pin that can fail on a run that archives nothing, so the two pins together show
/// that the pass runs and that the value reaches it.
///
/// What these pins cannot fail on: the cadence, because this command makes one pass and no pin can show
/// that a loop is absent; `CLEANUP_FREQUENCY_HOURS`, which a single pass reads as nothing; the batch
/// size, which is the reference default here and is pinned as a storage rule; the wording of the report,
/// which is the port's own while what a pin reads is the counts; the migration flag, which no pin here
/// reads — the same gate is pinned by the other command suites; the atomicity of the delete with its
/// tombstone insert, which is the storage rule `RetentionTests` pin; and that the pass is global rather
/// than scoped to one user, which no pin here can show because this run seeds one user. Nothing here
/// sleeps or fetches.
@Suite struct CleanupCommandTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    // MARK: - Pins

    @Test func theCommandArchivesTheOldUnstarredEntriesAndReportsTheCounts() async throws {
        try await withMigratedStorage { database, storage in
            // Three rows the pass reads differently: one past the age, and the two controls for the star
            // guard and the age. A run that printed the counts without archiving anything would answer the
            // report here while leaving the row it named, so the pin reads the rows as well as the line.
            let ids = try await storage.withConnection { connection -> (old: Int, starred: Int, recent: Int) in
                let (userID, _, feedID) = try await seedFeed(connection)
                let old = try await seedEntry(connection, userID: userID, feedID: feedID,
                    hash: "old-read", status: .read)
                let starred = try await seedEntry(connection, userID: userID, feedID: feedID,
                    hash: "old-starred", status: .read, starred: true)
                let recent = try await seedEntry(connection, userID: userID, feedID: feedID,
                    hash: "recent-read", status: .read)
                for (id, daysAgo) in [(old, 61), (starred, 61), (recent, 10)] {
                    try await backdateCreatedAt(connection, id: id,
                        createdAt: nowInSeconds() - daysAgo * 86_400)
                }
                return (old, starred, recent)
            }

            let outcome = try await runCommand(databasePath: database.path, arguments: ["cleanup"])
            #expect(!outcome.failed, "the run: \(outcome.output)")
            #expect(outcome.output.contains("Archived 1 read and 0 unread entries."),
                "the report names the counts of the pass, read first: \(outcome.output)")

            try await storage.withConnection { connection in
                let entries = EntryRepository(connection)
                let archived = try await entries.fetch(id: ids.old)
                let starred = try await entries.fetch(id: ids.starred)
                let recent = try await entries.fetch(id: ids.recent)
                let tombstones = try await tombstoneCount(connection)
                #expect(archived == nil, "the old unstarred row is gone: \(outcome.output)")
                #expect(starred != nil, "starred rows are kept: \(outcome.output)")
                #expect(recent != nil, "the row inside the age is kept: \(outcome.output)")
                #expect(tombstones == 1, "the archived row left a tombstone: \(outcome.output)")
            }
        }
    }

    @Test func theCommandReadsTheArchiveSettings() async throws {
        try await withMigratedStorage { database, storage in
            // The same graph and the same age, with the read age read as the switch that skips that
            // status. Left at the reference default the run below archives the row, so what this pin reads
            // is the value rather than a pass that archives nothing.
            let old = try await storage.withConnection { connection -> Int in
                let (userID, _, feedID) = try await seedFeed(connection)
                let id = try await seedEntry(connection, userID: userID, feedID: feedID,
                    hash: "old-read", status: .read)
                try await backdateCreatedAt(connection, id: id, createdAt: nowInSeconds() - 61 * 86_400)
                return id
            }

            let outcome = try await runCommand(databasePath: database.path, arguments: ["cleanup"],
                environment: ["CLEANUP_ARCHIVE_READ_DAYS": "-1"])
            #expect(!outcome.failed, "the run: \(outcome.output)")
            #expect(outcome.output.contains("Archived 0 read and 0 unread entries."),
                "the pass skipped the status the value turned off: \(outcome.output)")

            try await storage.withConnection { connection in
                let kept = try await EntryRepository(connection).fetch(id: old)
                let tombstones = try await tombstoneCount(connection)
                #expect(kept != nil, "the row the pass did not archive: \(outcome.output)")
                #expect(tombstones == 0, "nothing was archived: \(outcome.output)")
            }
        }
    }
}
