// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/ui/proxy.go (`mediaProxy`) and internal/reader/rewrite
// (`referer_override.go`) (Apache-2.0); adapted for Swift/SQLite.

import Crypto
import Foundation

/// What a `/proxy/{digest}/{url}` link names, once the checks the reference's handler runs before
/// it fetches anything have passed.
public struct MediaProxyLink: Sendable, Equatable {
    /// Why a link is refused, in the order the handler checks.
    public enum Refusal: Error, Sendable, Equatable {
        /// The URL segment is empty.
        case noURL
        /// The digest segment is not URL-safe base64.
        case undecodableDigest
        /// The URL segment is not URL-safe base64.
        case undecodableURL
        /// The digest is not the signature of the URL under the configured key.
        case forbidden
        /// The URL does not parse, or is not an absolute `http` or `https` URL with a host.
        case invalidURL

        /// The message the reference's bad-request answer writes; empty for ``forbidden``, which
        /// writes its own body.
        public var message: String {
            switch self {
            case .noURL: "no URL provided"
            case .undecodableDigest: "unable to decode this digest"
            case .undecodableURL: "unable to decode this URL"
            case .forbidden: ""
            case .invalidURL: "invalid URL provided"
            }
        }
    }

    /// The media URL the link carries.
    public let mediaURL: String

    /// The media URL as the request sends it: the parsed URL written back with its path escaped,
    /// which is the target Go's client puts on the wire for a value such as `http://host/a b.png`.
    public let requestURL: String

    /// The SHA-256 of the media URL, in hex, which the answer is cached under. The reference keys it
    /// with `crypto.HashFromBytes`, which is FNV-128a; `docs/parity.md` records the substitution.
    public let etag: String

    /// `path.Base` of the media URL's path when it names something, which the answer writes as the
    /// inline file name; empty when it is `.` or `/`.
    public let filename: String

    /// `GetRefererForURL`: the `Referer` the fetch sends for a host that refuses media without one,
    /// or empty.
    public let referer: String

    /// Reads a link, checked as `mediaProxy` checks it: the URL segment first, the digest and the
    /// URL decoded, the signature compared, then the URL's own shape.
    ///
    /// - Throws: the ``Refusal`` the first failing check gives.
    public static func read(encodedDigest: String, encodedURL: String, proxy: MediaProxy) throws(Refusal)
        -> MediaProxyLink {
        if encodedURL.isEmpty { throw .noURL }
        guard let digest = MediaProxy.decode(encodedDigest) else { throw .undecodableDigest }
        guard let urlBytes = MediaProxy.decode(encodedURL) else { throw .undecodableURL }
        guard proxy.isSignature(digest, of: urlBytes) else { throw .forbidden }

        let mediaURL = String(decoding: urlBytes, as: UTF8.self)
        guard let parsed = try? ParsedURL.parse(mediaURL), parsed.scheme == "http" || parsed.scheme == "https",
            !parsed.host.isEmpty, parsed.isAbsolute else { throw .invalidURL }

        let hash = SHA256.hash(data: urlBytes).map { String(format: "%02x", $0) }.joined()
        let base = baseName(parsed.path)
        return MediaProxyLink(mediaURL: mediaURL, requestURL: parsed.description, etag: hash,
            filename: base == "." || base == "/" ? "" : base, referer: referer(forHost: parsed.hostName))
    }

    /// Go's `path.Base`: the last element after the trailing slashes are dropped; `.` for an empty
    /// path and `/` for a path of slashes only.
    static func baseName(_ path: String) -> String {
        if path.isEmpty { return "." }
        var trimmed = Substring(path)
        while trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        if let slash = trimmed.lastIndex(of: "/") { trimmed = trimmed[trimmed.index(after: slash)...] }
        return trimmed.isEmpty ? "/" : String(trimmed)
    }

    /// `GetRefererForURL`, read on the host name the URL parse gives.
    static func referer(forHost host: String) -> String {
        switch host {
        case "appinn.com": return "https://appinn.com"
        case "bjp.org.cn": return "https://bjp.org.cn"
        case "cdnfile.sspai.com": return "https://sspai.com"
        case "f.video.weibocdn.com": return "https://weibo.com"
        case "i.pximg.net": return "https://www.pixiv.net"
        case "img.hellogithub.com": return "https://hellogithub.com"
        case "moyu.im": return "https://i.jandan.net"
        case "www.parkablogs.com": return "https://www.parkablogs.com"
        default: break
        }
        if host.hasSuffix(".cdninstagram.com") { return "https://www.instagram.com" }
        if host.hasSuffix(".moyu.im") { return "https://i.jandan.net" }
        if host.hasSuffix(".sinaimg.cn") { return "https://weibo.com" }
        return ""
    }
}
