import Foundation
import Testing
import RivuletCore

/// `IntegrationHTTPClient` against the stub server: what the provider's request reaches the wire as,
/// and the private-network rule the reference applies to this client through
/// `INTEGRATION_ALLOW_PRIVATE_NETWORKS`. The stub is on loopback, so a request reaches it only when
/// private targets are allowed; the refusal pin runs the same server with the flag off, where the
/// address is classified without a lookup.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the method and the
/// body reach the wire as the request carried them, which a send that sends GET without a body
/// fails; `User-Agent` is the client's own and wins over one the caller set, which a builder that
/// writes `User-Agent` before the caller's headers, or that skips it, fails; no `Accept` is sent,
/// which a client that adds the fetcher's default accept header fails; `withJSONBody` sets the
/// content type as `WithJSONBody` does, which a version that only sets the body fails; the private
/// rule follows the flag the client is given, which a client that ignored it or hard-wired either
/// value fails on one of the pair; and the response comes back as the fetcher's,
/// which a client that reports only the status fails. What they cannot fail on: the timeout value,
/// which is read as the constant the task names and pinned as data, since a stub cannot show a
/// request cut by it without sleeping.
@Suite struct IntegrationHTTPClientTests {
    private let requestBody = Data(#"{"event":"checkin","priority":3}"#.utf8)

    /// Runs `body` with a client started for this test and shuts it on both paths.
    private func withClient(
        allowPrivateNetworks: Bool,
        _ body: (IntegrationHTTPClient) async throws -> Void
    ) async throws {
        let client = IntegrationHTTPClient(allowPrivateNetworks: allowPrivateNetworks)
        do {
            try await body(client)
        } catch {
            // Closing on the failure path cannot be asserted: a shutdown that itself fails would
            // hide the failure the test is reporting, so the error here is deliberately dropped and
            // the test's own failure is what propagates.
            try? await client.shutdown()
            throw error
        }
        try await client.shutdown()
    }

    @Test func theMethodHeadersBodyAndUserAgentArriveAtTheStub() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("queued".utf8)),
        ]) { server in
            try await withClient(allowPrivateNetworks: true) { client in
                let request = IntegrationRequest(
                    url: server.url("/hook").absoluteString,
                    method: .POST,
                    headers: ["Authorization": "Bearer webhook-key", "X-Title": "rivulet"]
                ).withJSONBody(requestBody)

                let response = try await client.send(request)
                #expect(response.status == 200)
                #expect(response.body == Data("queued".utf8))

                let sent = try #require(server.received(for: "/hook").first)
                #expect(sent.method == "POST")
                #expect(sent.body == requestBody)
                #expect(sent.headers["Content-Length"] == String(requestBody.count))
                #expect(sent.headers["Authorization"] == "Bearer webhook-key")
                #expect(sent.headers["X-Title"] == "rivulet")
                // `WithJSONBody` sets the content type; `Do` sets `User-Agent` last, so it is the
                // client's own even though the caller set a different header.
                #expect(sent.headers["Content-Type"] == "application/json")
                #expect(sent.headers["User-Agent"] == "Rivulet/\(RivuletCore.version)")
                // The reference sends no `Accept` on this path, so an empty accept header must not
                // reach the wire as an empty header.
                #expect(sent.headers["Accept"] == nil)
            }
        }
    }

    @Test func theUserAgentWinsWhateverCaseTheCallerSpellsTheName() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await withClient(allowPrivateNetworks: true) { client in
                // Go canonicalizes a header name before `Header.Set`, so a caller's `user-agent` is the
                // same name as the client's `User-Agent` and only the client's value is sent.
                let request = IntegrationRequest(url: server.url("/hook").absoluteString, method: .POST,
                    headers: ["user-agent": "caller/1"])
                _ = try await client.send(request)

                let sent = try #require(server.received(for: "/hook").first)
                let agents = sent.headers.filter { $0.key.lowercased() == "user-agent" }
                #expect(agents.count == 1, "one user agent on the wire: \(agents)")
                #expect(agents.values.first == "Rivulet/\(RivuletCore.version)")
            }
        }
    }

    @Test func theUserAgentWinsOverOneTheCallerSets() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await withClient(allowPrivateNetworks: true) { client in
                let request = IntegrationRequest(
                    url: server.url("/hook").absoluteString,
                    headers: ["User-Agent": "custom-agent"]
                )
                _ = try await client.send(request)

                let sent = try #require(server.received(for: "/hook").first)
                // `req.Header.Set("User-Agent", ...)` replaces what the builder was given, so the
                // client's own agent is what goes out.
                #expect(sent.headers["User-Agent"] == "Rivulet/\(RivuletCore.version)")
                #expect(sent.method == "GET")
                #expect(sent.body.isEmpty)
            }
        }
    }

    @Test func withJSONBodySetsTheContentTypeOnAnOtherwisePlainRequest() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await withClient(allowPrivateNetworks: true) { client in
                let request = IntegrationRequest(url: server.url("/hook").absoluteString).withJSONBody(requestBody)
                _ = try await client.send(request)

                let sent = try #require(server.received(for: "/hook").first)
                #expect(sent.headers["Content-Type"] == "application/json")
                #expect(sent.body == requestBody)
            }
        }
    }

    @Test func aLoopbackTargetIsRefusedWhenPrivateNetworksAreNotAllowed() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await withClient(allowPrivateNetworks: false) { client in
                do {
                    _ = try await client.send(IntegrationRequest(url: server.url("/hook").absoluteString))
                    Issue.record("expected the private-network rule to refuse the loopback target")
                } catch let error as FetchError {
                    #expect(error == .privateNetworkHost("127.0.0.1"))
                }
                #expect(server.received(for: "/hook").isEmpty, "nothing was sent to the target")
            }
        }
    }

    @Test func aLoopbackTargetIsReachedWhenPrivateNetworksAreAllowed() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/hook": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await withClient(allowPrivateNetworks: true) { client in
                let response = try await client.send(IntegrationRequest(url: server.url("/hook").absoluteString))
                #expect(response.status == 200)
                #expect(response.body == Data("ok".utf8))
                #expect(!server.received(for: "/hook").isEmpty)
            }
        }
    }

    @Test func anInvalidURLIsRefusedWithTheFetchersError() async throws {
        try await withClient(allowPrivateNetworks: false) { client in
            do {
                _ = try await client.send(IntegrationRequest(url: "http://[bad"))
                Issue.record("expected the URL to be refused")
            } catch let error as FetchError {
                #expect(error == .invalidURL("http://[bad"))
            }
        }
    }

    @Test(arguments: [301, 302, 303, 307, 308])
    func notificationRedirectsStayOnTheConfiguredOrigin(_ status: Int) async throws {
        try await FetchTestSupport.withServer(behaviors: ["/other": .init(body: Data())]) { other in
            try await FetchTestSupport.withServer(behaviors: [
                "/hook": .init(status: 307, headers: ["Location": "/next"]),
                "/next": .init(status: status, headers: ["Location": other.url("/other").absoluteString])
            ]) { server in
                try await withClient(allowPrivateNetworks: true) { client in
                    let request = IntegrationRequest(url: server.url("/hook").absoluteString, method: .POST)
                        .withJSONBody(requestBody)
                    await #expect(throws: FetchError.network("notification redirect changed origin")) {
                        try await client.send(request)
                    }
                    #expect(server.received(for: "/next").first?.body == requestBody)
                    #expect(other.received(for: "/other").isEmpty)
                }
            }
        }
    }

    @Test func theTimeoutIsTheReferencesTenSeconds() {
        #expect(IntegrationHTTPClient.timeout == .seconds(10))
    }
}
