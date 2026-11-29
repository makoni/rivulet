import Foundation
import Testing
@testable import RivuletCore

/// The two site handlers the reference runs between the canonical URL and the HTML scan, ported
/// from `internal/reader/subscription/finder.go` (`findSubscriptionsFromYouTube` and
/// `findSubscriptionsFromGitHub`) at `c4d54f87`. Both are read here as pure URL logic: the answers
/// are built from the URL the reference decoded, so nothing is fetched — which is what the
/// integration pin that reads the handlers end to end depends on.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the YouTube domain
/// test is the `youtube.com` suffix rather than the whole host, which a patch that compared the host
/// exactly fails on `www.youtube.com`, while the GitHub domain test is the two hosts compared
/// exactly, which a patch that read the same suffix rule fails on `notgithub.com`; the channel
/// branch cuts the id at the first `channel/UC` and answers the channel feed before the three
/// playlists in the reference's order, which a patch that reordered them or cut later in the path
/// fails on; the playlist branch reads the path prefix before the query, so the query is read by
/// name — the case with `t` before `v` is what a patch that took the first value of the query would
/// answer differently; an empty playlist id answers nothing, which a patch that built the URL anyway
/// fails on; the GitHub path is trimmed of its separators before the split, which the two
/// trailing-slash cases pin, the split keeps at most three segments, which the two deep cases pin,
/// and the one-, two- and three-or-more-segment answers are one feed, three feeds and nothing.
///
/// What these pins cannot show: the reference reports a URL its parse cannot read as an error to its
/// caller, while this port answers nothing — the difference `docs/parity.md` records — so the two
/// invalid-URL scenarios the upstream tests carry pin only the answer. The YouTube half is pinned by
/// the case that names an input where a patch testing the domain on the value as it was read, rather
/// than on the parsed host, would answer a channel feed; the GitHub half has no input that can tell
/// the two readings apart, so it is recorded rather than pinned. The titles the reference's
/// subscription value carries — "Channel", "Videos", "Short videos", "Live streams", the user name,
/// "Commits", "Releases", "Tags" — are not part of this port's value, and the reference's logging has
/// no layer here.
@Suite struct SubscriptionSiteFeedsTests {
    private struct Scenario {
        var name: String
        var websiteURL: String
        var expected: [String]
    }

