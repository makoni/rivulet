// Ported from Miniflux internal/integration/integration.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import Logging
import FluentKit

/// Sends what the reference's `PushEntries` and `SendEntry` send, for the five providers this port
/// builds clients for — webhook, ntfy, Apprise, Pushover and the Telegram bot.
///
/// The reference's other integration blocks are not ported, because this port has no settings for them.
/// The branch order is the reference's order, and each branch's failure is logged and the next branch
/// still runs, which is what the reference does in the blocks it has. The callers do not wait for the
/// send — that is the reference's `go`, and the difference is recorded in `docs/parity.md`.
///
/// ``SQLiteStorage/withConnection(_:)``: ``pushEntries(userID:feedID:entryHashes:)`` opens its own
/// checkout, while ``prepareSaveEntries(_:userID:entries:readsEnclosures:)`` runs on the caller's
/// connection, so the rows it reads are the rows the caller read before its own write.
public struct IntegrationDispatcher: Sendable {
    private let storage: SQLiteStorage
    /// Internal because the branches in `IntegrationDispatcher+Push.swift` send through it.
    let client: IntegrationHTTPClient
    private let logger: Logger
    /// The tracker the started sends run through, so ``shutdown()`` can drop a later start and cut short
    /// a running send. An actor, so the copies of this struct share the one tracker created here.
    private let sends: IntegrationSends

    /// Creates a dispatcher.
    ///
    /// - Parameters:
    ///   - storage: The storage the settings, the feed and the entries are read from.
    ///   - client: The integration client every provider sends through.
    ///   - logger: The logger the reference's `slog` calls write to.
    public init(storage: SQLiteStorage, client: IntegrationHTTPClient, logger: Logger) {
        self.storage = storage
        self.client = client
        self.logger = logger
        self.sends = IntegrationSends()
    }

    /// Starts the push for the hashes one refresh inserted, tracked by ``IntegrationSends`` so that
    /// ``shutdown()`` can drop a later start and cut short a running send. The start itself does not wait
    /// for the send, which is what the callers rely on; the send is
    /// ``pushEntries(userID:feedID:entryHashes:)``.
    ///
    /// - Parameters:
    ///   - userID: The account the settings and the rows belong to.
    ///   - feedID: The feed the entries belong to.
    ///   - entryHashes: The hashes the caller hands to the send.
    public func startPush(userID: Int, feedID: Int, entryHashes: [String]) async {
        await sends.start {
            await self.pushEntries(userID: userID, feedID: feedID, entryHashes: entryHashes)
        }
    }

    /// Starts the send for the prepared save-entry events, tracked by ``IntegrationSends`` the same way
    /// ``startPush(userID:feedID:entryHashes:)`` is. An empty list does nothing; the start itself does not
    /// wait for the send, which is what the callers rely on, so the caller answers before the send
    /// finishes, as the reference's `go` lets its handler do.
    ///
    /// - Parameter prepared: The events ``prepareSaveEntries(_:userID:entries:readsEnclosures:)`` read.
    public func startSaveEntries(_ prepared: [PreparedSaveEntry]) async {
        if prepared.isEmpty { return }

        await sends.start {
            await self.sendSaveEntries(prepared)
        }
    }

    /// Ends the tracker: starts made after this call are dropped, and the running sends are cancelled and
    /// awaited, so no send outlives this call.
    ///
    /// A cancelled send fails and is logged like any failed send, by the send's own failure path; this is
    /// the reference's goroutines being cut short at exit. The difference `docs/parity.md` records is that
    /// the port runs its sends through this tracker, so the cut-short send is logged here while the
    /// reference logs nothing at exit, and that a later start is dropped rather than sent through a client
    /// that is already closed.
    public func shutdown() async {
        await sends.shutdown()
    }

    /// `PushEntries` for the entries one refresh inserted.
    ///
    /// An empty `entryHashes` returns before anything is read; the reference reads the settings first and
    /// checks the count after, a difference `docs/parity.md` records. The settings decide whether any branch
    /// could run: when none can, nothing else is read. A failing settings read logs the reference's message
    /// for the refresh path and returns; any other read failure is logged and returns, because there is
    /// nothing to send.
    ///
    /// - Parameters:
    ///   - userID: The account the settings and the rows belong to.
    ///   - feedID: The feed the entries belong to, whose own flags and overrides the branches read.
    ///   - entryHashes: The hashes the refresh inserted, in the order it reports them; the send keeps
    ///     that order.
    public func pushEntries(userID: Int, feedID: Int, entryHashes: [String]) async {
        if entryHashes.isEmpty { return }

        switch await readPushInputs(userID: userID, feedID: feedID, entryHashes: entryHashes) {
        case .settingsFailed(let message):
            log(.error, "Fetching integrations failed; the refresh process will go on, but no integrations will run this time",
                metadata: ["user_id": .string("\(userID)"), "feed_id": .string("\(feedID)"),
                    "error": .string(message)])
        case .nothingToRun:
            break
        case .inputs(let inputs):
            await runPushBranches(inputs, userID: userID, feedID: feedID)
        }
    }

