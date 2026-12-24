import SQLKit
import Testing
@testable import RivuletCore

/// Check the SQLite plans for unread listings and totals, including the covering
/// index used for counts. The 10k-entry fixture exercises pagination, relevance,
/// retention batches and a 250 ms read limit. `HeavyTests` covers 100k entries.
/// See `docs/performance.md` for process memory measurements.
@Suite struct LargeFeedTests {
    private let feeds = 100
    private let entries = 10_000

    /// The order a client listing reads, newest first, which is the order the hot path is used in.
    private let newestFirst = EntrySort(field: .publishedAt, direction: .descending)

    @Test func unreadTotalsUseACoveringIndexWithoutLookingUpEachFeed() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let query = EntryQuery(userID: 1, statuses: [.unread])
                let sql = EntryRepository.selectSQL(query, columns: "COUNT(*) AS count", paginate: false)
                let rows = try await RawSQL.sql(on: connection)
                    .raw(("EXPLAIN QUERY PLAN " as SQLQueryString) + sql).all()
                let plan = try rows.map { try $0.decode(column: "detail", as: String.self) }
                #expect(plan.contains { $0.contains("COVERING INDEX") })
                #expect(!plan.contains { $0.hasPrefix("SEARCH f ") })
            }
        }
    }

    @Test func theHotUnreadListingReadsThroughTheIndexTheSchemaNames() async throws {
        try await withMigratedStorage { _, storage in
            let corpus = try await Seeding.seed(on: storage, feeds: feeds, entries: entries)
            try await storage.withConnection { connection in
                let query = EntryQuery(userID: corpus.userID, statuses: [.unread], sort: newestFirst, limit: 50)
                let sql = EntryRepository.selectSQL(query, columns: "e.id", paginate: true)
                let rows = try await RawSQL.sql(on: connection)
                    .raw(("EXPLAIN QUERY PLAN " as SQLQueryString) + sql)
                    .all()
                let plan = rows.compactMap { row in
                    (try? row.decode(column: "detail", as: String.self)) ?? ""
                }
                let read = plan.joined(separator: " | ")
                #expect(read.contains("entries_user_status_published_idx"), "the plan the read answers: \(read)")
            }
        }
    }

    @Test func theReadAnswersThePageItIsGivenFromTheCorpus() async throws {
        try await withMigratedStorage { _, storage in
            let corpus = try await Seeding.seed(on: storage, feeds: feeds, entries: entries)
            try await storage.withConnection { connection in
                let repository = EntryRepository(connection)
                let query = EntryQuery(userID: corpus.userID, statuses: [.unread], sort: newestFirst, limit: 50)
                let page = try await repository.listIDs(query)
                #expect(page.count == 50)
                // The page is the head of the order it was given, not any 50 rows of the corpus.
                #expect(page.first == entries)
            }
        }
    }

    @Test func theRankedReadAnswersTheTopRowsInRelevanceOrderAtTheCorpusSize() async throws {
        try await withMigratedStorage { _, storage in
            let corpus = try await Seeding.seed(on: storage, feeds: feeds, entries: entries)
            try await storage.withConnection { connection in
                // Three rows the term can rank: the strongest match is not the newest, so the
                // requested order alone would answer a different row first.
                let strongest = try await seedEntry(connection, userID: corpus.userID, feedID: 1, hash: "strong",
                    title: "sparrow sparrow sparrow sparrow", content: "<p>plain</p>", publishedAt: 1_600_000_000)
                let middle = try await seedEntry(connection, userID: corpus.userID, feedID: 1, hash: "middle",
                    title: "sparrow", content: "<p>plain</p>", publishedAt: 1_600_000_001)
                let weakest = try await seedEntry(connection, userID: corpus.userID, feedID: 1, hash: "weak",
                    title: "title", content: "<p>sparrow</p>", publishedAt: 1_600_000_002)

                let query = EntryQuery(userID: corpus.userID, statuses: [.unread], search: "sparrow",
                    sort: newestFirst, limit: 3)
                #expect(try await EntryRepository(connection).listIDs(query) == [strongest, middle, weakest])
            }
        }
    }

    @Test func theRetentionPassTakesTheDocumentedBatchAndLeavesTheRestForTheNextRun() async throws {
        try await withMigratedStorage { _, storage in
            let corpus = try await Seeding.seed(on: storage, feeds: feeds, entries: entries)
            try await storage.withConnection { connection in
                // More rows past the documented age than the documented batch can take in one run.
                for index in 1...500 {
                    let old = Seeding.seedEpoch - 200 * 86_400
                    let id = try await seedEntry(connection, userID: corpus.userID, feedID: 1,
                        hash: "extra-\(index)", title: "Extra", publishedAt: old)
                    try await backdateCreatedAt(connection, id: id, createdAt: old)
                }
            }

            let archived = try await Retention().run(on: storage, now: Seeding.seedEpoch + 180 * 86_400)
            #expect(archived.unread == RetentionPolicy.default.batchSize)
            try await storage.withConnection { connection in
                let remaining = try await EntryRepository(connection)
                    .count(EntryQuery(userID: corpus.userID, statuses: [.unread]))
                #expect(remaining == 500, "the rows the batch left for the next run")
            }
        }
    }

    @Test func theReadPathStaysInsideTheDocumentedBoundForTheCorpus() async throws {
        try await withMigratedStorage { _, storage in
            let corpus = try await Seeding.seed(on: storage, feeds: feeds, entries: entries)
            try await storage.withConnection { connection in
                let repository = EntryRepository(connection)
                let started = ContinuousClock.now
                _ = try await repository.listIDs(EntryQuery(userID: corpus.userID, statuses: [.unread],
                    sort: newestFirst, limit: 50))
                _ = try await repository.listIDs(EntryQuery(userID: corpus.userID, statuses: [.unread],
                    search: "sparrow", sort: newestFirst, limit: 20))
                let elapsed = ContinuousClock.now - started
                // The bound is what the pin asserts; the number it measured is reported so
                // `docs/performance.md` records a measurement taken here rather than the bound. The
                // field the print names is the field the performance document and its run log read.
                print("read path at the reduced corpus: read_path=\(elapsed)")
                #expect(elapsed < .milliseconds(250), "the read path took \(elapsed)")
            }
        }
    }
}
