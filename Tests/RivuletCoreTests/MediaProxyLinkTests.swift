// Ported from Miniflux internal/ui/proxy.go (`mediaProxy`) (Apache-2.0); adapted for Swift/SQLite.

import Crypto
import Foundation
import Testing
@testable import RivuletCore

/// The link a `/proxy/{digest}/{url}` request carries, read the way `mediaProxy` reads it before it
/// fetches anything: the URL segment, the two base64 reads, the signature, the URL shape, then the
/// file name and the `Referer` the fetch would send.
///
/// The suite is the link half of the route; `MediaProxyRouteTests` pins the answer over a socket.
/// What these pins can fail on: that the checks run in the reference's order — the empty URL read
/// before either decode, the digest decoded before the URL so an undecodable URL behind a readable
/// digest answers the URL message, the signature compared before the URL shape is read, and only the
/// URL-safe alphabet decoded, which is what a standard-alphabet value with `+` or `/` fails on; that
/// the etag is the SHA-256 of the URL bytes rather than of the encoded segment or of any other value
/// the link carries; that the file name is the base of the path with the two bases that name nothing
/// written as empty; and that the `Referer` table is the reference's, host for host, with the three
/// suffix rules and nothing for a host the table does not name.
@Suite struct MediaProxyLinkTests {
    /// The link side with the key the reference's own media proxy tests name, so the golden digest
    /// below is the one `TestMediaProxyLink` compares against.
    private let proxy = MediaProxy(options: MediaProxyOptions(mode: .httpOnly, customURL: nil,
        resourceTypes: ["image"], privateKey: Array("test".utf8),
        httpClientTimeout: .seconds(120)), baseURL: URL(string: "http://localhost")!)

    /// A valid link for `http://website/folder/image.png`.
    private let mediaURL = "http://website/folder/image.png"
    private let validDigest = "okK5PsdNY8F082UMQEAbLPeUFfbe2WnNfInNmR9T4WA="
    private let validEncodedURL = "aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlLnBuZw=="

    /// The two segments a link signed under this key carries for `url`.
    private func segments(for url: String) -> (digest: String, url: String) {
        (MediaProxy.encode(proxy.signature(of: Data(url.utf8))), MediaProxy.encode(Data(url.utf8)))
    }

