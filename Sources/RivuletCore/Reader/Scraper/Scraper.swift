// Ported from Miniflux internal/reader/scraper/scraper.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import SwiftSoup

/// Reads a page and answers what the scraper rules select from it.
///
/// Ported from `ScrapeWebsite` (`internal/reader/scraper/scraper.go`): the failure the response carries
/// is reported as it is, the content-type rule is checked before the document is read, the page is the
/// URL the response came from after redirects, and the rules the feed row carries — or the table answer
/// for that page when the row carries none — are applied only when the page is still on the host the
/// entry named.
///
/// What the reference does with readability is not ported: when the rules do not apply to the page, the
/// content answered here is empty, which is the signal the caller reads as "keep the content the feed
/// carried", as `docs/parity.md` records. The reference also minifies what it extracts, which this port
/// does not.
public struct Scraper: Sendable {
    private let fetcher: Fetcher
    private let options: FetcherOptions

    /// Creates a scraper around the fetcher and the options its request is built from.
    public init(fetcher: Fetcher, options: FetcherOptions) {
        self.fetcher = fetcher
        self.options = options
    }

    /// Fetches `pageURL` and answers the page's base URL and the content the rules select.
    ///
    /// - Parameters:
    ///   - pageURL: The page to read.
    ///   - rules: The selectors the feed row carries; empty means the table answer for the page.
    ///   - userAgent: The user agent the feed row carries; empty means the configured one, the
    ///     reference's `WithUserAgent` precedence.
    /// - Returns: The base URL — the head's first absolute `<base href>`, otherwise the page as the
    ///   response came from, which is what the caller sanitizes against — and the selected content,
    ///   empty when the rules do not apply to the page.
    /// - Throws: The fetch failure the response carries, ``ScraperError/notHTML(_:)`` for a resource
    ///   that is not an HTML document, and the failure of a document that cannot be parsed.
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

        guard sameSite, !selectors.isEmpty else {
            // Readability is not ported, so nothing is selected: the empty content is what the caller
            // keeps, and the base URL is the page itself.
            return (page, "")
        }

        let found = try extract(SwiftSoup.parse(html), rules: selectors)
        return (found.baseURL.isEmpty ? page : found.baseURL, found.content)
    }

    /// The rules applied to the parsed document: the head's first `<base href>`, kept only when it is
    /// absolute, and the outer HTML of every element the selectors answer, concatenated in document
    /// order. Port of the reference's `findContentUsingCustomRules`. A selector that cannot be read
    /// selects nothing, as `goquery`'s `Find` answers an empty selection for it.
    private func extract(_ document: SwiftSoup.Document, rules: String) throws
        -> (baseURL: String, content: String) {
        var baseURL = ""
        if let base = try document.select("head base").first() {
            let href = try base.attr("href").trimmingCharacters(in: .whitespaces)
            if URLRules.isAbsoluteURL(href) { baseURL = href }
        }

        var content = ""
        for element in (try? document.select(rules)) ?? Elements() {
            content += try element.outerHtml()
        }

        return (baseURL, content)
    }
}
