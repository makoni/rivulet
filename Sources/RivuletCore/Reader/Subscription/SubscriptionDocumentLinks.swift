// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/reader/subscription/finder.go (`findSubscriptionsFromWebPage`,
// `getBaseURL` and `findCanonicalURL`) (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// The bytes go through the charset layer, which answers unchanged for a document that is already
/// valid UTF-8, and then through the same HTML subset the sanitizer uses, so the scan sees what the
/// reference's `goquery` document sees for the cases here: a `link` inside a raw-text element is
/// text, not an element. The scan reads tokens rather than a tree, so a token is matched whatever the
/// tree would do with it — outside foreign content the reference's tree does not acknowledge the
/// self-closing flag, and `link` is a void element, so the pins assert the scan accepts that token
/// kind. The reference resolves each href against `getBaseURL`, which this file reads too, so the
/// scan is given the same base; a value the parse cannot read is skipped rather than failing the
/// document. The set is keyed by the resolved value, so two spellings that resolve to one value
/// answer once, and the value is the first one the scan read. "In the head" is every token before the
/// first `</head>` end tag or `<body>` start tag, the approximation `docs/parity.md` records.
enum SubscriptionDocumentLinks {
    /// The feed hrefs the document offers, in the order the tokens arrive.
    static func feedURLs(document: Data, contentType: String?, documentURL: String) -> [String] {
        let decoded = String(decoding: FeedCharset.decode(document, contentType: contentType),
            as: UTF8.self)
        let tokenizer = HTMLTokenizer(decoded)
        var read: Set<String> = []
        var urls: [String] = []

        while let token = tokenizer.next() {
            guard token.kind == .startTag || token.kind == .selfClosingStartTag,
                token.name == "link" else {
                continue
            }

            // The selector asks for the `type` attribute to be there, which a link with only a
            // relation is not; the two tests are the rules in `SubscriptionLinkRules`.
            guard let type = attribute("type", in: token),
                SubscriptionLinkRules.isAlternateLink(rel: attribute("rel", in: token) ?? ""),
                SubscriptionLinkRules.format(forType: type,
                    href: attribute("href", in: token) ?? "") != nil else {
                continue
            }

            // Without a value there is no subscription, and the value is the attribute as the
            // document holds it — not trimmed, which is what the reference compares too.
            guard let href = attribute("href", in: token), !href.isEmpty else { continue }

            guard let absolute = try? URLResolution.resolveToAbsolute(base: documentURL,
                relative: href) else {
                continue
            }
            if read.contains(absolute) { continue }
            read.insert(absolute)
            urls.append(absolute)
        }

        return urls
    }

    /// The base the reference's scan resolves against: `websiteURL` unless the head carries a `base`
    /// element whose `href` is absolute after the trim — the value is read as it was trimmed by the
    /// rule that tests it, which does not look past the scheme.
    static func baseURL(document: Data, contentType: String?, websiteURL: String) -> String {
        guard let href = headHref(document: document, contentType: contentType, name: "base",
            relation: nil) else {
            return websiteURL
        }
        let value = UnicodeSpace.trim(href)
        return URLRules.isAbsoluteURL(value) ? value : websiteURL
    }

    /// The website URL the steps after the canonical one read: the trimmed `href` of the first
    /// canonical link in the head, resolved against the base. A link the document does not have, a
    /// value empty after the trim, and a value the resolver cannot read are all the website URL.
    static func canonicalURL(document: Data, contentType: String?, websiteURL: String,
        baseURL: String) -> String {
        guard let href = headHref(document: document, contentType: contentType, name: "link",
            relation: "canonical") else {
            return websiteURL
        }
        let value = UnicodeSpace.trim(href)
        if value.isEmpty { return websiteURL }
        return (try? URLResolution.resolveToAbsolute(base: baseURL, relative: value)) ?? websiteURL
    }

    /// The `href` of the first element in the head that matches, or `nil` when the document has none —
    /// the selector that asks for the attribute is a test for it being there. "In the head" is every
    /// token before the first `</head>` end tag or `<body>` start tag, the approximation
    /// `docs/parity.md` records, because the reference's head is the tree node its parser builds. When
    /// `relation` is given, the element must carry it as the whole attribute, folded — the `i` flag of
    /// the selector, which is the same ASCII fold the parser's relation rule uses. The value is the
    /// attribute as the document holds it: the trim is applied by the two rules that read it.
    private static func headHref(document: Data, contentType: String?, name: String,
        relation: String?) -> String? {
        let decoded = String(decoding: FeedCharset.decode(document, contentType: contentType),
            as: UTF8.self)
        let tokenizer = HTMLTokenizer(decoded)

        while let token = tokenizer.next() {
            if (token.kind == .endTag && token.name == "head")
                || (token.kind == .startTag && token.name == "body") {
                break
            }
            guard token.kind == .startTag || token.kind == .selfClosingStartTag,
                token.name == name else {
                continue
            }
            if let relation, !AtomLink.equalFold(attribute("rel", in: token) ?? "", relation) {
                continue
            }
            return attribute("href", in: token)
        }

        return nil
    }

    /// The value of an attribute, or `nil` when the element does not have it — the selector branch
    /// that asks for `[type]` is a test for the attribute being present.
    private static func attribute(_ name: String, in token: HTMLToken) -> String? {
        token.attributes.first { $0.name == name }?.value
    }
}
