// Ported from Miniflux internal/model (`Feed`, `Entry`, `Enclosure`, as the integration providers
// read them; Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// The feed a notification names: what the reference's providers read from `model.Feed`.
///
/// The reference reads the fields the feed struct declares, and this port has columns for all of them
/// except the category, which the reference resolves through the feed's `category_id`. Only the fields
/// the providers read are here. `checkedAt` is seconds, the value `feed.checked_at` holds.
public struct NotificationFeed: Sendable, Equatable {
    /// The feed row's id.
    public var id: Int

    /// The account that owns the feed.
    public var userID: Int

    /// The category id the feed's row carries.
    public var categoryID: Int

    /// The title of the category the `categoryID` names, which the reference reads from the joined
    /// category row.
    public var categoryTitle: String

    /// The feed url the row holds.
    public var feedURL: String

    /// The site url the row holds.
    public var siteURL: String

    /// The feed's title.
    public var title: String

    /// The last check time, in seconds — `feed.CheckedAt`.
    public var checkedAt: Int

    /// Creates a feed.
    public init(id: Int, userID: Int, categoryID: Int, categoryTitle: String, feedURL: String,
        siteURL: String, title: String, checkedAt: Int) {
        self.id = id
        self.userID = userID
        self.categoryID = categoryID
        self.categoryTitle = categoryTitle
        self.feedURL = feedURL
        self.siteURL = siteURL
        self.title = title
        self.checkedAt = checkedAt
    }
}

/// One attachment, as `model.Enclosure` writes it.
public struct NotificationEnclosure: Sendable, Equatable {
    /// The enclosure row's id.
    public var id: Int

    /// The account that owns the enclosure, which is the entry's user, because the reference writes
    /// the column from the entry.
    public var userID: Int

    /// The entry the enclosure belongs to.
    public var entryID: Int

    /// The enclosure url.
    public var url: String

    /// The media type the row holds.
    public var mimeType: String

    /// The size in bytes.
    public var size: Int

    /// Creates an enclosure.
    public init(id: Int, userID: Int, entryID: Int, url: String, mimeType: String, size: Int) {
        self.id = id
        self.userID = userID
        self.entryID = entryID
        self.url = url
        self.mimeType = mimeType
        self.size = size
    }
}

/// The entry a notification names: what the providers read from `model.Entry`.
///
/// The three times are seconds, as the entry rows hold them. The port has no columns for the
/// reference's `comments_url`, `share_code` or tags, so the providers write those as the empty string
/// and the empty list — the empty list because the reference's entries are built by `model.NewEntry`,
/// which makes the tag and enclosure slices empty rather than nil.
public struct NotificationEntry: Sendable, Equatable {
    /// The entry row's id.
    public var id: Int

    /// The account that owns the entry.
    public var userID: Int

    /// The feed the entry belongs to.
    public var feedID: Int

    /// The reading state, in the reference's wording.
    public var status: String

    /// The hash the row carries.
    public var hash: String

    /// The entry's title.
    public var title: String

    /// The entry's url.
    public var url: String

    /// The published time, in seconds.
    public var publishedAt: Int

    /// The created time, in seconds.
    public var createdAt: Int

    /// The changed time, in seconds — the reference's `ChangedAt`, which this port's `updated_at`
    /// column holds.
    public var changedAt: Int

    /// The content the notification writes.
    public var content: String

    /// The author the row carries.
    public var author: String

    /// Whether the entry is starred.
    public var starred: Bool

    /// The reading-time estimate for the content.
    public var readingTime: Int

    /// The enclosures read for the entry; the reference writes an empty list, never `null`, so this
    /// is a list even when there is none.
    public var enclosures: [NotificationEnclosure]

    /// Creates an entry.
    public init(id: Int, userID: Int, feedID: Int, status: String, hash: String, title: String,
        url: String, publishedAt: Int, createdAt: Int, changedAt: Int, content: String, author: String,
        starred: Bool, readingTime: Int, enclosures: [NotificationEnclosure]) {
        self.id = id
        self.userID = userID
        self.feedID = feedID
        self.status = status
        self.hash = hash
        self.title = title
        self.url = url
        self.publishedAt = publishedAt
        self.createdAt = createdAt
        self.changedAt = changedAt
        self.content = content
        self.author = author
        self.starred = starred
        self.readingTime = readingTime
        self.enclosures = enclosures
    }
}
