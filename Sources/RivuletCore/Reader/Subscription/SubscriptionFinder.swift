// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/reader/subscription/finder.go (`FindSubscriptions`) (Apache-2.0);
// adapted for Swift/SQLite.

import Foundation

/// Finds the feed URLs a page offers, in the reference's order.
///
/// First the page is fetched, and then:
///
/// 1. If the document is already a feed, the answer is the URL the response came from — a different
///    answer from the URL this call was given for a page that was redirected.
/// 2. The base is the `href` of the first `<base>` in the head when that value is absolute, and the
///    website URL otherwise.
/// 3. From here on the website URL is the canonical one: the `href` of the first canonical link in
///    the head, resolved against the base, or the URL this call was given when the head has no such
///    link.
/// 4. A YouTube URL answers the feeds its path names, and a GitHub URL answers the feeds its path
///    names; both build the URLs rather than fetch them. If either answers something, that is the
///    answer, and the scan does not run.
/// 5. Otherwise the scan reads the `link` elements the document offers, resolving them against the
///    base.
///
/// The reference has two steps this port does not: RSS-Bridge, which has no setting to read here, and
/// the well-known feed paths, which is a later task. A URL the parse cannot read answers nothing here,
/// where the reference reports it to its caller as `error.invalid_site_url`. Both are recorded in
/// `docs/parity.md`, as is the fact that the reference's subscription value also carries a title and a
/// format that nothing in this port uses.
public struct SubscriptionFinder: Sendable {
    private let fetcher: Fetcher
    private let builder: FetchRequestBuilder

    /// Creates the finder around the fetcher and the options the request is built from.
    public init(fetcher: Fetcher, options: FetcherOptions) {
        self.fetcher = fetcher
        self.builder = FetchRequestBuilder(options: options)
    }

    /// The feed URLs the page offers, in the order the steps above answer them.
    ///
    /// - Parameter websiteURL: The URL the request was for, which is the website URL the canonical
    ///   step starts from and the base the scan resolves against when the head names no other base.
    /// - Throws: the failure the response reports, which is what the reference hands its caller and
    ///   what the handler answers 500 for.
    public func findFeedURLs(from websiteURL: String) async throws -> [String] {
        let response = try await fetcher.fetch(builder.build(url: websiteURL,
            userAgent: builder.options.userAgent))
        if let error = response.error() { throw error }

        let detected = FeedFormatDetector.detect(response.body)
        if detected.format != .unknown { return [response.effectiveURL.absoluteString] }

        let baseURL = SubscriptionDocumentLinks.baseURL(document: response.body,
            contentType: response.contentType, websiteURL: websiteURL)
        let canonicalURL = SubscriptionDocumentLinks.canonicalURL(document: response.body,
            contentType: response.contentType, websiteURL: websiteURL, baseURL: baseURL)

        let youTubeFeeds = SubscriptionSiteFeeds.youTube(canonicalURL)
        if !youTubeFeeds.isEmpty { return youTubeFeeds }
        let gitHubFeeds = SubscriptionSiteFeeds.gitHub(canonicalURL)
        if !gitHubFeeds.isEmpty { return gitHubFeeds }

        return SubscriptionDocumentLinks.feedURLs(document: response.body,
            contentType: response.contentType, documentURL: baseURL)
    }
}