    /// The read `PushEntries` makes before its branches run. Any other read failure answers
    /// `nothingToRun` after this port's own line for it is logged — the reference reads nothing at this
    /// point, so it has no such line — and the caller runs no branch.
    private func readPushInputs(userID: Int, feedID: Int, entryHashes: [String]) async -> PushRead {
        do {
            return try await storage.withConnection { connection in
                let settings: IntegrationSettings
                do {
                    settings = try await IntegrationRepository(connection).settings(userID: userID)
                } catch {
                    return .settingsFailed(String(describing: error))
                }

                // The two branches that also need a feed flag still need this half, so the settings
                // alone decide whether the rows are read at all.
                guard settings.webhookEnabled || settings.ntfyEnabled || settings.appriseEnabled
                    || settings.pushoverEnabled || settings.telegramBotEnabled else {
                    return .nothingToRun
                }
                guard let feed = try await FeedRepository(connection).fetch(userID: userID, id: feedID) else {
                    return .nothingToRun
                }

                let entries = try await EntryRepository(connection)
                    .list(userID: userID, feedID: feedID, hashes: entryHashes)
                let enclosures = try await EntryRepository(connection)
                    .fetchEnclosures(entryIDs: entries.compactMap(\.id))
                let categoryTitle = try await CategoryRepository(connection)
                    .fetch(userID: userID, id: feed.categoryID)?.title ?? ""
                return .inputs(PushInputs(settings: settings, feed: feed, entries: entries,
                    enclosures: enclosures, categoryTitle: categoryTitle))
            }
        } catch {
            log(.error, "Unable to read the entries for the integrations",
                metadata: ["user_id": .string("\(userID)"), "feed_id": .string("\(feedID)"),
                    "error": .string("\(error)")])
            return .nothingToRun
        }
    }

    /// The first half of `SendEntry`: what will be sent for each row, read on the caller's connection
    /// before the caller's own write.
    ///
    /// An empty `entries` answers `[]` before anything is read, which is what the reference's caller does
    /// (`if len(entries) > 0`, where `entries` is the list of rows the request newly starred): with a
    /// failing settings read, a request that starred nothing answers "OK" in the reference and would
    /// answer the 500 here if the read ran first.
    ///
    /// The reference reads the settings after its write, so a failing read there answers the 500 with the
    /// write already done; here the read is the caller's first half, so the caller answers the 500 before
    /// writing. That difference is recorded in `docs/parity.md`. The rows are the rows as the caller read
    /// them, so the document carries the state before the star, as the reference's does. A row whose feed
    /// the read does not have is skipped; such a row cannot exist, because `entries.feed_id` references
    /// `feeds`, so no pin can reach the guard.
    ///
    /// `readsEnclosures` is whether the caller's own read loaded the attachments. The reference reads them on
    /// the Fever path because `GetEntry()` calls `EnclosuresByEntryID`
    /// (`internal/storage/entry_query_builder.go`), and not on the Google Reader path because `editTagHandler`
    /// reads the rows with `NewEntryQueryBuilder(userID).WithEntryIDs(itemIDs...).GetEntries()`, which has no
    /// `WithEnclosures()` (`internal/googlereader/handler.go`), leaving every row with the empty list
    /// `model.NewEntry()` makes (`internal/model/entry.go`). For `false` the document carries `[]` whatever the
    /// row has, and nothing is read for the attachments.
    ///
    /// - Parameters:
    ///   - connection: The caller's checked-out connection.
    ///   - userID: The account the settings and the rows belong to.
    ///   - entries: The rows to send, in the order the caller read them.
    ///   - readsEnclosures: Whether the caller's read loaded the attachments; `false` writes the empty list.
    /// - Returns: One prepared event per row that can be sent, and nothing when the webhook flag is off or
    ///   `entries` is empty.
    /// - Throws: The read failure, which the callers answer with the 500.
    public func prepareSaveEntries(_ connection: any Database, userID: Int, entries: [Entry],
        readsEnclosures: Bool) async throws -> [PreparedSaveEntry] {
        if entries.isEmpty { return [] }

        let settings = try await IntegrationRepository(connection).settings(userID: userID)
        guard settings.webhookEnabled else { return [] }

        let feeds = FeedRepository(connection)
        let categories = CategoryRepository(connection)
        let store = EntryRepository(connection)

        var prepared: [PreparedSaveEntry] = []
        for entry in entries {
            guard let entryID = entry.id,
                let feed = try await feeds.fetch(userID: userID, id: entry.feedID) else {
                continue
            }

            let feedInput = IntegrationDispatcher.notificationFeed(from: feed,
                categoryTitle: try await categories.fetch(userID: userID, id: feed.categoryID)?.title ?? "")
            prepared.append(PreparedSaveEntry(
                webhookURL: feed.webhookURL.isEmpty ? settings.webhookURL : feed.webhookURL,
                webhookSecret: settings.webhookSecret,
                entry: IntegrationDispatcher.notificationEntry(from: entry,
                    enclosures: readsEnclosures ? try await store.fetchEnclosures(entryID: entryID) : []),
                feed: feedInput))
        }
        return prepared
    }

