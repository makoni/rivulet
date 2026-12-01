import Testing
@testable import RivuletCore

/// Go's `shouldCopyHeaderOnRedirect` and `isDomainOrSubdomain` (`net/http/client.go`), read on the
/// hosts a socket test cannot serve: an IPv6 host with a zone, whose text after the `%` could look
/// like a subdomain of the original host.
@Suite struct FetcherRedirectRuleTests {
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

    @Test func theBodyHeadersAreGosFour() {
        for name in ["Content-Type", "content-encoding", "Content-Language", "CONTENT-LOCATION"] {
            #expect(Fetcher.isBodyHeader(name), "\(name)")
        }
        #expect(!Fetcher.isBodyHeader("Content-Length"))
        #expect(!Fetcher.isBodyHeader("X-Keep"))
    }
}
