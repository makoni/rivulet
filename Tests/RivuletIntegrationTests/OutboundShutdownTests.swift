import Foundation
@testable import RivuletApp
import RivuletCore
import Testing

@Suite(.timeLimit(.minutes(1)))
struct OutboundShutdownTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test func applicationTeardownRefusesLateFeedMediaAndNotificationRequests() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let config = try Config.load(environment: [
            "DATABASE_URL": directory.path("rivulet.db"),
            "FETCHER_ALLOW_PRIVATE_NETWORKS": "true",
            "INTEGRATION_ALLOW_PRIVATE_NETWORKS": "true",
        ])
        try await FetchTestSupport.withServer(behaviors: [:]) { server in
            let app = try await ApplicationFactory.makePrepared(config: config)
            try await app.shutdown()
            // A failure reported after teardown can reach the serve command's fallback.
            try await app.shutdown()
            let url = server.url("/late")
            for fetcher in [app.fetcher, app.mediaFetcher] {
                await expectClosed { try await fetcher.fetch(FetchRequest(url: url, headers: [:])) }
                try await fetcher.shutdown()
            }
            await expectClosed { try await app.integrationClient.send(IntegrationRequest(url: url.absoluteString)) }
            try await app.integrationClient.shutdown()
            #expect(server.received(for: "/late").isEmpty)
        }
    }

    private func expectClosed(_ operation: () async throws -> FetchResponse) async {
        do {
            _ = try await operation()
            Issue.record("A late request reopened an application-owned HTTP pool")
        } catch {
            guard case .network(let detail)? = error as? FetchError, detail.contains("cancelled") else {
                Issue.record("Unexpected shutdown failure: \(error)")
                return
            }
        }
    }
}
