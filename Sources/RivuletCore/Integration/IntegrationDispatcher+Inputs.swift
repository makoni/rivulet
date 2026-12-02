// Ported from Miniflux internal/integration/integration.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// What the read half of a push answers: the settings, the feed row, the rows in the order of the
/// hashes, and their attachments grouped by entry.
///
/// `PushRead` keeps the three cases the read can answer with, so the caller can tell a failing settings
/// read — the reference logs its own message for that case — from the case where no branch could run.
enum PushRead: Sendable {
    /// The settings read failed; the message is the failure as the reference would print it.
    case settingsFailed(String)

    /// Nothing to run: no branch's flag is on, or the feed row is not there.
    case nothingToRun

    /// The rows, read on one connection.
    case inputs(PushInputs)
}

/// One push run's inputs.
struct PushInputs: Sendable {
    /// The account's settings.
    let settings: IntegrationSettings

    /// The feed row, which carries the per-feed flags and the per-feed overrides.
    let feed: Feed

    /// The entries, in the order of the hashes the caller was given.
    let entries: [Entry]

    /// The attachments, grouped by entry id.
    let enclosures: [Int: [Enclosure]]

    /// The title of the category the feed's row names.
    let categoryTitle: String

    /// Creates the inputs.
    init(settings: IntegrationSettings, feed: Feed, entries: [Entry], enclosures: [Int: [Enclosure]],
        categoryTitle: String) {
        self.settings = settings
        self.feed = feed
        self.entries = entries
        self.enclosures = enclosures
        self.categoryTitle = categoryTitle
    }
}

/// The row-to-input conversion the dispatcher uses: the values `model.Feed` and `model.Entry` carry when
/// the providers read them.
extension IntegrationDispatcher {
    /// `model.Feed` as the providers read it, from the row as it stands.
    static func notificationFeed(from feed: Feed, categoryTitle: String) -> NotificationFeed {
        NotificationFeed(id: feed.id ?? 0, userID: feed.userID, categoryID: feed.categoryID,
            categoryTitle: categoryTitle, feedURL: feed.url, siteURL: feed.siteURL,
            title: feed.title, checkedAt: feed.fetchedAt ?? 0)
    }

    /// `model.Entry` as the providers read it: the reading time is the same estimate
    /// ``RestV1Shape/entryDocument(_:)`` writes, `changed_at` is this port's `updated_at`, and the
    /// attachment's `user_id` is the entry's user, because the reference writes that column from the
    /// entry.
    static func notificationEntry(from entry: Entry, enclosures: [Enclosure]) -> NotificationEntry {
        NotificationEntry(id: entry.id ?? 0, userID: entry.userID, feedID: entry.feedID,
            status: entry.status.rawValue, hash: entry.hash, title: entry.title, url: entry.url,
            publishedAt: entry.publishedAt, createdAt: entry.createdAt, changedAt: entry.updatedAt,
            content: entry.content, author: entry.author, starred: entry.starred,
            readingTime: ReadingTime.estimate(content: entry.content),
            enclosures: enclosures.map { attachment in
                NotificationEnclosure(id: attachment.id ?? 0, userID: entry.userID,
                    entryID: attachment.entryID, url: attachment.url, mimeType: attachment.mimeType,
                    size: attachment.size)
            })
    }
}
