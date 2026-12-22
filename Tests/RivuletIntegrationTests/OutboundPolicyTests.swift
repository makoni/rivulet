import AsyncHTTPClient
import Foundation
import Testing
@testable import RivuletCore

@Suite struct OutboundPolicyTests {
    @Test func unsupportedRedirectStopsBeforeResolution() async throws {
        let resolver = SeededResolver(answers: [:])
        try await FetchTestSupport.withServer(behaviors: [
            "/start": .init(status: 302, headers: ["Location": "ftp://other.example/feed"])
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
                let request = FetchRequest(url: server.url("/start"), headers: [:])
                let error = HTTPClientError.unsupportedScheme("ftp")
                await #expect(throws: FetchError.network(String(describing: error))) {
                    try await fetcher.fetch(request)
                }
                #expect(server.received(for: "/start").count == 1)
                #expect(await resolver.hosts.isEmpty)
            }
        }
    }

    @Test func invalidDestinationsDoNotReachTheResolver() async throws {
        let resolver = SeededResolver(answers: [:])
        try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
            for value in ["http:///feed", "http://feed.example:65536/", "https://feed.example:0/",
                "https://notify.example:70000/private-path?topic=private-query"] {
                let request = FetchRequest(url: try #require(URL(string: value)), headers: [:])
                await #expect(throws: FetchError.network("invalid HTTP host or port")) {
                    try await fetcher.fetch(request)
                }
            }
            #expect(await resolver.hosts.isEmpty)
        }
    }

    @Test(arguments: ["https", "unknown"])
    func unsupportedProxyNeverFallsBackToPlainHTTP(_ scheme: String) async throws {
        let reply = Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8)
        try await FetchTestSupport.withProxy(response: reply) { proxy in
            let port = try #require(proxy.base.port)
            let url = try #require(URL(string: "\(scheme)://127.0.0.1:\(port)"))
            let target = try #require(URL(string: "http://feed.example/"))
            let request = FetchRequest(url: target, headers: [:], proxyURL: url)
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                await #expect(throws: FetchError.invalidProxyURL(url.absoluteString)) {
                    try await fetcher.fetch(request)
                }
                #expect(proxy.connects().isEmpty)
            }
        }
    }
}
