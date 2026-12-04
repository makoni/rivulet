// Ported from Miniflux internal/reader/scraper/scraper.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import SwiftSoup

/// Reads a page and answers what the page's base URL is and what content the extraction produces.
///
/// Ported from `ScrapeWebsite` (`internal/reader/scraper/scraper.go`): the failure the response carries
/// is reported as it is, the content-type rule is checked before the document is read, the page is the
/// URL the response came from after redirects, and the rules the feed row carries — or the table answer
/// for that page when the row carries none — are applied only when the page is still on the host the
/// entry named; otherwise readability reads the page. What is not ported is the minification the
/// reference applies to the extracted content, recorded in `docs/parity.md`.
///
/// An extraction that fails — the parser refusing a document past its limit on the open elements —
/// does not fail this path: `ScrapeWebsite` drops that error and answers the page with no content,
/// which is what keeps the content the feed carried.
public struct Scraper: Sendable {
    private let fetcher: Fetcher
    private let options: FetcherOptions

    /// Creates a scraper around the fetcher and the options its request is built from.
    public init(fetcher: Fetcher, options: FetcherOptions) {
        self.fetcher = fetcher
        self.options = options
    }

    /// Fetches `pageURL` and answers the page's base URL and the content the extraction produced.
    ///
    /// - Parameters:
    ///   - pageURL: The page to read.
    ///   - rules: The selectors the feed row carries; empty means the table answer for the page.
    ///   - userAgent: The user agent the feed row carries; empty means the configured one, the
    ///     reference's `WithUserAgent` precedence.
    /// - Returns: The base URL — the head's first absolute `<base href>`, otherwise the page as the
    ///   response came from, which is what the caller sanitizes against — and the content: what the
    ///   rules select, or what readability extracts when the rules do not apply to the page. The
    ///   content is empty when the rules select nothing or when the parser refuses the document.
    /// - Throws: The fetch failure the response carries and ``ScraperError/notHTML(_:)`` for a resource
    ///   that is not an HTML document; the failure of a document the parser refuses is not thrown, as
    ///   `ScrapeWebsite` drops it.
    public func scrape(pageURL: String, rules: String, userAgent: String = "") async throws
        -> (baseURL: String, content: String) {
        let response = try await fetcher.fetch(
            try FetchRequestBuilder(options: options).build(url: pageURL, userAgent: userAgent))

        if let error = response.error() {
            throw error
        }

        let contentType = response.contentType.lowercased()
        guard contentType.hasPrefix("text/html") || contentType.hasPrefix("application/xhtml+xml")
        else {
            throw ScraperError.notHTML(response.contentType)
        }

        // The entry URL could redirect somewhere else, so the page is the URL the response came from.
        let sameSite = URLRules.domain(pageURL) == URLRules.domain(response.effectiveURL.absoluteString)
        let page = response.effectiveURL.absoluteString
        let selectors = rules.isEmpty ? ScraperRules.predefined(for: page) : rules
        let html = String(decoding: FeedCharset.decode(response.body, contentType: response.contentType),
            as: UTF8.self)

        let found: (baseURL: String, content: String)
        do {
            if sameSite, !selectors.isEmpty {
                found = try extract(try ScraperDocument.parse(html), rules: selectors)
            } else {
                // The rules do not apply to this page, so readability reads it, as `ScrapeWebsite`
                // does; its article is never empty.
                found = try Readability.extractContent(html)
            }
        } catch {
            // `ScrapeWebsite` assigns the extraction's failure to `err` and returns `nil` all the same:
            // the page with no content, so the caller keeps the content the feed carried. The one
            // failure the extraction has here is a document past the parser's open-element limit.
            return (page, "")
        }

        return (found.baseURL.isEmpty ? page : found.baseURL, found.content)
    }

    /// The rules applied to the parsed document: the head's first `<base href>`, kept only when it is
    /// absolute, and the outer HTML of every element the selectors answer, concatenated in document
    /// order. Port of the reference's `findContentUsingCustomRules`. A selector that cannot be read
    /// selects nothing, as `goquery`'s `Find` answers an empty selection for it, and the writer is the
    /// port's renderer — `goquery`'s `OuterHtml` — not SwiftSoup's pretty-printing `outerHtml()`.
    private func extract(_ document: Document, rules: String) throws
        -> (baseURL: String, content: String) {
        var content = ""
        for element in (try? document.select(rules)) ?? Elements() {
            content += ReadabilityRender.outerHTML(of: element)
        }

        return (try ScraperDocument.baseURL(of: document), content)
    }
}
