import Fluent
import Foundation
import Logging
import SQLKit
import Testing
@testable import RivuletCore

@Suite(.timeLimit(.minutes(1))) struct ConcurrentRefreshTests {
    private let clock = FixedClock(now: 1_700_000_000)

    @Test(arguments: ["/feed", "/article", "/favicon.ico"])
    func networkWaitsLeaveTheWriterFree(path: String) async throws {
        try await withFeed { server, storage, other, userID, feedID, pipeline in
            let gate = AsyncStream<Void>.makeStream()
            let xml = rss([("Body", server.url("/article").absoluteString)])
            server.setBehavior("/feed", .init(body: Data(xml.utf8),
                bodyGate: path == "/feed" ? gate.stream : nil))
            if path != "/feed" {
                server.setBehavior(path, .init(body: Data("held".utf8), bodyGate: gate.stream))
            }
            try await storage.withConnection { connection in
                try await sqlDatabase(connection).raw("UPDATE feeds SET crawler = 1").run()
            }

            async let result = pipeline.refresh(userID: userID, feedID: feedID)
            defer { gate.continuation.finish() }
            try #require(await server.waitForArrival(for: path))
            try await other.withConnection { connection in
                let sql = try sqlDatabase(connection)
                try await sql.raw("PRAGMA busy_timeout = 0").run()
                try await sql.raw("UPDATE feeds SET title = 'Edited'").run()
                #expect(try await sql.raw("SELECT id FROM entries").all().isEmpty)
            }
            gate.continuation.finish()
            let outcome = try await result
            #expect(outcome.newEntryHashes.count == 1)
            let feed = try await other.withConnection { try await FeedRepository($0).fetch(id: feedID) }
            #expect(feed?.title == "Edited")
        }
    }

    @Test func cancellingARequestDoesNotPenalizeTheFeed() async throws {
        try await withFeed { server, storage, _, userID, feedID, pipeline in
            let gate = AsyncStream<Void>.makeStream()
            defer { gate.continuation.finish() }
            server.setBehavior("/feed", .init(body: Data("held".utf8), bodyGate: gate.stream))
            let task = Task { try await pipeline.refresh(userID: userID, feedID: feedID) }
            try #require(await server.waitForArrival(for: "/feed"))
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            let row = try await storage.withConnection { try await FeedRepository($0).fetch(id: feedID) }
            #expect(row?.fetchedAt == nil)
            #expect(row?.parsingErrorCount == 0)
            #expect(row?.nextCheckAt == 1)
        }
    }

    @Test func overlappingRefreshesKeepTheFirstCommitAndNotifyOncePerNewEntry() async throws {
        try await withFeed { server, storage, other, userID, feedID, pipeline in
            let gate = AsyncStream<Void>.makeStream()
            let url = server.url("/article").absoluteString
            let old = rss([("Old", url), ("Only in the delayed reply", url + "/2")])
            server.setBehavior("/feed", .init(status: 302, headers: ["Location": "/held"]))
            server.setBehavior("/held", .init(body: Data(old.utf8), bodyGate: gate.stream))
            let scheduler = Scheduler(storage: storage, clock: clock, options: .defaults, runner: pipeline)
            async let batch = scheduler.tick()
            defer { gate.continuation.finish() }
            try #require(await server.waitForArrival(for: "/held"))

            let fresh = rss([("Fresh", url)])
            server.setBehavior("/feed", .init(body: Data(fresh.utf8)))
            let first = try await pipeline.run(userID: userID, feedID: feedID)
            try #require(first.newEntryHashes.count == 1)
            try #require(await receivedBodies(from: server, path: "/hook", expecting: 1).count == 1)
            gate.continuation.finish()
            let outcomes = try await batch
            try #require(outcomes.count == 1)
            guard case .refreshed = outcomes[0] else {
                Issue.record("The delayed job failed: \(outcomes)")
                return
            }
            let bodies = await receivedBodies(from: server, path: "/hook", expecting: 2)
            #expect(bodies.count == 2)
            try await other.withConnection { connection in
                let rows = try await sqlDatabase(connection).raw("SELECT hash, content FROM entries").all()
                #expect(rows.count == 2)
                for row in rows {
                    let hash = try row.decode(column: "hash", as: String.self)
                    let content = try row.decode(column: "content", as: String.self)
                    #expect(content.contains(hash == first.newEntryHashes[0] ? "Fresh" : "Only in the delayed reply"))
                    #expect(bodies.filter { $0.contains(hash) }.count == 1)
                }
            }
        }
    }

    @Test func aLateForcedRefreshCannotReplaceANewerCommit() async throws {
        try await withFeed { server, _, other, userID, feedID, pipeline in
            let gate = AsyncStream<Void>.makeStream()
            defer { gate.continuation.finish() }
            let url = server.url("/same").absoluteString
            let old = rss([("Old", url)])
            server.setBehavior("/feed", .init(status: 302, headers: ["Location": "/held"]))
            server.setBehavior("/held", .init(headers: ["ETag": "old"], body: Data(old.utf8),
                bodyGate: gate.stream))
            async let delayed = pipeline.refresh(userID: userID, feedID: feedID, forceRefresh: true)
            try #require(await server.waitForArrival(for: "/held"))
            let new = rss([("New", url)])
            server.setBehavior("/feed", .init(headers: ["ETag": "new"], body: Data(new.utf8)))
            let winner = try await pipeline.run(userID: userID, feedID: feedID)
            try #require(winner.newEntryHashes.count == 1)
            gate.continuation.finish()
            let late = try await delayed
            #expect(late.newEntryHashes.isEmpty)
            #expect(late.updatedEntryHashes.isEmpty)
            try await other.withConnection { connection in
                let feed = try await FeedRepository(connection).fetch(userID: userID, id: feedID)
                #expect(feed?.etag == "new")
                let rows = try await EntryRepository(connection).list(EntryQuery(userID: userID))
                #expect(rows.first?.content.contains("New") == true)
            }
        }
    }

    @Test func lateFailureCannotReplaceTheSuccessfulSchedule() async throws {
        try await withFeed { server, _, other, userID, feedID, pipeline in
            let gate = AsyncStream<Void>.makeStream()
            server.setBehavior("/feed", .init(status: 302, headers: ["Location": "/held"]))
            server.setBehavior("/held", .init(status: 429, headers: ["Retry-After": "7200"],
                body: Data("later".utf8), bodyGate: gate.stream))
            let task = Task { try await pipeline.run(userID: userID, feedID: feedID) }
            defer { gate.continuation.finish() }
            try #require(await server.waitForArrival(for: "/held"))
            server.setBehavior("/feed", .init(status: 304))
            let winner = try await pipeline.run(userID: userID, feedID: feedID)
            gate.continuation.finish()
            await #expect(throws: FetchError.status(429)) { try await task.value }
            let row = try await other.withConnection { try await FeedRepository($0).fetch(id: feedID) }
            #expect(row?.nextCheckAt == winner.nextCheckAt)
            #expect(row?.parsingErrorCount == 0)
            #expect(row?.refreshRevision == 1)
        }
    }

    @Test func aChangedSubscriptionCannotReceiveThePreviousURLsEntries() async throws {
        try await withFeed { server, _, other, userID, feedID, pipeline in
            let gate = AsyncStream<Void>.makeStream()
            let xml = rss([("Old source", server.url("/article").absoluteString)])
            server.setBehavior("/feed", .init(body: Data(xml.utf8), bodyGate: gate.stream))
            async let refresh = pipeline.run(userID: userID, feedID: feedID)
            defer { gate.continuation.finish() }
            try #require(await server.waitForArrival(for: "/feed"))
            try await other.withConnection {
                try await sqlDatabase($0).raw("UPDATE feeds SET url = 'https://example.test/new'").run()
            }
            gate.continuation.finish()
            do {
                _ = try await refresh
                Issue.record("A result for a replaced feed must fail")
            } catch {
                #expect(error is RefreshPipeline.FeedSettingsChanged)
            }
            try await other.withConnection { connection async throws in
                #expect(try await sqlDatabase(connection).raw("SELECT id FROM entries").all().isEmpty)
                #expect(try await FeedRepository(connection).fetch(id: feedID)?.fetchedAt == nil)
            }
        }
    }

    @Test func failedCommitRollsBackTheWholeBatchAndRetrySendsOneWebhook() async throws {
        try await withFeed { server, storage, other, userID, feedID, pipeline in
            let xml = rss([("First", "https://example.test/a"), ("Second", "https://example.test/b")])
            server.setBehavior("/feed", .init(body: Data(xml.utf8)))
            try await storage.withConnection {
                try await sqlDatabase($0).raw("""
                    CREATE TRIGGER reject_stamp BEFORE UPDATE OF fetched_at ON feeds
                    BEGIN SELECT RAISE(ABORT, 'reject refresh'); END
                    """).run()
            }
            do {
                _ = try await pipeline.run(userID: userID, feedID: feedID)
                Issue.record("The simulated failure did not abort the refresh")
            } catch {
                #expect(String(describing: error).contains("reject refresh"))
            }
            try await other.withConnection { connection in
                let sql = try sqlDatabase(connection)
                #expect(try await sql.raw("SELECT id FROM entries").all().isEmpty)
                #expect(try await FeedRepository(connection).fetch(id: feedID)?.refreshRevision == 0)
                try await sql.raw("DROP TRIGGER reject_stamp").run()
            }
            #expect(await arrivalCount(from: server, path: "/hook") == 0)
            let retry = try await pipeline.run(userID: userID, feedID: feedID)
            #expect(retry.newEntryHashes.count == 2)
            let bodies = await receivedBodies(from: server, path: "/hook", expecting: 1)
            #expect(bodies.count == 1)
            for hash in retry.newEntryHashes {
                #expect(bodies.first?.contains(hash) == true)
            }
            let repeatRun = try await pipeline.run(userID: userID, feedID: feedID)
            #expect(repeatRun.newEntryHashes.isEmpty)
            #expect(repeatRun.updatedEntryHashes.count == 2)
            #expect(await arrivalCount(from: server, path: "/hook") == 1)
        }
    }

    @Test(arguments: ["INSERT ON icons", "UPDATE OF icon_id ON feeds"])
    func sqliteRollbackDuringIconWriteLeavesTheBatchDue(statement: String) async throws {
        try await withFeed { server, storage, other, userID, feedID, pipeline in
            let xml = rss([("First", "https://example.test/a"), ("Second", "https://example.test/b")])
            server.setBehavior("/feed", .init(headers: ["ETag": "\"new\""], body: Data(xml.utf8)))
            server.setBehavior("/favicon.ico", .init(headers: ["Content-Type": "image/png"],
                body: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
            try await storage.withConnection {
                try await sqlDatabase($0).raw("""
                    CREATE TRIGGER reject_icon BEFORE \(unsafeRaw: statement)
                    BEGIN SELECT RAISE(ROLLBACK, 'icon failure'); END
                    """).run()
            }
            do {
                _ = try await pipeline.run(userID: userID, feedID: feedID)
                Issue.record("The icon write should have aborted the transaction")
            } catch {
                #expect(String(describing: error).contains("icon failure"))
            }
            try await other.withConnection { connection in
                let sql = try sqlDatabase(connection)
                #expect(try await sql.raw("SELECT id FROM entries").all().isEmpty)
                #expect(try await sql.raw("SELECT id FROM icons").all().isEmpty)
                let feed = try await FeedRepository(connection).fetch(id: feedID)
                #expect(feed?.refreshRevision == 0)
                #expect(feed?.nextCheckAt == 1)
                #expect(feed?.etag == "")
                try await sql.raw("DROP TRIGGER reject_icon").run()
            }
            #expect(await arrivalCount(from: server, path: "/hook") == 0)
            let retry = try await pipeline.run(userID: userID, feedID: feedID)
            #expect(retry.newEntryHashes.count == 2)
            let updated = try await other.withConnection { try await FeedRepository($0).fetch(id: feedID) }
            #expect(updated?.iconID != nil)
            #expect(updated?.etag == "\"new\"")
            #expect(updated?.refreshRevision == 1)
        }
    }

    @Test func cleanupDuringARefreshPreventsReinsertion() async throws {
        try await withFeed { server, _, other, userID, feedID, pipeline in
            let xml = Data(rss([("Story", "https://example.test/old")]).utf8)
            server.setBehavior("/feed", .init(body: xml))
            let first = try await pipeline.run(userID: userID, feedID: feedID)
            try #require(first.newEntryHashes.count == 1)
            try #require(await receivedBodies(from: server, path: "/hook", expecting: 1).count == 1)
            try await other.withConnection {
                try await sqlDatabase($0).raw("UPDATE entries SET created_at = 1, status = 'read'").run()
            }
            let gate = AsyncStream<Void>.makeStream()
            server.setBehavior("/feed", .init(status: 302, headers: ["Location": "/held"]))
            server.setBehavior("/held", .init(body: xml, bodyGate: gate.stream))
            async let refresh = pipeline.run(userID: userID, feedID: feedID)
            defer { gate.continuation.finish() }
            try #require(await server.waitForArrival(for: "/held"))
            let counts = try await Retention().run(on: other, now: clock.now())
            #expect(counts.read == 1)
            gate.continuation.finish()
            let outcome = try await refresh
            #expect(outcome.newEntryHashes.isEmpty)
            #expect(outcome.updatedEntryHashes.isEmpty)
            try await other.withConnection { connection async throws in
                #expect(try await tombstoneCount(connection) == 1)
                #expect(try await sqlDatabase(connection).raw("SELECT id FROM entries").all().isEmpty)
            }
            #expect(await arrivalCount(from: server, path: "/hook") == 1)
        }
    }

    private func withFeed(_ body: (StubFeedServer, SQLiteStorage, SQLiteStorage, Int, Int,
        RefreshPipeline) async throws -> Void) async throws {
        let options = FetchTestSupport.options()
        try await withMigratedStorage { database, storage in
            let id = DatabaseID(string: "other")
            database.registerDriver(at: storage.path, as: id)
            let other = SQLiteStorage(database: database.app.db(id), path: storage.path)
            try await other.prepare()
            try await FetchTestSupport.withServer(behaviors: ["/hook": .init()]) { server in
                let graph = try await seedGraph(storage, username: "reader")
                let feedID = try await seedRow(storage, graph, url: server.url("/feed").absoluteString,
                    nextCheckAt: 1)
                try await storage.withConnection { connection in
                    try await sqlDatabase(connection).raw("""
                        UPDATE feeds SET site_url = \(bind: server.url("/").absoluteString)
                        """).run()
                    var settings = IntegrationSettings.defaults
                    settings.webhookEnabled = true
                    settings.webhookURL = server.url("/hook").absoluteString
                    try await IntegrationRepository(connection).save(settings, userID: graph.userID)
                }
                try await FetchTestSupport.withFetcher(options: options) { fetcher in
                    try await IntegrationTestSupport.withClient { client in
                        let dispatcher = IntegrationDispatcher(storage: storage, client: client,
                            logger: Logger(label: "rivulet.test"))
                        let pipeline = RefreshPipeline(storage: storage, fetcher: fetcher,
                            options: options, nextCheck: NextCheckPolicy(), clock: clock, dispatcher: dispatcher)
                        do {
                            try await body(server, storage, other, graph.userID, feedID, pipeline)
                        } catch {
                            await dispatcher.shutdown()
                            throw error
                        }
                        await dispatcher.shutdown()
                    }
                }
            }
        }
    }
}
