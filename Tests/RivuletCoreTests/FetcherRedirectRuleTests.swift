import Foundation
import Testing
@testable import RivuletCore

/// Go's `shouldCopyHeaderOnRedirect` and `isDomainOrSubdomain` (`net/http/client.go`), read on the
/// hosts a socket test cannot serve: an IPv6 host with a zone, whose text after the `%` could look
/// like a subdomain of the original host; and the two header sets the copier strips, read name by
/// name.
///
/// What these pins can fail on, each checked by patching the rule and reverting: dropping the `:`/`%`
/// guard (the zone host is then read as a subdomain); a suffix check without the dot (`badexample.com`
/// under `example.com`); a parent read as a subdomain of its child; any of the six sensitive names or
/// four body names taken out of its set; and a comparison that reads the name's case.
@Suite struct FetcherRedirectRuleTests {
    @Test func notificationOriginsUseSchemeHostAndEffectivePort() throws {
        let original = try #require(URL(string: "https://notify.example/start"))
        let same = try #require(URL(string: "HTTPS://NOTIFY.example:443/next?item=1"))
        #expect(Fetcher.sameOrigin(original, same))
        for raw in ["http://notify.example:443/", "https://notify.example:8443/", "https://sub.notify.example/"] {
            let changed = try #require(URL(string: raw))
            #expect(!Fetcher.sameOrigin(original, changed))
        }
    }

    @Test func aHostWithAColonOrAPercentIsNeverReadAsASubdomain() {
        // Go: "::1%.www.example.com" is not a subdomain of "www.example.com".
        #expect(!Fetcher.shouldCopySensitiveHeaders(originalHost: "www.example.com",
            nextHost: "::1%.www.example.com"))
        #expect(!Fetcher.shouldCopySensitiveHeaders(originalHost: "example.com",
            nextHost: "fe80::1.example.com"))
    }

    @Test func theSameHostAndASubdomainAreCopiedAndAnotherHostIsNot() {
        #expect(Fetcher.shouldCopySensitiveHeaders(originalHost: "example.com", nextHost: "example.com"))
        #expect(Fetcher.shouldCopySensitiveHeaders(originalHost: "example.com", nextHost: "a.example.com"))
        #expect(!Fetcher.shouldCopySensitiveHeaders(originalHost: "example.com", nextHost: "badexample.com"))
        #expect(!Fetcher.shouldCopySensitiveHeaders(originalHost: "a.example.com", nextHost: "example.com"))
    }

    @Test func theSensitiveHeadersAreGosSixInAnySpelling() {
        for name in ["Authorization", "authorization", "Www-Authenticate", "WWW-AUTHENTICATE", "Cookie",
            "cookie", "Cookie2", "COOKIE2", "Proxy-Authorization", "proxy-authorization",
            "Proxy-Authenticate", "PROXY-AUTHENTICATE"] {
            #expect(Fetcher.isSensitiveHeader(name), "\(name)")
        }
        for name in ["X-Keep", "Content-Type", "Authorization-Extra", "Set-Cookie"] {
            #expect(!Fetcher.isSensitiveHeader(name), "\(name)")
        }
    }

    @Test func theBodyHeadersAreGosFour() {
        for name in ["Content-Type", "content-encoding", "Content-Language", "CONTENT-LOCATION"] {
            #expect(Fetcher.isBodyHeader(name), "\(name)")
        }
        #expect(!Fetcher.isBodyHeader("Content-Length"))
        #expect(!Fetcher.isBodyHeader("X-Keep"))
    }
}