    /// The second half: sends what ``prepareSaveEntries(_:userID:entries:readsEnclosures:)`` read, in the
    /// order it read them. A failing event is logged with the reference's message and the next one still runs.
    /// A cancelled send — ``shutdown()`` cancels the running ones — stops before its next event, so the
    /// events after the one it was sending are neither sent nor logged.
    public func sendSaveEntries(_ prepared: [PreparedSaveEntry]) async {
        for event in prepared {
            if Task.isCancelled { break }
            let metadata = entryMetadata(userID: event.entry.userID, entryID: event.entry.id,
                url: event.entry.url, webhookURL: event.webhookURL)
            log(.debug, "Sending entry to Webhook", metadata: metadata)

            do {
                try await WebhookClient(url: event.webhookURL, secret: event.webhookSecret)
                    .sendSaveEntry(event.entry, feed: event.feed, using: client)
            } catch {
                log(.error, "Unable to send entry to Webhook", metadata: with(metadata, error))
            }
        }
    }

    // MARK: - The reference's log lines

    /// One `slog` call: the level, the message text, and the attribute keys the reference gives. Internal
    /// because the branches in `IntegrationDispatcher+Push.swift` log through it.
    internal func log(_ level: Logger.Level, _ message: Logger.Message, metadata: Logger.Metadata) {
        logger.log(level: level, message, metadata: metadata)
    }

    /// The keys the reference attaches before a push: the account, the feed and how many rows.
    internal func pushMetadata(userID: Int, feedID: Int, count: Int) -> Logger.Metadata {
        ["user_id": .string("\(userID)"), "feed_id": .string("\(feedID)"),
            "nb_entries": .string("\(count)")]
    }

    /// The keys the reference attaches for one row: the account, the row and its url, plus the webhook
    /// url when the save-entry path adds it.
    internal func entryMetadata(userID: Int, entryID: Int, url: String, webhookURL: String? = nil)
        -> Logger.Metadata {
        var metadata: Logger.Metadata = ["user_id": .string("\(userID)"),
            "entry_id": .string("\(entryID)"), "entry_url": .string(url)]
        if let webhookURL {
            metadata["webhook_url"] = .string(webhookURL)
        }
        return metadata
    }

    /// The same keys plus the error the reference appends when a send fails.
    internal func with(_ metadata: Logger.Metadata, _ added: Logger.Metadata) -> Logger.Metadata {
        metadata.merging(added) { $1 }
    }

    internal func with(_ metadata: Logger.Metadata, _ error: any Error) -> Logger.Metadata {
        with(metadata, ["error": .string("\(error)")])
    }
}

/// One save-entry event, read before the write that triggered it.
public struct PreparedSaveEntry: Sendable, Equatable {
    /// The url the event is sent to: the feed's own url when it has one, otherwise the account's.
    public let webhookURL: String

    /// The secret the signature is computed with.
    public let webhookSecret: String

    /// The entry as the caller read it, before the caller's write.
    public let entry: NotificationEntry

    /// The feed the entry belongs to.
    public let feed: NotificationFeed

    /// Creates the event.
    public init(webhookURL: String, webhookSecret: String, entry: NotificationEntry,
        feed: NotificationFeed) {
        self.webhookURL = webhookURL
        self.webhookSecret = webhookSecret
        self.entry = entry
        self.feed = feed
    }
}
