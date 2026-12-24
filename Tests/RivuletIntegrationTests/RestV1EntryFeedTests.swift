import SQLKit
import Testing
import Vapor
@testable import RivuletCore

@Suite struct RestV1EntryFeedTests: RestV1Suite {
    let token = "local-rest-test"

    init() {
        TestLogging.bootstrapOnce()
    }

    /// A bad field on a feed outside the requested page exposes a read of every subscription.
    @Test func entryReadsDecodeOnlyTheFeedsOnThePage() async throws {
        try await withServedApp { storage, app, base in
            let id = try await storage.withConnection { connection in
                let (user, category, feed) = try await seedFeed(connection)
                try await insertKey(connection, userID: user, token: token)
                let id = try await seedEntry(connection, userID: user, feedID: feed, hash: "first")
                let other = try await seedFeed(connection, userID: user, categoryID: category,
                    url: "https://example.org/other")
                try await seedEntry(connection, userID: user, feedID: other, hash: "second")
                try await sqlDatabase(connection).raw("""
                    UPDATE feeds SET check_interval = 'bad' WHERE id = \(bind: other)
                    """).run()
                return id
            }

            for path in ["/v1/entries/\(id)", "/v1/entries?order=id&direction=asc&limit=1"] {
                let response = try await request(app, base, method: .GET, path: path)
                #expect(response.status == .ok)
                #expect(try body(of: response).contains(#""hash":"first""#))
            }
        }
    }
}
