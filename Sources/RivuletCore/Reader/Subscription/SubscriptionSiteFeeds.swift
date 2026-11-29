// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/reader/subscription/finder.go (Apache-2.0); adapted for
// Swift/SQLite.

import Foundation

/// The two site handlers the reference runs between the canonical URL and the HTML scan, each fed
/// the canonical value rather than the URL the call was given. Both answer the URLs they build from
/// the value the reference decoded, so neither fetches anything, and the first one that answers ends
/// the discovery before the scan runs.
///
/// A URL this layer cannot parse answers nothing, where the reference reports `error.invalid_site_url`
/// to its caller — the difference `docs/parity.md` records. The titles the reference's subscription
/// value carries ("Channel", "Videos", the user name, and the rest) are not part of this port's
/// answer, which is a list of URLs.
enum SubscriptionSiteFeeds {
    /// The three playlist prefixes a channel page answers with, in the reference's order: videos,
    /// short videos and live streams.
    private static let youTubePlaylistPrefixes = ["UULF", "UUSH", "UULV"]

    /// The reference's own feed host, which the answers are built on rather than fetched from.
    private static let youTubeFeedHost = "https://www.youtube.com/feeds/videos.xml?"

    /// The feeds a YouTube page has: a path carrying `channel/UC` answers the channel feed and then
    /// the three playlists; a `watch` or `playlist` page answers the one playlist its `list` value
    /// names, and an empty value answers nothing; anything else answers nothing.
    static func youTube(_ websiteURL: String) -> [String] {
        guard let parsed = try? ParsedURL.parse(websiteURL),
            parsed.host.hasSuffix("youtube.com") else {
            return []
        }

        // `strings.Cut` cuts at the first occurrence, so `UC` belongs to the separator and is written
        // back as part of the id, and the prefix test reads the decoded path the parse produced.
        if let cut = parsed.path.range(of: "channel/UC") {
            let baseID = String(parsed.path[cut.upperBound...])
            var feeds = [Self.youTubeFeedHost + "channel_id=UC" + baseID]
            for playlist in youTubePlaylistPrefixes {
                feeds.append(Self.youTubeFeedHost + "playlist_id=" + playlist + baseID)
            }
            return feeds
        }

        if parsed.path.hasPrefix("/watch") || parsed.path.hasPrefix("/playlist") {
            let playlistID = parsed.query().values["list"]?.first ?? ""
            if !playlistID.isEmpty { return [Self.youTubeFeedHost + "playlist_id=" + playlistID] }
        }

        return []
    }

    /// The feeds a GitHub page has: one segment is the profile's activity feed, two segments are the
    /// repository's three feeds, and anything else — the root page included — answers nothing. Only the
    /// first three segments are read, because the reference splits with `SplitN` for the same reason.
    static func gitHub(_ websiteURL: String) -> [String] {
        guard let parsed = try? ParsedURL.parse(websiteURL),
            parsed.host == "github.com" || parsed.host == "www.github.com" else {
            return []
        }

        let path = parsed.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty { return [] }
        let segments = path.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)

        switch segments.count {
        case 1:
            return ["https://github.com/\(segments[0]).atom"]
        case 2:
            let repository = "https://github.com/\(segments[0])/\(segments[1])/"
            return [repository + "commits.atom", repository + "releases.atom",
                repository + "tags.atom"]
        default:
            return []
        }
    }
}
