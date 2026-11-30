// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/mediaproxy (`url.go`, `rewriter.go`) and internal/model
// (`Enclosure.ProxifyEnclosureURL`) (Apache-2.0); adapted for Swift/SQLite.

import Crypto
import Foundation

/// The media proxy's link side: the rewrite the client APIs apply to an entry's content and its
/// attachment urls before they answer, and the signature the `/proxy/` route checks.
///
/// A link to the built-in route is `BASE_URL` followed by `/proxy/`, the URL-safe base64 of the
/// HMAC-SHA256 of the media URL under ``MediaProxyOptions/privateKey``, a slash, and the URL-safe
/// base64 of the media URL itself. With ``MediaProxyOptions/customURL`` set, a link is that URL
/// joined with the base64 of the media URL, with no signature.
public struct MediaProxy: Sendable {
    /// The options the links are built with.
    public let options: MediaProxyOptions

    /// `config.Opts.RootURL()`: the base URL without its path.
    private let rootURL: String

    /// `config.Opts.BasePath()`: the path of the base URL.
    private let basePath: String

    /// Creates the link side for the options and the server's public base URL (`BASE_URL`, already
    /// read without its trailing slash).
    public init(options: MediaProxyOptions, baseURL: URL) {
        self.options = options
        let value = baseURL.absoluteString
        if var parsed = try? ParsedURL.parse(value) {
            basePath = parsed.path
            parsed.path = ""
            parsed.rawPath = ""
            rootURL = parsed.description
        } else {
            basePath = ""
            rootURL = value
        }
    }

    /// `RewriteDocumentWithAbsoluteProxyURL`: the document with its media links pointed at the
    /// proxy, by the mode and the resource types.
    public func rewriteDocument(_ document: String) -> String {
        MediaProxyRewriter.rewrite(document, mode: options.mode, resourceTypes: options.resourceTypes,
            proxify: proxifyAbsoluteURL)
    }

    /// `Enclosure.ProxifyEnclosureURL`: the attachment url pointed at the proxy when its MIME type
    /// is one of the proxied resource types and the mode covers its scheme, and unchanged otherwise.
    public func enclosureURL(_ url: String, mimeType: String) -> String {
        guard MediaProxyRewriter.shouldProxify(url, mimeType: mimeType, mode: options.mode,
            resourceTypes: options.resourceTypes) else { return url }
        return proxifyAbsoluteURL(url)
    }

    /// The HMAC-SHA256 of `bytes` under the private key: the digest a built-in link carries.
    public func signature(of bytes: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: bytes, using: SymmetricKey(data: options.privateKey)))
    }

    /// `hmac.Equal(decodedDigest, expectedMAC)`: whether `digest` is the signature of `bytes`,
    /// compared in constant time.
    func isSignature(_ digest: Data, of bytes: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(digest, authenticating: bytes,
            using: SymmetricKey(data: options.privateKey))
    }

    /// `ProxifyRelativeURL`: the built-in link's path under the base path, or the custom link.
    func proxifyRelativeURL(_ mediaURL: String) -> String {
        if mediaURL.isEmpty { return "" }
        if let customURL = options.customURL { return proxifyWithCustomProxy(mediaURL, customURL: customURL) }

        let bytes = Data(mediaURL.utf8)
        return basePath + "/proxy/" + Self.encode(signature(of: bytes)) + "/" + Self.encode(bytes)
    }

    /// `ProxifyAbsoluteURL`: the relative link joined to the root URL, or the custom link; the media
    /// URL itself when the join fails.
    func proxifyAbsoluteURL(_ mediaURL: String) -> String {
        if mediaURL.isEmpty { return "" }
        if let customURL = options.customURL { return proxifyWithCustomProxy(mediaURL, customURL: customURL) }
        return (try? URLJoinPath.join(baseURL: rootURL, path: proxifyRelativeURL(mediaURL))) ?? mediaURL
    }

    /// `proxifyURLWithCustomProxy`: the custom URL joined with the encoded media URL.
    private func proxifyWithCustomProxy(_ mediaURL: String, customURL: String) -> String {
        (try? URLJoinPath.join(baseURL: customURL, path: Self.encode(Data(mediaURL.utf8)))) ?? mediaURL
    }

    /// `base64.URLEncoding.EncodeToString`: the URL-safe alphabet, with padding.
    static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }

    /// `base64.URLEncoding.DecodeString`: the URL-safe alphabet in groups of four, with `=` only as
    /// the padding of the last group, or `nil` for a value outside it. Foundation's decoder alone
    /// accepts a padding Go refuses, such as `AA=A`, so the shape is checked first.
    static func decode(_ value: String) -> Data? {
        let bytes = Array(value.utf8)
        guard bytes.count % 4 == 0 else { return nil }
        let padding = bytes.reversed().prefix { $0 == UInt8(ascii: "=") }.count
        for byte in bytes.dropLast(padding) {
            switch byte {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
                continue
            default:
                return nil
            }
        }
        let standard = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: standard)
    }
}
