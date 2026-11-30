// Ported from Miniflux internal/ui/proxy.go (`mediaProxy`) (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import RivuletCore
import Vapor

/// The built-in media proxy route, `GET /proxy/{digest}/{url}`: the link the client APIs write for
/// a proxied media URL, answered with the media the origin serves.
///
/// The reference registers it with its web UI, outside the auth middleware; the signature in the
/// link is what lets a request through, so the route is registered on the application without the
/// wrappers the client APIs use, like the icon route.
///
/// Where the answer differs from the reference, recorded in `docs/parity.md`: the media is read
/// through the fetcher, so its body is held in memory and capped by `HTTP_CLIENT_MAX_BODY_SIZE`
/// instead of being streamed, and the fetch asks for no content encoding rather than forwarding
/// the client's `Accept-Encoding`; the body passes through as the origin sent it, so a
/// `Content-Encoding` the origin writes anyway is forwarded, while `Content-Length` is the one the
/// server writes for the body it holds.
enum MediaProxyRoutes {
    /// The bound `mediaProxy` gives `WithCaching`: 72h.
    static let cacheBound: TimeInterval = 72 * 3_600

    /// The request headers the handler forwards to the origin. `Accept-Encoding` is the reference's
    /// fourth and is not forwarded here; the type comment says why.
    static let forwardedRequestHeaders = ["Range", "Accept", "User-Agent"]

    /// The response headers the handler forwards to the client, `Content-Length` aside.
    static let forwardedResponseHeaders = ["Content-Encoding", "Content-Type", "Accept-Ranges", "Content-Range"]

    /// `Cache-Control` on the reference's error pages.
    private static let noCache = "no-cache, max-age=0, must-revalidate, no-store"

    /// Registers the route on the application.
    static func register(on application: Application, mediaProxy: MediaProxy, fetcher: Fetcher,
        builder: FetchRequestBuilder) {
        application.get("proxy", ":encodedDigest", ":encodedURL") { request in
            await answer(for: request, mediaProxy: mediaProxy, fetcher: fetcher, builder: builder)
        }
    }

    /// `mediaProxy`, in the reference's order: the cached-copy shortcut, the link checks, the
    /// fetch, the two status branches, then the answer with the media.
    static func answer(for request: Request, mediaProxy: MediaProxy, fetcher: Fetcher,
        builder: FetchRequestBuilder) async -> Response {
        // A request that carries any `If-None-Match` is assumed to hold the media already.
        if !(request.headers.first(name: "If-None-Match") ?? "").isEmpty {
            return Response(status: .notModified)
        }

        let link: MediaProxyLink
        do {
            link = try MediaProxyLink.read(encodedDigest: request.parameters.get("encodedDigest") ?? "",
                encodedURL: request.parameters.get("encodedURL") ?? "", proxy: mediaProxy)
        } catch .forbidden {
            return forbidden()
        } catch {
            return badRequest(error.message)
        }

        let origin: FetchResponse
        do {
            origin = try await fetcher.fetch(try fetchRequest(for: link, request: request, builder: builder))
        } catch FetchError.privateNetworkHost, FetchError.hostnameResolution {
            return forbidden()
        } catch {
            return plainError(status: .internalServerError, message: "Internal Server Error")
        }

        if origin.status == 416 {
            var headers = GoogleReaderResponse.securityHeaders()
            headers.add(name: "Content-Type", value: "text/html; charset=utf-8")
            headers.add(name: "Cache-Control", value: noCache)
            headers.add(name: "Content-Range", value: origin.header("Content-Range") ?? "")
            return Response(status: .rangeNotSatisfiable, headers: headers,
                body: Response.Body(string: "Range Not Satisfiable"))
        }
        if origin.status != 200 && origin.status != 206 {
            return plainError(status: HTTPResponseStatus(statusCode: origin.status),
                message: "Origin status code is \(origin.status)")
        }

        return media(origin, link: link)
    }

    /// The request the handler sends: the fetcher's headers, the `Referer` a few hosts need, then
    /// the client's own `Range`, `Accept` and `User-Agent` over them.
    private static func fetchRequest(for link: MediaProxyLink, request: Request,
        builder: FetchRequestBuilder) throws -> FetchRequest {
        let built = try builder.build(url: link.requestURL)
        var headers = built.headers
        if !link.referer.isEmpty { headers["Referer"] = link.referer }
        for name in forwardedRequestHeaders {
            if let value = request.headers.first(name: name), !value.isEmpty { headers[name] = value }
        }
        return FetchRequest(url: built.url, headers: headers)
    }

    /// `WithCaching` and its callback. The match branch of `WithCaching` is not here: a request
    /// that carries `If-None-Match` was answered before the link was read.
    private static func media(_ origin: FetchResponse, link: MediaProxyLink) -> Response {
        var headers = GoogleReaderResponse.securityHeaders()
        headers.add(name: "ETag", value: CachingRules.etag(link.etag))
        headers.add(name: "Cache-Control", value: CachingRules.cacheControl(cacheBound))
        headers.add(name: "Expires", value: CachingRules.expires(now: Date.now, duration: cacheBound))
        headers.add(name: "Content-Security-Policy", value: IconRoutes.untrustedContentPolicy)
        if !link.filename.isEmpty {
            headers.add(name: "Content-Disposition",
                value: ContentDisposition.value(type: "inline", filename: link.filename))
        }
        for name in forwardedResponseHeaders {
            if let value = origin.header(name), !value.isEmpty { headers.replaceOrAdd(name: name, value: value) }
        }
        return Response(status: HTTPResponseStatus(statusCode: origin.status), headers: headers,
            body: Response.Body(data: origin.body))
    }

    /// `HTMLBadRequest`. The reference escapes the message as HTML; the four messages this route
    /// writes hold no character the escape changes, so they are written as they are.
    private static func badRequest(_ message: String) -> Response {
        var headers = GoogleReaderResponse.securityHeaders()
        headers.add(name: "Content-Security-Policy", value: IconRoutes.untrustedContentPolicy)
        headers.add(name: "Content-Type", value: "text/plain; charset=utf-8")
        headers.add(name: "Cache-Control", value: noCache)
        return Response(status: .badRequest, headers: headers, body: Response.Body(string: message))
    }

    /// `HTMLForbidden`.
    private static func forbidden() -> Response {
        var headers = GoogleReaderResponse.securityHeaders()
        headers.add(name: "Content-Type", value: "text/html; charset=utf-8")
        headers.add(name: "Cache-Control", value: noCache)
        return Response(status: .forbidden, headers: headers, body: Response.Body(string: "Access Forbidden"))
    }

    /// `http.Error`: the plain-text answer Go writes, with the newline it appends.
    private static func plainError(status: HTTPResponseStatus, message: String) -> Response {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: "text/plain; charset=utf-8")
        headers.add(name: "X-Content-Type-Options", value: "nosniff")
        return Response(status: status, headers: headers, body: Response.Body(string: message + "\n"))
    }
}
