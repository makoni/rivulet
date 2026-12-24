import SQLKit
import Testing
@testable import RivuletCore

@Suite struct FeedPageTests {
    @Test func feedLookupSpansBatchesAndExcludesOtherAccounts() async throws {
        try await withMigratedStorage { _, storage in
            try await storage.withConnection { connection in
                let (user, category, first) = try await seedFeed(connection)
                let (_, _, other) = try await seedFeed(connection, username: "bob")
                try await sqlDatabase(connection).raw("""
                    WITH RECURSIVE numbers(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM numbers WHERE i<501)
                    INSERT INTO feeds (id, user_id, category_id, url, created_at, updated_at)
                    SELECT i+10, \(bind: user), \(bind: category), 'https://example.org/' || i, 1, 1
                    FROM numbers
                    """).run()
                let repository = FeedRepository(connection)
                let wanted = Set(11...511)
                let feeds = try await repository.feedsByID(userID: user, ids: wanted.union([other]))
                #expect(Set(feeds.keys) == wanted)
                #expect(feeds[first] == nil)
                #expect(try await repository.feedsByID(userID: user, ids: []).isEmpty)
            }
        }
    }
}
