import Crypto
import Foundation
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

/// The route `GET /proxy/{digest}/{url}` — `mediaProxy` of `internal/ui/proxy.go` at `c4d54f87` — read
/// over a real socket, against a stub origin started for one test on port 0. The link the pins send is
/// the one the client APIs write: the URL-safe base64 of the HMAC-SHA256 of the media URL under the key
/// `test`, then the URL-safe base64 of the media URL. The origin is the stub, so a fetch from a real
/// provider is not pinned here; it is the manual check of issue 130.
///
/// What these pins can fail on, each checked by patching the rule and reverting: that a request with an
/// `If-None-Match` answers 304 before the link is read, which the pin that shows no request reached the
/// origin can only show because the origin would have answered something else; that the caching answer
/// is built from the SHA-256 of the URL bytes and the 72-hour bound; that the three request headers the
/// reference forwards reach the origin, and that the forwarded `User-Agent` wins over the fetcher's own;
/// that 206 keeps its status with the origin's `Content-Range` and `Accept-Ranges`; that a status the
/// media branch refuses is answered as plain text with the message that names it; that 416 keeps its
/// status and the origin's `Content-Range`; and that the four link refusals answer before anything is
/// fetched — the wrong signature as 403, the undecodable URL as 400 with its message, and a private
/// target as 403 when the escape hatch is off, which is the reference's `ErrPrivateNetworkHost` branch.
///
/// What these pins cannot fail on: the instant `Expires` is built from, which is the clock the run reads
/// and no pin can name, so the pin reads that the header is written rather than its value; the
/// `Content-Length` the origin writes, which this port answers with the length of the body it holds
/// rather than with the origin's value, as `docs/parity.md` records; and Vapor's own routing, which no
/// pin here can show.
@Suite struct MediaProxyRouteTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    /// The environment every pin but the private-network one names: the key the pins build the link
    /// with, and the hatch the stub origin — a loopback target — needs.
    private let environment = ["MEDIA_PROXY_PRIVATE_KEY": "test", "FETCHER_ALLOW_PRIVATE_NETWORKS": "true"]

    /// The path every pin answers on.
    private let mediaPath = "/image.png"

    /// The link side the segments are built with, on the base the application answers from.
    private func mediaProxy(_ base: String) -> MediaProxy {
        MediaProxy(options: MediaProxyOptions(mode: .all, customURL: nil, resourceTypes: ["image"],
            privateKey: Array("test".utf8), httpClientTimeout: .seconds(120)),
            baseURL: URL(string: base)!)
    }

    /// The route URL as the client sends it, for the two segments the pin names.
    private func route(base: String, digest: String, urlSegment: String) -> String {
        base + "/proxy/" + digest + "/" + urlSegment
    }

    /// The route URL for a link signed under the key, for `mediaURL`.
    private func signedRoute(base: String, proxy: MediaProxy, mediaURL: String) -> String {
        let bytes = Data(mediaURL.utf8)
        return route(base: base, digest: MediaProxy.encode(proxy.signature(of: bytes)),
            urlSegment: MediaProxy.encode(bytes))
    }

    private func get(_ app: Application, _ url: String, headers: [String: String] = [:]) async throws
        -> ClientResponse {
        try await app.client.get(URI(string: url)) { request in
            for (name, value) in headers {
                request.headers.add(name: name, value: value)
            }
        }
    }

    /// `crypto.HashFromBytes`, which the caching headers are keyed by.
    private func sha256hex(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func body(of response: ClientResponse) throws -> String {
        let body = try #require(response.body)
        return String(decoding: body.readableBytesView, as: UTF8.self)
    }

    private func bytes(of response: ClientResponse) throws -> [UInt8] {
        Array((try #require(response.body)).readableBytesView)
    }

    /// A header of a request the stub received, read whatever case the wire carried it in.
    private func headerValue(_ received: StubFeedServer.Received, _ name: String) -> String? {
        let wanted = name.lowercased()
        for (key, value) in received.headers where key.lowercased() == wanted {
            return value
        }
        return nil
    }

    /// The origin answer one pin declares, on `mediaPath`.
    private func origin(status: Int, headers: [String: String] = ["Content-Type": "image/png"],
        body: Data = Data([1, 2, 3])) -> [String: StubFeedServer.Behavior] {
        [mediaPath: StubFeedServer.Behavior(status: status, headers: headers, body: body)]
    }

    @Test func theMediaIsServedWithTheCachingHeaders() async throws {
        try await FetchTestSupport.withServer(behaviors: origin(status: 200)) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL))

                #expect(response.status == .ok)
                #expect(try bytes(of: response) == [1, 2, 3], "the bytes the origin sent")
                #expect(response.headers.first(name: "Content-Type") == "image/png",
                    "the content type the origin sent")
                #expect(response.headers.first(name: "ETag") == "\"\(sha256hex(mediaURL))\"",
                    "the hash the caching headers are keyed by")
                #expect(response.headers.first(name: "Cache-Control") ==
                    "public, max-age=259200, immutable", "the 72-hour bound")
                #expect(response.headers.first(name: "Expires") != nil, "the header this path writes")
                #expect(response.headers.first(name: "Content-Security-Policy") ==
                    "default-src 'none'; form-action 'none'; sandbox;",
                    "the policy for untrusted content")
                #expect(response.headers.first(name: "Content-Disposition") ==
                    "inline; filename=image.png", "the base of the path")
                #expect(response.headers.first(name: "X-Content-Type-Options") == "nosniff")
            }
        }
    }

    @Test func theClientRangeAcceptAndUserAgentReachTheOrigin() async throws {
        try await FetchTestSupport.withServer(behaviors: origin(status: 200)) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                _ = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL), headers: [
                    "Range": "bytes=0-1",
                    "Accept": "image/webp",
                    "User-Agent": "TestAgent/1",
                ])

                let received = try #require(stub.received(for: mediaPath).first)
                #expect(headerValue(received, "Range") == "bytes=0-1")
                #expect(headerValue(received, "Accept") == "image/webp",
                    "the client's value, not the fetcher's own accept header")
                #expect(headerValue(received, "User-Agent") == "TestAgent/1",
                    "the client's value, not the fetcher's own user agent")
            }
        }
    }

    /// The port's own half: the fetch asks for no encoding, and a body the origin encodes anyway
    /// passes through with its `Content-Encoding`, as the reference's uncompressed transport passes
    /// it through. A fetcher that decoded the body would answer the decoded bytes under the origin's
    /// `Content-Encoding`, which the client would fail to decode.
    @Test func anEncodedBodyPassesThroughWithItsEncoding() async throws {
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        var behavior = StubFeedServer.Behavior(status: 200,
            headers: ["Content-Type": "image/svg+xml", "Content-Encoding": "gzip"], body: svg)
        behavior.gzip = true
        try await FetchTestSupport.withServer(behaviors: [mediaPath: behavior]) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL))

                let received = try #require(stub.received(for: mediaPath).first)
                #expect(headerValue(received, "Accept-Encoding") == "identity")
                #expect(response.headers.first(name: "Content-Encoding") == "gzip")
                #expect(try bytes(of: response) == Array(GzipStream.compress(svg)),
                    "the bytes the origin sent, not the decoded document")
            }
        }
    }

    /// A signed URL whose path holds a space is requested with the path escaped, as Go's client
    /// writes it on the wire.
    @Test func aPathWithASpaceReachesTheOriginEscaped() async throws {
        try await FetchTestSupport.withServer(behaviors: ["/a%20b.png": StubFeedServer.Behavior(status: 200,
            headers: ["Content-Type": "image/png"], body: Data([1, 2, 3]))]) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = "http://127.0.0.1:\(stub.port)/a b.png"
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL))

                #expect(response.status == .ok)
                #expect(try bytes(of: response) == [1, 2, 3])
                #expect(stub.received(for: "/a%20b.png").count == 1)
            }
        }
    }

    @Test func aPartialAnswerKeepsItsStatusAndRangeHeaders() async throws {
        try await FetchTestSupport.withServer(behaviors: origin(status: 206, headers: [
            "Content-Type": "image/png",
            "Content-Range": "bytes 0-1/3",
            "Accept-Ranges": "bytes",
        ], body: Data([1, 2]))) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL))

                // 206 is one of the two statuses the reference answers as media.
                #expect(response.status == .partialContent)
                #expect(try bytes(of: response) == [1, 2])
                #expect(response.headers.first(name: "Content-Range") == "bytes 0-1/3")
                #expect(response.headers.first(name: "Accept-Ranges") == "bytes")
            }
        }
    }

    /// Two statuses, so a patch that answered one constant status fails on the other.
    @Test(arguments: [404, 503])
    func anOriginStatusOtherThanOKIsForwardedAsPlainText(_ status: Int) async throws {
        try await FetchTestSupport.withServer(
            behaviors: origin(status: status, body: Data("gone".utf8))) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL))

                #expect(Int(response.status.code) == status, "the origin's status, not this port's own error shape")
                #expect(try body(of: response) == "Origin status code is \(status)\n")
                #expect(response.headers.first(name: "Content-Type") == "text/plain; charset=utf-8")
            }
        }
    }

    @Test func anUnsatisfiableRangeIsAnsweredWithItsContentRange() async throws {
        try await FetchTestSupport.withServer(behaviors: origin(status: 416,
            headers: ["Content-Range": "bytes */3"], body: Data())) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL))

                #expect(response.status == .rangeNotSatisfiable)
                #expect(try body(of: response) == "Range Not Satisfiable")
                #expect(response.headers.first(name: "Content-Range") == "bytes */3",
                    "the origin's value, not a range this port built")
            }
        }
    }

    @Test func aRequestWithIfNoneMatchIsNotModifiedWithoutAFetch() async throws {
        // The reference answers before it reads the link, so the origin is never asked.
        try await FetchTestSupport.withServer(behaviors: origin(status: 200)) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL),
                    headers: ["If-None-Match": "anything"])

                #expect(response.status == .notModified)
                #expect(stub.received(for: mediaPath).isEmpty,
                    "the cached-copy shortcut runs before the fetch")
            }
        }
    }

    @Test func aWrongSignatureIsForbiddenWithoutAFetch() async throws {
        try await FetchTestSupport.withServer(behaviors: origin(status: 200)) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, route(base: base,
                    digest: MediaProxy.encode(Data("nope".utf8)),
                    urlSegment: MediaProxy.encode(Data(mediaURL.utf8))))

                #expect(response.status == .forbidden)
                #expect(try body(of: response) == "Access Forbidden")
                #expect(stub.received(for: mediaPath).isEmpty,
                    "the signature is checked before anything is fetched")
            }
        }
    }

    @Test func anUndecodableURLIsABadRequest() async throws {
        try await FetchTestSupport.withServer(behaviors: origin(status: 200)) { stub in
            try await withServedApp(environment: environment) { _, app, base in
                // Any base64 that reads answers the digest check, so the message names the URL.
                let response = try await get(app, route(base: base,
                    digest: MediaProxy.encode(Data("nope".utf8)), urlSegment: "!!"))

                #expect(response.status == .badRequest)
                #expect(try body(of: response) == "unable to decode this URL")
                #expect(stub.received(for: mediaPath).isEmpty)
            }
        }
    }

    @Test func aPrivateAddressIsForbiddenWhenPrivateNetworksAreNotAllowed() async throws {
        // The same request as the first pin, with the environment that names the hatch off: the stub is
        // a loopback target, so the fetch is refused before the origin is connected to.
        try await FetchTestSupport.withServer(behaviors: origin(status: 200)) { stub in
            try await withServedApp(environment: ["MEDIA_PROXY_PRIVATE_KEY": "test"]) { _, app, base in
                let proxy = mediaProxy(base)
                let mediaURL = stub.url(mediaPath).absoluteString
                let response = try await get(app, signedRoute(base: base, proxy: proxy, mediaURL: mediaURL))

                #expect(response.status == .forbidden)
                #expect(try body(of: response) == "Access Forbidden")
                #expect(stub.received(for: mediaPath).isEmpty,
                    "the address is refused, so nothing was fetched")
            }
        }
    }
}