    @Test func aSignedLinkNamesItsMediaURL() throws {
        let link = try MediaProxyLink.read(encodedDigest: validDigest, encodedURL: validEncodedURL,
            proxy: proxy)
        #expect(link.mediaURL == mediaURL)
        #expect(link.filename == "image.png")
        #expect(link.referer == "")
        // `crypto.HashFromBytes` hashes the URL as its bytes, so the encoded segment and the base64
        // of the digest are not what the etag is built from.
        #expect(link.etag == SHA256.hash(data: Data(mediaURL.utf8))
            .map { String(format: "%02x", $0) }.joined(), "the SHA-256 hex of the URL bytes")
    }

    @Test func theChecksRunInTheReferenceOrder() {
        // The URL segment is read for emptiness before either decode, so an empty URL answers the
        // missing URL even with a digest that could not be read.
        #expect(throws: MediaProxyLink.Refusal.noURL) {
            try MediaProxyLink.read(encodedDigest: "!!", encodedURL: "", proxy: proxy)
        }

        // Both segments are unreadable here, and the answer names the digest: the digest is read
        // before the URL, so a patch that swaps the two answers the URL message instead.
        #expect(throws: MediaProxyLink.Refusal.undecodableDigest) {
            try MediaProxyLink.read(encodedDigest: "!!", encodedURL: "!!", proxy: proxy)
        }

        // The other half of that order: a readable digest in front of an undecodable URL answers the
        // URL message, not the digest one.
        #expect(throws: MediaProxyLink.Refusal.undecodableURL) {
            try MediaProxyLink.read(encodedDigest: validDigest, encodedURL: "!!", proxy: proxy)
        }

        // A digest that reads as base64 but is not the signature of the URL is refused before the
        // URL itself is looked at, so a URL that would pass the shape checks answers the refusal.
        #expect(throws: MediaProxyLink.Refusal.forbidden) {
            try MediaProxyLink.read(encodedDigest: MediaProxy.encode(Data("nope".utf8)),
                encodedURL: validEncodedURL, proxy: proxy)
        }

        // `base64.URLEncoding` reads the URL-safe alphabet only, so a standard-alphabet value — here
        // one carrying both `+` and `/` — fails the read rather than decoding to bytes.
        #expect(throws: MediaProxyLink.Refusal.undecodableURL) {
            try MediaProxyLink.read(encodedDigest: MediaProxy.encode(Data("nope".utf8)),
                encodedURL: "a+b/", proxy: proxy)
        }
    }

    @Test func aSignedLinkToANonHTTPURLIsInvalid() throws {
        // Signed for the URL itself, so the signature check passes and the answer comes from the
        // URL's own shape: the scheme, the host, or the fact that it is not absolute at all.
        for url in ["ftp://website/a.png", "http:///a.png", "/relative.png"] {
            let (digest, encoded) = segments(for: url)
            #expect(throws: MediaProxyLink.Refusal.invalidURL) {
                try MediaProxyLink.read(encodedDigest: digest, encodedURL: encoded, proxy: proxy)
            }
        }
    }

    @Test func theFileNameIsThePathBase() throws {
        #expect(MediaProxyLink.baseName("") == ".")
        #expect(MediaProxyLink.baseName("/") == "/")
        #expect(MediaProxyLink.baseName("/a/b.png") == "b.png")
        #expect(MediaProxyLink.baseName("/a/b/") == "b",
            "the trailing slashes are dropped before the base is read")
        #expect(MediaProxyLink.baseName("///") == "/")

        // A path that names nothing keeps the base as it is not written: `.` and `/` are the two
        // values the reference's guard leaves the file name empty for.
        let (digest, encoded) = segments(for: "http://website/")
        let link = try MediaProxyLink.read(encodedDigest: digest, encodedURL: encoded, proxy: proxy)
        #expect(link.filename == "", "the base of an empty path is `.`")
    }

    // Ported from Miniflux internal/reader/rewrite/referer_override.go (GetRefererForURL).
    @Test func theRefererOverridesAreTheReferenceTable() {
        // Read on the host name the URL parse gives, which is the authority without a port.
        #expect(MediaProxyLink.referer(forHost: "appinn.com") == "https://appinn.com")
        #expect(MediaProxyLink.referer(forHost: "bjp.org.cn") == "https://bjp.org.cn")
        #expect(MediaProxyLink.referer(forHost: "cdnfile.sspai.com") == "https://sspai.com")
        #expect(MediaProxyLink.referer(forHost: "f.video.weibocdn.com") == "https://weibo.com")
        #expect(MediaProxyLink.referer(forHost: "i.pximg.net") == "https://www.pixiv.net")
        #expect(MediaProxyLink.referer(forHost: "img.hellogithub.com") == "https://hellogithub.com")
        #expect(MediaProxyLink.referer(forHost: "moyu.im") == "https://i.jandan.net")
        #expect(MediaProxyLink.referer(forHost: "www.parkablogs.com") == "https://www.parkablogs.com")

        // The three suffix rules, which an exact host above does not cover: the host has to be longer
        // than the rule, so `moyu.im` itself is answered by the exact match and not by the suffix.
        #expect(MediaProxyLink.referer(forHost: "x.cdninstagram.com") == "https://www.instagram.com")
        #expect(MediaProxyLink.referer(forHost: "a.moyu.im") == "https://i.jandan.net")
        #expect(MediaProxyLink.referer(forHost: "b.sinaimg.cn") == "https://weibo.com")

        #expect(MediaProxyLink.referer(forHost: "example.com") == "")
    }

    /// `base64.URLEncoding` reads groups of four with `=` only at the end; Foundation's decoder on its
    /// own also reads `AA=A` and `AAAA=`, which Go refuses.
    @Test func theDecodeIsGoStrictURLSafeBase64() {
        #expect(MediaProxy.decode("AA==") == Data([0]))
        #expect(MediaProxy.decode("AAA=") == Data([0, 0]))
        #expect(MediaProxy.decode("-_-_") == Data([0xFB, 0xFF, 0xBF]))
        #expect(MediaProxy.decode("AA=A") == nil)
        #expect(MediaProxy.decode("AAAA=") == nil)
        #expect(MediaProxy.decode("AAA") == nil)
        #expect(MediaProxy.decode("A===") == nil)
        #expect(MediaProxy.decode("+/AA") == nil)
    }

    /// Go's client writes the escaped path on the wire, so a signed URL with a space in its path is
    /// requested as `%20`; the media URL itself stays the value the link carries.
    @Test func aPathWithASpaceIsRequestedEscaped() throws {
        let url = "http://website/a b.png"
        let parts = segments(for: url)
        let link = try MediaProxyLink.read(encodedDigest: parts.digest, encodedURL: parts.url, proxy: proxy)
        #expect(link.mediaURL == url)
        #expect(link.requestURL == "http://website/a%20b.png")
        #expect(link.filename == "a b.png")
    }
}