    private static let youTubeScenarios: [Scenario] = [
        Scenario(name: "video URL", websiteURL: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            expected: []),
        Scenario(name: "video URL with position argument",
            websiteURL: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=1", expected: []),
        Scenario(name: "video URL with position argument before the video id",
            websiteURL: "https://www.youtube.com/watch?t=1&v=dQw4w9WgXcQ", expected: []),
        Scenario(name: "channel URL",
            websiteURL: "https://www.youtube.com/channel/UC-Qj80avWItNRjkZ41rzHyw",
            expected: [
                "https://www.youtube.com/feeds/videos.xml?channel_id=UC-Qj80avWItNRjkZ41rzHyw",
                "https://www.youtube.com/feeds/videos.xml?playlist_id=UULF-Qj80avWItNRjkZ41rzHyw",
                "https://www.youtube.com/feeds/videos.xml?playlist_id=UUSH-Qj80avWItNRjkZ41rzHyw",
                "https://www.youtube.com/feeds/videos.xml?playlist_id=UULV-Qj80avWItNRjkZ41rzHyw",
            ]),
        Scenario(name: "channel URL with a name", websiteURL: "https://www.youtube.com/@ABCDEFG",
            expected: []),
        Scenario(name: "playlist URL",
            websiteURL: "https://www.youtube.com/playlist?list=PLOOwEPgFWm_NHcQd9aCi5JXWASHO_n5uR",
            expected: [
                "https://www.youtube.com/feeds/videos.xml?playlist_id=PLOOwEPgFWm_NHcQd9aCi5JXWASHO_n5uR",
            ]),
        Scenario(name: "playlist URL with a video id",
            websiteURL: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLOOwEPgFWm_N42HlCLhqyJ0ZBWr5K1QDM",
            expected: [
                "https://www.youtube.com/feeds/videos.xml?playlist_id=PLOOwEPgFWm_N42HlCLhqyJ0ZBWr5K1QDM",
            ]),
        Scenario(name: "playlist URL with a video id and an index argument",
            websiteURL: "https://www.youtube.com/watch?v=6IutBmRJNLk&list=PLOOwEPgFWm_NHcQd9aCi5JXWASHO_n5uR&index=4",
            expected: [
                "https://www.youtube.com/feeds/videos.xml?playlist_id=PLOOwEPgFWm_NHcQd9aCi5JXWASHO_n5uR",
            ]),
        Scenario(name: "empty playlist id", websiteURL: "https://www.youtube.com/playlist?list=",
            expected: []),
        Scenario(name: "non-youtube URL",
            websiteURL: "https://www.example.com/channel/UC-Qj80avWItNRjkZ41rzHyw", expected: []),
        // Upstream reports this one as `error.invalid_site_url`; here a URL the parse cannot read
        // answers nothing, which is the difference `docs/parity.md` records.
        Scenario(name: "invalid URL", websiteURL: "https://example|org/", expected: []),
        // The same difference, on an input that can pin the parse guard: a patch that tested the
        // domain on the value as it was read answered a channel feed here, because the raw string
        // ends with `youtube.com` and its path part carries `channel/UC`.
        Scenario(name: "URL the parse cannot read, whose raw value looks like a channel page",
            websiteURL: "https://x:bad/youtube.com/channel/UC-Qj80avWItNRjkZ41rzHyw", expected: []),
    ]

    private static let gitHubScenarios: [Scenario] = [
        Scenario(name: "user profile", websiteURL: "https://github.com/jvoisin",
            expected: ["https://github.com/jvoisin.atom"]),
        Scenario(name: "organization profile", websiteURL: "https://github.com/miniflux",
            expected: ["https://github.com/miniflux.atom"]),
        Scenario(name: "user profile with a trailing slash",
            websiteURL: "https://github.com/jvoisin/", expected: ["https://github.com/jvoisin.atom"]),
        Scenario(name: "user profile served from the www subdomain",
            websiteURL: "https://www.github.com/jvoisin",
            expected: ["https://github.com/jvoisin.atom"]),
        Scenario(name: "repository", websiteURL: "https://github.com/miniflux/v2",
            expected: [
                "https://github.com/miniflux/v2/commits.atom",
                "https://github.com/miniflux/v2/releases.atom",
                "https://github.com/miniflux/v2/tags.atom",
            ]),
        Scenario(name: "repository with a trailing slash",
            websiteURL: "https://github.com/miniflux/v2/",
            expected: [
                "https://github.com/miniflux/v2/commits.atom",
                "https://github.com/miniflux/v2/releases.atom",
                "https://github.com/miniflux/v2/tags.atom",
            ]),
        Scenario(name: "deeper repository path",
            websiteURL: "https://github.com/miniflux/v2/blob/main/README.md", expected: []),
        Scenario(name: "arbitrary deep path",
            websiteURL: "https://github.com/jvoisin/mat2/test/something/wrong/lol", expected: []),
        Scenario(name: "root page", websiteURL: "https://github.com/", expected: []),
        Scenario(name: "root page without the path", websiteURL: "https://github.com", expected: []),
        Scenario(name: "non-github URL", websiteURL: "https://example.org/jvoisin", expected: []),
        Scenario(name: "domain that merely ends with github.com",
            websiteURL: "https://notgithub.com/jvoisin", expected: []),
        // Upstream reports this one as `error.invalid_site_url`; here a URL the parse cannot read
        // answers nothing. No input can tell the two readings apart for this handler, because its
        // domain test compares the whole host, so this case pins the answer only.
        Scenario(name: "invalid URL", websiteURL: "https://github|com/", expected: []),
    ]

    /// `TestFindYoutubeFeed`
    @Test func youTubePagesAnswerTheFeedsTheReferenceBuildsFromTheUrl() {
        for scenario in Self.youTubeScenarios {
            #expect(SubscriptionSiteFeeds.youTube(scenario.websiteURL) == scenario.expected,
                "unexpected answer for \(scenario.name): \(scenario.websiteURL)")
        }
    }

    /// `TestFindGitHubFeed`
    @Test func gitHubPagesAnswerTheFeedsTheReferenceBuildsFromTheUrl() {
        for scenario in Self.gitHubScenarios {
            #expect(SubscriptionSiteFeeds.gitHub(scenario.websiteURL) == scenario.expected,
                "unexpected answer for \(scenario.name): \(scenario.websiteURL)")
        }
    }
}
