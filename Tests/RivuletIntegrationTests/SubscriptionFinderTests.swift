import Foundation
import Testing
@testable import RivuletCore

/// The steps this port has for `subscription/quickadd` discovery, read end to end through the
/// fetcher against a stub server: the format check, the two head reads, the two site handlers and the
/// HTML scan and the well-known path probes. Ported from `internal/reader/subscription/finder.go`
/// (`FindSubscriptions`) at `c4d54f87`. The upstream file tests the scan and the two site handlers as pure logic, which is
/// the half `SubscriptionDocumentLinksTests` and `SubscriptionSiteFeedsTests` pin; what these pins
/// read is the order the steps run in and that the first handler that answers ends the discovery,
/// which no upstream test reads, so these pins are the port's own.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the response is read
/// before the body, so a status failure is reported even when the
/// body is empty; the format is decided from the bytes before any token is read, so a patch that
/// scanned first answered the href inside the document; the answer for a document that is already
/// a feed is the URL the response came from, which is a different answer for a hop that was
/// redirected; the base the scan resolves against is the head's `<base href>` when that is absolute
/// and otherwise the URL this call was given, so a patch that resolved against the effective URL or
/// that ignored the base tag fails; the canonical URL is read from the head before the site handlers
/// run, so a patch that skipped the canonical step answered the stub host instead of the canonical
/// one; and a document with no matching link answers nothing rather than failing the call. The
/// well-known probes are read in the reference's order — the two bases, and inside each base the known
/// paths in the reference's order — so a patch that put the current directory first, or that looped the
/// paths before the bases, answered the two hits in another order; a redirect answer is skipped rather
/// than added, and a request that throws is skipped too, so a patch that accepted any answer added the
/// `302` path; and the content is not parsed, so a `200` carrying bytes that are not a feed is still an
/// answer, which the `feed.xml` pin reads.
///
/// What these pins cannot show: the step this port lacks — the RSS-Bridge handler, which has no
/// setting to read here, which the `minimal_scan` row records; the request headers, which are the
/// fetcher's rules pinned by the fetch suite; the reference's logging, which this port has no layer
/// for; the title and format the reference's subscription value carries, which nothing here uses; and
/// the size cap, which the fetcher owns. The scan's own rules and the two head reads are pinned by
/// `SubscriptionDocumentLinksTests`, and the two site handlers by `SubscriptionSiteFeedsTests`. The
/// well-known step is the fetcher's `withoutRedirects()` path, so the pin that a probe answers its own
/// response rather than the hop it would have followed is read in `FetcherTests`.
@Suite struct SubscriptionFinderTests {
    @Test func theResponseErrorIsReadBeforeTheBody() async throws {
        // A status failure with an empty body: a patch that read the body first answered the
        // empty-body failure instead, which is a different answer than the one the reference
        // reports here.
        try await FetchTestSupport.withServer(behaviors: ["/gone": StubFeedServer.Behavior(status: 404)]) {
            server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                await #expect(throws: FetchError.status(404)) {
                    try await finder.findFeedURLs(from: server.url("/gone").absoluteString)
                }
            }
        }
    }

    @Test func theFormatIsDecidedFromTheBytesBeforeAnyTokenIsRead() async throws {
        // The document is a feed, so the step before the scan answers with the URL the response
        // came from, and the href the scan would have read never reaches the answer.
        try await FetchTestSupport.withServer(behaviors: ["/feed": StubFeedServer.Behavior(
            headers: ["Content-Type": "application/rss+xml"],
            body: Data(("<rss version=\"2.0\"><channel><title>Nothing</title>"
                + "<link rel=\"alternate\" type=\"application/rss+xml\" href=\"/inner\"></link>"
                + "</channel></rss>").utf8))]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let found = try await finder.findFeedURLs(from: server.url("/feed").absoluteString)
                #expect(found == [server.url("/feed").absoluteString], "the document's own url")
            }
        }
    }

    @Test func theAnswerForAFeedIsTheUrlTheResponseCameFromAndNotTheUrlTheCallWasGiven() async throws {
        try await FetchTestSupport.withServer(behaviors: [
            "/page": StubFeedServer.Behavior(status: 301, headers: ["Location": "/feed"], body: Data()),
            "/feed": StubFeedServer.Behavior(headers: ["Content-Type": "application/rss+xml"],
                body: Data("<rss version=\"2.0\"><channel><title>Nothing</title></channel></rss>".utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let given = server.url("/page").absoluteString
                let found = try await finder.findFeedURLs(from: given)
                #expect(found == [server.url("/feed").absoluteString],
                    "the two are different answers on this input")
            }
        }
    }

    @Test func theScanResolvesAgainstTheUrlTheFinderWasGiven() async throws {
        // The hop landed on another path, so a patch that resolved against the effective URL
        // answered the href under it. The head carries no canonical link, so the canonical step
        // answers the url this call was given, and that is the base the scan is given — the same
        // answer the reference gives for this document.
        try await FetchTestSupport.withServer(behaviors: [
            "/page/": StubFeedServer.Behavior(status: 301, headers: ["Location": "/other/"], body: Data()),
            "/other/": StubFeedServer.Behavior(headers: ["Content-Type": "text/html"],
                body: Data(("<html><head><link rel=\"alternate\" type=\"application/rss+xml\" "
                    + "href=\"sub/a\"></head></html>").utf8)),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let found = try await finder.findFeedURLs(from: server.url("/page/").absoluteString)
                #expect(found == [server.url("/page/sub/a").absoluteString],
                    "the base the scan was given, not the one the hop landed on")
            }
        }
    }

    @Test func aDocumentWithNoMatchingLinkAnswersNothing() async throws {
        try await FetchTestSupport.withServer(behaviors: ["/page": StubFeedServer.Behavior(
            headers: ["Content-Type": "text/html"],
            body: Data("<html><head><link rel=\"alternate\" type=\"application/rss+xml\">".utf8))]) {
            server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let found = try await finder.findFeedURLs(from: server.url("/page").absoluteString)
                #expect(found == [], "the handler answers its zero document for this")
            }
        }
    }

    @Test func theCanonicalGitHubPageAnswersTheThreeRepositoryFeedsBeforeTheScan() async throws {
        // The three urls are built from the canonical value: nothing is fetched from github.com, which
        // is what the pin on the requests the stub server saw reads. The document also carries a link
        // the scan would have read, so a patch that ran the scan, or that read the canonical value
        // before the head read of the base, answered that href instead of the three feeds.
        try await FetchTestSupport.withServer(behaviors: ["/page": StubFeedServer.Behavior(
            headers: ["Content-Type": "text/html"],
            body: Data(("<html><head><link rel=\"canonical\" href=\"https://github.com/owner/repo\">"
                + "<link rel=\"alternate\" type=\"application/rss+xml\" href=\"/inner\"></head>"
                + "<body></body></html>").utf8))]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let found = try await finder.findFeedURLs(from: server.url("/page").absoluteString)
                #expect(found == [
                    "https://github.com/owner/repo/commits.atom",
                    "https://github.com/owner/repo/releases.atom",
                    "https://github.com/owner/repo/tags.atom",
                ], "the github handler answers before the scan")
                #expect(server.received(for: "/page").count == 1, "one request: the feeds are built, not fetched")
            }
        }
    }

    @Test func anAbsoluteBaseHrefInTheHeadIsTheBaseTheScanResolvesAgainst() async throws {
        // Without the head read the href resolved against the url this call was given, which the pin
        // above reads; here the two answers are different, so a patch that ignored `<base href>`
        // answered the path under the stub server.
        try await FetchTestSupport.withServer(behaviors: ["/page": StubFeedServer.Behavior(
            headers: ["Content-Type": "text/html"],
            body: Data(("<html><head><base href=\"https://cdn.example.org/blog/\">"
                + "<link rel=\"alternate\" type=\"application/rss+xml\" href=\"feed.xml\"></head>"
                + "<body></body></html>").utf8))]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let found = try await finder.findFeedURLs(from: server.url("/page").absoluteString)
                #expect(found == ["https://cdn.example.org/blog/feed.xml"],
                    "the base the head names, not the url the call was given")
            }
        }
    }

    @Test func theWellKnownPathsAreProbedInOrderWhenTheScanAnswersNothing() async throws {
        // The order the reference probes in: the root first, then the current directory of the
        // canonical URL, and the known paths in its order inside each base. Only two paths answer: the
        // one that answers 404 is skipped as an error, and the one that answers a redirect is skipped
        // as a redirect rather than followed — the stub records no request for its target. The content
        // is not parsed, so a 200 that is not a feed is still an answer, which is what the reference
        // does.
        try await FetchTestSupport.withServer(behaviors: [
            "/blog/page": StubFeedServer.Behavior(headers: ["Content-Type": "text/html"],
                body: Data("<html><head><title>Nothing</title></head><body></body></html>".utf8)),
            // The root: only the third known path answers. The second answers nothing at all — the
            // connection is closed before a response arrives, so the fetch throws and the path is
            // skipped, which is the reference's `continue` on a failed request.
            "/atom.xml": StubFeedServer.Behavior(status: 404),
            "/feed.atom": StubFeedServer.Behavior(cutConnection: true),
            "/feed.xml": StubFeedServer.Behavior(headers: ["Content-Type": "text/plain"],
                body: Data("not a feed".utf8)),
            "/feed/": StubFeedServer.Behavior(status: 404),
            "/index.rss": StubFeedServer.Behavior(status: 404),
            "/index.xml": StubFeedServer.Behavior(status: 404),
            "/rss.xml": StubFeedServer.Behavior(status: 302, headers: ["Location": "/target"],
                body: Data("redirected".utf8)),
            "/rss/": StubFeedServer.Behavior(status: 404),
            "/rss/feed.xml": StubFeedServer.Behavior(status: 404),
            // The current directory: only the first known path answers.
            "/blog/atom.xml": StubFeedServer.Behavior(headers: ["Content-Type": "text/plain"],
                body: Data("not a feed either".utf8)),
            "/blog/feed.atom": StubFeedServer.Behavior(status: 404),
            "/blog/feed.xml": StubFeedServer.Behavior(status: 404),
            "/blog/feed/": StubFeedServer.Behavior(status: 404),
            "/blog/index.rss": StubFeedServer.Behavior(status: 404),
            "/blog/index.xml": StubFeedServer.Behavior(status: 404),
            "/blog/rss.xml": StubFeedServer.Behavior(status: 404),
            "/blog/rss/": StubFeedServer.Behavior(status: 404),
            "/blog/rss/feed.xml": StubFeedServer.Behavior(status: 404),
        ]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let found = try await finder.findFeedURLs(from: server.url("/blog/page").absoluteString)
                #expect(found == [server.url("/feed.xml").absoluteString,
                    server.url("/blog/atom.xml").absoluteString],
                    "the root paths in the known order, then the current directory")
                #expect(server.received(for: "/target").isEmpty, "the redirect was not followed")
            }
        }
    }

    @Test func aDocumentWithAMatchingLinkAnswersTheLinkWithoutProbingTheKnownPaths() async throws {
        // The scan answers, so the well-known step does not run: nothing is requested for a path the
        // stub would answer 404 for, and the answer is the href the scan resolved against the base.
        try await FetchTestSupport.withServer(behaviors: ["/page": StubFeedServer.Behavior(
            headers: ["Content-Type": "text/html"],
            body: Data(("<html><head><link rel=\"alternate\" type=\"application/rss+xml\" "
                + "href=\"feed.xml\"></head><body></body></html>").utf8))]) { server in
            try await FetchTestSupport.withFetcher(options: FetchTestSupport.options()) { fetcher in
                let finder = SubscriptionFinder(fetcher: fetcher, options: FetchTestSupport.options())
                let found = try await finder.findFeedURLs(from: server.url("/page").absoluteString)
                #expect(found == [server.url("/feed.xml").absoluteString])
                for path in ["/atom.xml", "/feed.atom", "/feed.xml", "/feed/", "/index.rss",
                    "/index.xml", "/rss.xml", "/rss/", "/rss/feed.xml"] {
                    #expect(server.received(for: path).isEmpty, Comment("\(path)"))
                }
            }
        }
    }
}
