import AsyncHTTPClient
import Fluent
import Foundation
import Glibc
import Testing
@testable import RivuletCore

@Suite struct ManualRefreshShutdownTests {
    @Test(.timeLimit(.minutes(1)))
    func stoppingDuringARestRefreshLeavesTheFeedDue() async throws {
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let held = StubFeedServer.Behavior(body: Data("pending".utf8), bodyGate: gate.stream)
        try await FetchTestSupport.withServer(behaviors: ["/feed": held]) { stub in
            let token = UUID().uuidString
            try await SpawnedProcess.withSpawnedProcess(
                env: ["FETCHER_ALLOW_PRIVATE_NETWORKS": "true"],
                args: { ["serve", "--port", "\($0)"] },
                prepare: { child in
                    try await withFile(child.databasePath) { storage in
                        try await storage.prepare()
                        try await storage.migrate()
                        let graph = try await seedGraph(storage, username: "test")
                        _ = try await seedRow(storage, graph, url: stub.url("/feed").absoluteString,
                            nextCheckAt: 1)
                        _ = try await storage.withConnection {
                            try await ApiKeyRepository($0).create(userID: graph.userID, token: token,
                                description: "test")
                        }
                    }
                }
            ) { child in
                let port = try await child.servePort()
                async let request: Void = refresh(port: port, token: token)
                try #require(await stub.waitForArrival(for: "/feed"))
                #expect(child.send(signal: SIGTERM))
                #expect(try await child.waitExit() == 0)
                await request
                try await withFile(child.databasePath) { storage in
                    let row = try await storage.withConnection { try await FeedRepository($0).fetch(id: 1) }
                    let feed = try #require(row)
                    #expect(feed.nextCheckAt == 1)
                    #expect(feed.parsingErrorCount == 0)
                    #expect(feed.fetchedAt == nil)
                }
            }
        }
    }

    private func refresh(port: Int, token: String) async {
        let url = "http://127.0.0.1:\(port)/v1/feeds/1/refresh"
        var request = HTTPClientRequest(url: url)
        request.method = .PUT
        request.headers.add(name: "X-Auth-Token", value: token)
        // The server can close the connection before returning an HTTP response.
        _ = try? await HTTPClient.shared.execute(request, timeout: .seconds(30))
    }

    private func withFile(_ path: String, _ body: (SQLiteStorage) async throws -> Void) async throws {
        try await withMigratedStorage { database, _ in
            let id = DatabaseID(string: "child")
            database.registerDriver(at: path, as: id)
            try await body(SQLiteStorage(database: database.app.db(id), path: path))
        }
    }
}
