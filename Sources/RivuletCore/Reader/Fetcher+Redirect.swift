// Ported from Go's net/http client.go (`redirectBehavior`, `shouldCopyHeaderOnRedirect` and the
// sensitive headers of the copier), which the reference's clients follow (BSD-3-Clause); adapted for
// Swift.

import Foundation
import NIOHTTP1

extension Fetcher {
    /// A notification may contain credentials in the body or provider-specific headers.
    /// Keep it on the configured origin, including across redirects that change the method.
    static func sameOrigin(_ original: URL, _ target: URL) -> Bool {
        guard let scheme = original.scheme?.lowercased(), scheme == target.scheme?.lowercased(),
            let host = original.host?.lowercased(), host == target.host?.lowercased() else {
            return false
        }
        let defaultPort = scheme == "https" ? 443 : 80
        return (original.port ?? defaultPort) == (target.port ?? defaultPort)
    }

    /// Go's `redirectBehavior` (`net/http/client.go`): for 301, 302 and 303 the body is dropped and
    /// every method other than GET and HEAD becomes GET, while 307 and 308 keep the method and the
    /// body. These are the only statuses `fetch` follows. Internal so the rule can be pinned.
    static func redirectBehavior(status: Int, method: HTTPMethod) -> (method: HTTPMethod, keepsBody: Bool) {
        switch status {
        case 307, 308:
            return (method, true)
        default: // 301, 302, 303
            return (method == .GET || method == .HEAD ? method : .GET, false)
        }
    }

    /// Go's `shouldCopyHeaderOnRedirect` and `isDomainOrSubdomain` (`net/http/client.go`): the
    /// sensitive headers may be copied only to the same host or to a subdomain of the original host,
    /// hosts compared lowercased with the ports ignored. A next host with a `:` or a `%` is an IPv6
    /// address, never a subdomain, so its zone text cannot pass the suffix check
    /// (`::1%.www.example.com` is not under `www.example.com`). The hosts are the spelling Foundation
    /// gives, punycode for a non-ASCII host as Go's are (`docs/parity.md`). Internal so the rule can
    /// be pinned.
    static func shouldCopySensitiveHeaders(originalHost: String?, nextHost: String?) -> Bool {
        guard let originalHost, let nextHost else {
            return false
        }
        if nextHost == originalHost {
            return true
        }
        if nextHost.contains(":") || nextHost.contains("%") {
            return false
        }
        return nextHost.hasSuffix(".\(originalHost)")
    }

    /// The names Go's headers copier strips on the hop that drops the body (`stripBodyHeaders` in
    /// `net/http/client.go`), compared case-insensitively. Internal so the rule can be pinned.
    static func isBodyHeader(_ name: String) -> Bool {
        switch name.lowercased() {
        case "content-encoding", "content-language", "content-location", "content-type":
            return true
        default:
            return false
        }
    }

    /// The names Go's headers copier strips when the host changes (`sensitiveHeaders` in
    /// `net/http/client.go`), compared case-insensitively because the wire can give any spelling.
    static func isSensitiveHeader(_ name: String) -> Bool {
        switch name.lowercased() {
        case "authorization", "www-authenticate", "cookie", "cookie2", "proxy-authorization", "proxy-authenticate":
            return true
        default:
            return false
        }
    }
}
