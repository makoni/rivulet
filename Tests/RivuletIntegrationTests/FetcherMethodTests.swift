import Foundation
import Testing
import RivuletCore

/// The method and body support of the fetcher, against the same stub server the fetch matrix uses:
/// a method and a body reach the server as they were given, and a redirect hop builds the next
/// request the way Go's `net/http` `Client.do` builds it — `redirectBehavior` for the method and the
/// body, and the headers copier for the sensitive headers, which Go strips once a hop leaves the
/// original host or its subdomains and keeps stripped for the rest of the chain. The address rule,
/// the shared deadline, the limit and the proxy are the fetch matrix's, pinned in `FetcherTests` and
/// `FetcherSecurityTests`, so this file pins only what a method and a body add.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the method or the
/// body not sent; the body kept on a 301/302/303 or dropped on a 307/308; a POST kept as POST on a
/// 302/303; the body headers kept with a dropped body, dropped with a kept one, or sent again later in
/// the chain; the sensitive headers dropped on the same host (also when the next host differs only in
/// case) or on a subdomain, copied to another host, or re-decided for a hop back to the original host.
/// The name sets and the IPv6 guard are pinned name by name in `FetcherRedirectRuleTests`.
///
/// Every test starts its own server on port 0. For the host cases the stub listens on `127.0.0.1`
/// and a seeded resolver answers a second host with that same address, so one server serves two
/// hosts: ports are ignored by the rule, so two ports of one host would count as the same host and
/// cannot show the difference. A subdomain is constructed the same way, through the resolver seam.
@Suite struct FetcherMethodTests {
    private let requestBody = Data(#"{"topic":"rivulet-check","count":3}"#.utf8)

    /// The request a method test sends to `path`, with one header per rule the test reads:
    /// `Authorization` is sensitive, `X-Keep` is not, so the two together show what the copier keeps.
    private func postRequest(to url: URL) -> FetchRequest {
        FetchRequest(
            url: url,
            headers: ["Authorization": "Bearer test-token", "X-Keep": "kept"],
            method: .POST,
            body: requestBody
        )
    }

    /// The request the stub recorded for `path`, or a failure when the hop never arrived.
    private func sent(_ server: StubFeedServer, for path: String,
        sourceLocation: SourceLocation = #_sourceLocation) throws -> StubFeedServer.Received {
        try #require(server.received(for: path).last, sourceLocation: sourceLocation)
    }

    @Test func postWithABodyArrivesAtTheStubWithTheMethodTheBodyAndTheContentLength() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/post": StubFeedServer.Behavior(body: Data("ok".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let response = try await fetcher.fetch(postRequest(to: server.url("/post")))
                #expect(response.status == 200)

                let sent = try sent(server, for: "/post")
                #expect(sent.method == "POST")
                #expect(sent.body == requestBody)
                // AsyncHTTPClient fills Content-Length from the body it was given, the way Go's
                // `http.NewRequest` does from a `*bytes.Reader`.
                #expect(sent.headers["Content-Length"] == String(requestBody.count))
            }
        }
    }

    @Test func a303AfterAPostArrivesAtTheNextHopAsGetWithoutTheBody() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/p303": StubFeedServer.Behavior(status: 303, headers: ["Location": "/final"]),
            "/final": StubFeedServer.Behavior(body: Data("final".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let response = try await fetcher.fetch(postRequest(to: server.url("/p303")))
                #expect(response.status == 200)

                // Go's `redirectBehavior`: 301, 302 and 303 keep the method only for GET and HEAD,
                // so a POST becomes GET, and the body is dropped, so no Content-Length either.
                let sent = try sent(server, for: "/final")
                #expect(sent.method == "GET")
                #expect(sent.body.isEmpty)
                #expect(sent.headers["Content-Length"] == nil)
            }
        }
    }

    @Test func a302AfterAPostArrivesAtTheNextHopAsGet() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/p302": StubFeedServer.Behavior(status: 302, headers: ["Location": "/final"]),
            "/final": StubFeedServer.Behavior(body: Data("final".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let response = try await fetcher.fetch(postRequest(to: server.url("/p302")))
                #expect(response.status == 200)

                let sent = try sent(server, for: "/final")
                #expect(sent.method == "GET")
                #expect(sent.body.isEmpty)
                #expect(sent.headers["Content-Length"] == nil)
            }
        }
    }

    @Test func a307AndA308AfterAPostArriveAtTheNextHopAsPostWithTheSameBody() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/p307": StubFeedServer.Behavior(status: 307, headers: ["Location": "/final307"]),
            "/p308": StubFeedServer.Behavior(status: 308, headers: ["Location": "/final308"]),
            "/final307": StubFeedServer.Behavior(body: Data("final".utf8)),
            "/final308": StubFeedServer.Behavior(body: Data("final".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                for status in [307, 308] {
                    let response = try await fetcher.fetch(postRequest(to: server.url("/p\(status)")))
                    #expect(response.status == 200)

                    // Go's `redirectBehavior`: 307 and 308 keep the method and the body.
                    let sent = try sent(server, for: "/final\(status)")
                    #expect(sent.method == "POST", "for \(status)")
                    #expect(sent.body == requestBody, "for \(status)")
                    #expect(sent.headers["Content-Length"] == String(requestBody.count), "for \(status)")
                }
            }
        }
    }

    @Test func theBodyHeadersGoWithTheBodyAndStayWithAKeptBody() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/b303": StubFeedServer.Behavior(status: 303, headers: ["Location": "/after303"]),
            "/b307": StubFeedServer.Behavior(status: 307, headers: ["Location": "/after307"]),
            "/after303": StubFeedServer.Behavior(body: Data("final".utf8)),
            "/after307": StubFeedServer.Behavior(body: Data("final".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                // Go's copier strips `Content-Type`, `Content-Encoding`, `Content-Language` and
                // `Content-Location` on the hop that drops the body (`stripBodyHeaders`), so the GET a
                // 303 turns a POST into carries no content type; a 307 keeps the body and the header.
                for (path, keepsBody) in [("b303", false), ("b307", true)] {
                    let request = FetchRequest(url: server.url("/\(path)"),
                        headers: ["Content-Type": "application/json", "Content-Language": "en",
                            "X-Keep": "kept"],
                        method: .POST, body: requestBody)
                    _ = try await fetcher.fetch(request)

                    let target = keepsBody ? "/after307" : "/after303"
                    let sent = try sent(server, for: target)
                    #expect((sent.headers["Content-Type"] != nil) == keepsBody, "Content-Type at \(target)")
                    #expect((sent.headers["Content-Language"] != nil) == keepsBody,
                        "Content-Language at \(target)")
                    #expect(sent.headers["X-Keep"] == "kept", "a header outside the body set at \(target)")
                }
            }
        }
    }

    @Test func theSensitiveHeaderReachesARedirectTargetOnTheSameHost() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/start": StubFeedServer.Behavior(status: 302, headers: ["Location": "/target"]),
            "/target": StubFeedServer.Behavior(body: Data("target".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let response = try await fetcher.fetch(postRequest(to: server.url("/start")))
                #expect(response.status == 200)

                let sent = try sent(server, for: "/target")
                #expect(sent.headers["Authorization"] == "Bearer test-token")
                #expect(sent.headers["X-Keep"] == "kept")
            }
        }
    }

    @Test func sensitiveHeadersAreNotCopiedToARedirectTargetOnAnotherHost() async throws {
        // `localhost` and `127.0.0.1` are different hosts for Go's copier even though both reach
        // this server, which answers one name through the resolver seam with the address of the
        // other. The rule compares hosts with the ports ignored, so one server on one port serves
        // both hosts here, which is only possible because the two are genuinely different names.
        try await FetchTestSupport.withServer(behaviors: [
            "/start": StubFeedServer.Behavior(status: 302, headers: ["Location": "/mid"]),
            "/mid": StubFeedServer.Behavior(status: 302, body: Data("mid".utf8)),
            "/target": StubFeedServer.Behavior(body: Data("target".utf8)),
        ]) { server in
            let resolver = SeededResolver(answers: ["localhost": [NetworkAddress.parse("127.0.0.1")!]])
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
                server.setBehavior("/start", StubFeedServer.Behavior(
                    status: 302, headers: ["Location": "http://localhost:\(server.port)/target"]
                ))

                let response = try await fetcher.fetch(postRequest(to: server.url("/start")))
                #expect(response.status == 200)

                let sent = try sent(server, for: "/target")
                #expect(sent.headers["Authorization"] == nil, "the sensitive header is dropped for another host")
                #expect(sent.headers["X-Keep"] == "kept", "the rule covers only the sensitive names")
            }
        }
    }

    @Test func sensitiveHeadersAreCopiedToASubdomainOfTheOriginalHost() async throws {
        // Go allows the copy from a host to a subdomain of it. The stub cannot listen on a name, so
        // the subdomain is constructed through the resolver seam: both names answer with the address
        // the server bound to, and the rule still sees two different hosts, one a subdomain of the
        // other. This is the case the task allows to be skipped when the stub cannot serve it; here
        // the resolver seam can, so it is pinned.
        try await FetchTestSupport.withServer(behaviors: [
            "/start": StubFeedServer.Behavior(status: 302, headers: ["Location": "/target"]),
            "/target": StubFeedServer.Behavior(body: Data("target".utf8)),
        ]) { server in
            let resolver = SeededResolver(answers: [
                "rivulet.test": [NetworkAddress.parse("127.0.0.1")!],
                "sub.rivulet.test": [NetworkAddress.parse("127.0.0.1")!],
            ])
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
                server.setBehavior("/start", StubFeedServer.Behavior(
                    status: 302, headers: ["Location": "http://sub.rivulet.test:\(server.port)/target"]
                ))

                let response = try await fetcher.fetch(postRequest(to: URL(string: "http://rivulet.test:\(server.port)/start")!))
                #expect(response.status == 200)

                let sent = try sent(server, for: "/target")
                #expect(sent.headers["Authorization"] == "Bearer test-token")
            }
        }
    }

    @Test func aHostThatDiffersOnlyInCaseIsTheSameHost() async throws {
        // Go lowercases both hosts before it compares them, so `RIVULET.test` is the host
        // `rivulet.test` and the sensitive header goes with the hop.
        try await FetchTestSupport.withServer(behaviors: [
            "/start": StubFeedServer.Behavior(status: 302, headers: ["Location": "/target"]),
            "/target": StubFeedServer.Behavior(body: Data("target".utf8)),
        ]) { server in
            let resolver = SeededResolver(answers: [
                "rivulet.test": [NetworkAddress.parse("127.0.0.1")!],
                "RIVULET.test": [NetworkAddress.parse("127.0.0.1")!],
            ])
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
                server.setBehavior("/start", StubFeedServer.Behavior(
                    status: 302, headers: ["Location": "http://RIVULET.test:\(server.port)/target"]
                ))

                let start = URL(string: "http://rivulet.test:\(server.port)/start")!
                let response = try await fetcher.fetch(postRequest(to: start))
                #expect(response.status == 200)
                #expect(try sent(server, for: "/target").headers["Authorization"] == "Bearer test-token")
            }
        }
    }

    @Test func theBodyHeadersStayDroppedForTheRestOfTheChain() async throws {
        // Go: once a hop drops the body it is never sent again, so a 307 after a 303 keeps the GET
        // the 303 made, with no body and no body headers.
        try await FetchTestSupport.withServer(behaviors: [
            "/c303": StubFeedServer.Behavior(status: 303, headers: ["Location": "/c307"]),
            "/c307": StubFeedServer.Behavior(status: 307, headers: ["Location": "/cend"]),
            "/cend": StubFeedServer.Behavior(body: Data("end".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let request = FetchRequest(url: server.url("/c303"),
                    headers: ["Content-Type": "application/json"], method: .POST, body: requestBody)
                _ = try await fetcher.fetch(request)

                let sent = try sent(server, for: "/cend")
                #expect(sent.method == "GET")
                #expect(sent.body.isEmpty)
                #expect(sent.headers["Content-Type"] == nil)
            }
        }
    }

    @Test func aSensitiveHeaderDroppedAtOneHopStaysDroppedForTheRestOfTheChain() async throws {
        // Go reads the initial request's headers for every hop, but the strip decision once made is
        // kept for the whole chain, so a hop back to the original host still sends nothing.
        try await FetchTestSupport.withServer(behaviors: [
            "/start": StubFeedServer.Behavior(status: 302, headers: ["Location": "/mid"]),
            "/mid": StubFeedServer.Behavior(status: 302, body: Data("mid".utf8)),
            "/end": StubFeedServer.Behavior(body: Data("end".utf8)),
        ]) { server in
            let resolver = SeededResolver(answers: ["localhost": [NetworkAddress.parse("127.0.0.1")!]])
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options(), resolver: resolver) { fetcher in
                server.setBehavior("/start", StubFeedServer.Behavior(
                    status: 302, headers: ["Location": "http://localhost:\(server.port)/mid"]
                ))
                server.setBehavior("/mid", StubFeedServer.Behavior(
                    status: 302, headers: ["Location": "http://127.0.0.1:\(server.port)/end"]
                ))

                let response = try await fetcher.fetch(postRequest(to: server.url("/start")))
                #expect(response.status == 200)

                #expect(try sent(server, for: "/mid").headers["Authorization"] == nil)
                #expect(try sent(server, for: "/end").headers["Authorization"] == nil,
                    "the drop is remembered, not re-decided for the hop back to the original host")
            }
        }
    }
}
