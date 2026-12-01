// Ported from Go's net/http client.go (`redirectBehavior`, `shouldCopyHeaderOnRedirect` and the
// sensitive headers of the copier), which the reference's clients follow (BSD-3-Clause); adapted for
// Swift.

import NIOHTTP1

extension Fetcher {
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

    /// Go's `shouldCopyHeaderOnRedirect` (`net/http/client.go`): the sensitive headers may be copied
    /// only to the same host or to a subdomain of the original host, hosts compared lowercased with
    /// the ports ignored. Internal so the rule can be pinned.
    static func shouldCopySensitiveHeaders(originalHost: String?, nextHost: String?) -> Bool {
        guard let originalHost, let nextHost else {
            return false
        }
        return nextHost == originalHost || nextHost.hasSuffix(".\(originalHost)")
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
