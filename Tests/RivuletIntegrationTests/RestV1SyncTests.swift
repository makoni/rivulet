// Ported from Miniflux internal/api/api_integration_test.go (Apache-2.0); adapted for Swift/SQLite.
import SQLKit
import Testing
import Vapor
@testable import RivuletCore

@Suite struct RestV1SyncTests: RestV1Suite {
    let token = "sync-client"

    init() {
        TestLogging.bootstrapOnce()
    }

    private struct Page: Decodable {
        struct Item: Decodable {
            let id: Int
            let status: String
            let starred: Bool
        }

        let total: Int
        let entries: [Item]
    }

    private func page(_ app: Application, _ base: String, _ path: String) async throws -> Page {
        let response = try await request(app, base, method: .GET, path: path)
        try #require(response.status == .ok)
        return try response.content.decode(Page.self)
    }

    // TestGetAllEntriesEndpointWithFilter, including search and an offset beyond the last match.
    @Test func filtersConstrainBothRowsAndTotalBeforePagination() async throws {
        try await withServedApp { storage, app, base in
            let (category, feed, ids) = try await storage.withConnection { connection in
                let (user, category, feed) = try await seedFeed(connection)
                try await insertKey(connection, userID: user, token: token)
                var ids: [Int] = []
                for (index, title) in ["Old", "Release 2.0.8", "New"].enumerated() {
                    let id = try await seedEntry(connection, userID: user, feedID: feed,
                        hash: title, title: title, publishedAt: 100 + index)
                    // Deliberately reverse the order of publication and modification.
                    try await sqlDatabase(connection).raw("""
                        UPDATE entries SET updated_at = \(bind: 202 - index) WHERE id = \(bind: id)
                        """).run()
                    ids.append(id)
                }
                return (category, feed, ids)
            }

            for (filter, expected) in [
                ("before_entry_id=\(ids[1])", [ids[0]]), ("after_entry_id=\(ids[1])", [ids[2]]),
                ("before=101", [ids[0]]), ("after=101", [ids[2]]),
                ("published_before=101", [ids[0]]), ("published_after=101", [ids[2]]),
                ("before=101&published_before=102", [ids[0]]),
                ("after=100&published_after=101", [ids[2]]),
                ("changed_before=201", [ids[2]]), ("changed_after=201", [ids[0]]),
                ("search=2.0.8", [ids[1]]), ("search=Release&after=101", []),
                ("after_entry_id=-1&before=0&changed_before=bad&changed_after=9223372036854775808", ids),
            ] {
                let result = try await page(app, base, "/v1/entries?" + filter)
                #expect(result.entries.map(\.id) == expected, "\(filter)")
                #expect(result.total == expected.count, "\(filter)")
            }

            for prefix in ["/v1", "/v1/feeds/\(feed)", "/v1/categories/\(category)"] {
                let path = prefix + "/entries?changed_after=200&order=published_at&direction=desc&limit=1"
                for (offset, expected) in [[ids[1]], [ids[0]], []].enumerated() {
                    let result = try await page(app, base, path + "&offset=\(offset)")
                    #expect(result.total == 2)
                    #expect(result.entries.map(\.id) == expected)
                }
            }
        }
    }

    @Test func pathErrorsPrecedeBodyErrorsAndKeepRESTHeaders() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let id = try await seedUser(connection)
                try await insertKey(connection, userID: id, token: token)
            }
            for (path, message) in [
                ("feeds/0", "invalid feed ID"), ("categories/bad", "invalid category ID"),
                ("feeds/99", "unexpectedEnd"), ("categories/99", "resource not found"),
            ] {
                let response = try await request(app, base, method: .PUT, path: "/v1/" + path, body: "{")
                #expect(response.status == (path == "categories/99" ? .notFound : .badRequest))
                #expect(try body(of: response) == #"{"error_message":"\#(message)"}"#)
                #expect(response.headers.first(name: "Access-Control-Allow-Origin") == "*")
                #expect(response.headers.first(name: "WWW-Authenticate") == nil)
            }
        }
    }

    @Test func repeatedRESTUpdatesSetTheFlagWhileFeverAndBookmarksToggleIt() async throws {
        try await withJourney { run in
            try await run.storage.withConnection { connection in
                try await insertKey(connection, userID: run.user.id, token: token)
            }
            let id = try #require(run.entryIDs["Entry one"])
            for _ in 0..<2 {
                let update = try await request(run.app, run.base, method: .PUT, path: "/v1/entries",
                    body: #"{"entry_ids":[\#(id)],"starred":true}"#)
                #expect(update.status == .noContent)
            }
            func starred() async throws -> Bool {
                let response = try await request(run.app, run.base, method: .GET, path: "/v1/entries/\(id)")
                try #require(response.status == .ok)
                return try response.content.decode(Page.Item.self).starred
            }
            #expect(try await starred())
            let saved = try await run.fever.postParts("mark=item&api_key=" + run.user.feverToken,
                [("id", String(id)), ("as", "saved")])
            #expect(saved.status == .ok)
            #expect(try await !starred())
            let bookmark = try await request(run.app, run.base, method: .PUT, path: "/v1/entries/\(id)/bookmark")
            #expect(bookmark.status == .noContent)
            #expect(try await starred())
        }
    }

    @Test func incrementalSyncSeesChangesFromOtherClients() async throws {
        try await withJourney { run in
            try await run.storage.withConnection { connection in
                try await insertKey(connection, userID: run.user.id, token: token)
                try await sqlDatabase(connection).raw("UPDATE entries SET updated_at = 100").run()
            }
            // Each writer must advance its own row's changed_at to appear in the next page.
            let starredID = try #require(run.entryIDs["Entry one"])
            let readID = try #require(run.entryIDs["Entry two"])
            let path = "/v1/entries?changed_after=100"
            let initial = try await page(run.app, run.base, path)
            #expect(initial.total == 0)

            let googleToken = GoogleReaderToken.derive(username: run.user.googleName,
                storedHash: run.user.storedHash)
            for _ in 0..<2 {
                let edit = try await run.google.post("/reader/api/0/edit-tag", form: [
                    "T": googleToken, "i": String(starredID), "a": "user/-/state/com.google/starred"])
                #expect(edit.status == .ok)
                let mark = try await run.fever.postParts("mark=item&api_key=" + run.user.feverToken,
                    [("id", String(readID)), ("as", "read")])
                #expect(mark.status == .ok)
            }
            let changes = try await page(run.app, run.base, path)
            #expect(changes.total == 2)
            #expect(Set(changes.entries.map(\.id)) == [starredID, readID])
            let starred = try #require(changes.entries.first { $0.id == starredID })
            #expect(starred.starred)
            #expect(starred.status == "unread")
            let read = try #require(changes.entries.first { $0.id == readID })
            #expect(read.status == "read")
            #expect(!read.starred)

            let reset = try await request(run.app, run.base, method: .PUT, path: "/v1/entries",
                body: #"{"entry_ids":[\#(starredID),\#(readID)],"status":"unread","starred":false}"#)
            #expect(reset.status == .noContent)
            let saved = try await run.fever.get("saved_item_ids&api_key=" + run.user.feverToken)
            #expect(run.fever.body(of: saved).contains(#""saved_item_ids":"""#))
            let unread = try await run.google.get("/reader/api/0/stream/items/ids?output=json"
                + "&s=user/-/state/com.google/reading-list&xt=user/-/state/com.google/read",
                header: "GoogleLogin auth=" + googleToken)
            #expect(try run.google.body(of: unread).contains(#"{"id":"\#(readID)"}"#))
        }
    }
}
