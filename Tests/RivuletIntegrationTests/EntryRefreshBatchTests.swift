import FluentKit
import SQLKit
import Testing
@testable import RivuletCore

@Suite struct EntryRefreshBatchTests {
    @Test func orderedRowsSkipTombstonesAndPreserveUserState() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withTransaction { connection in
                let (user, _, feed) = try await seedFeed(connection)
                let repository = EntryRepository(connection)
                let id = try await seedEntry(connection, userID: user, feedID: feed, hash: "h64",
                    title: "Outdated", publishedAt: 99, status: .read, starred: true)
                try await sqlDatabase(connection).raw("""
                    INSERT INTO entry_tombstones (feed_id, hash, deleted_at)
                    VALUES (\(bind: feed), 'h62', 1), (\(bind: feed), 'h65', 1)
                    """).run()
                let inputs = (0..<155).map { entryInput(hash: "h\($0)", content: "<b>word\($0)</b>") }
                let outcome = try await repository.mergeRefresh(userID: user, feedID: feed,
                    inputs: inputs, updateExisting: true)

                let expected = inputs.map(\.hash).filter { !["h62", "h64", "h65"].contains($0) }
                #expect(outcome.new == expected)
                #expect(outcome.updated == ["h64"])
                let rows = try await sqlDatabase(connection).raw("SELECT hash FROM entries ORDER BY id").all()
                let hashes = try rows.map { try $0.decode(column: "hash", as: String.self) }
                #expect(hashes == ["h64"] + expected)
                let stored = try #require(try await repository.fetch(id: id))
                #expect(stored.contentText == "word64")
                #expect(stored.status == .read)
                #expect(stored.starred)
                #expect(stored.publishedAt == 99)
                #expect(try await searchCount(connection, term: "word154") == 1)
                #expect(try await searchCount(connection, term: "outdated") == 0)
            }
        }
    }

    @Test(arguments: [true, false])
    func repeatedHashesFollowInputOrder(update: Bool) async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withTransaction { connection in
                let (user, _, feed) = try await seedFeed(connection)
                let repository = EntryRepository(connection)
                let first = try await repository.mergeRefresh(userID: user, feedID: feed, inputs: [
                    entryInput(hash: "repeat", title: "First"),
                    entryInput(hash: "repeat", title: "Second")
                ], updateExisting: update)
                #expect(first.new == ["repeat"])
                #expect(first.updated == (update ? ["repeat"] : []))

                let rows = try await repository.list(userID: user, feedID: feed, hashes: ["repeat"])
                #expect(rows.map(\.title) == [update ? "Second" : "First"])
            }
        }
    }

    @Test(arguments: [true, false])
    func missingEnclosuresAreRemovedOnlyWhenUpdating(update: Bool) async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withTransaction { connection in
                let (user, _, feed) = try await seedFeed(connection)
                let repository = EntryRepository(connection)
                let audio = EntryInput.Enclosure(url: "https://example.org/audio")
                let first = try await repository.mergeRefresh(userID: user, feedID: feed, inputs: [
                    entryInput(hash: "audio", enclosures: [audio])
                ], updateExisting: update)
                #expect(first.new == ["audio"])
                let second = try await repository.mergeRefresh(userID: user, feedID: feed, inputs: [
                    entryInput(hash: "audio"), entryInput(hash: "last")
                ], updateExisting: update)
                #expect(second.new == ["last"])
                #expect(second.updated == (update ? ["audio"] : []))
                let stored = try await repository.list(userID: user, feedID: feed, hashes: ["audio"])
                try #require(stored.count == 1)
                let id = try stored[0].requireID()
                #expect(try await repository.fetchEnclosures(entryID: id).count == (update ? 0 : 1))
            }
        }
    }

    @Test func laterFailureRollsBackEarlierBatches() async throws {
        try await withMigratedStorage { _, storage in
            let (user, _, feed) = try await storage.withConnection { try await seedFeed($0) }
            try await storage.withConnection { connection in
                try await sqlDatabase(connection).raw("""
                    CREATE TRIGGER reject_last BEFORE INSERT ON entries WHEN NEW.hash = 'h149'
                    BEGIN SELECT RAISE(ABORT, 'last row'); END
                    """).run()
            }
            do {
                try await storage.withTransaction { connection in
                    _ = try await EntryRepository(connection).mergeRefresh(userID: user, feedID: feed,
                        inputs: (0..<150).map { entryInput(hash: "h\($0)") }, updateExisting: true)
                }
                Issue.record("An insert in the last batch should have failed")
            } catch {
                #expect(String(describing: error).contains("last row"))
            }
            try await storage.withConnection { connection async throws -> Void in
                #expect(try await entryCount(connection) == 0)
                #expect(try await searchCount(connection, term: "hello") == 0)
            }
        }
    }
}
