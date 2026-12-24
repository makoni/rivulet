// Ported from Miniflux internal/api/entry_handlers.go (Apache-2.0); adapted for Swift/SQLite.

import FluentKit
import RivuletCore
import Vapor

/// Entry listings validate the path, query and account ownership in that order.
extension RestV1Handlers {
    /// `getEntriesHandler`: the path carries no segment, so the two ids the listing reads start at the
    /// value the guard reads as "unset".
    func entries(request: RestV1Request, userID: Int) async throws -> Response {
        try await findEntries(request: request, userID: userID, pathFeedID: 0, pathCategoryID: 0)
    }

    /// `getFeedEntriesHandler`: the segment is read before the query rules run, so a request that fails
    /// both answers the segment's answer.
    func feedEntries(request: RestV1Request, userID: Int) async throws -> Response {
        let feedID = try request.id(.feed)
        return try await findEntries(request: request, userID: userID, pathFeedID: feedID, pathCategoryID: 0)
    }

    /// `getCategoryEntriesHandler`: the segment is read before the query rules run, so a request that
    /// fails both answers the segment's answer, and the segment is the category the listing defaults to
    /// when the query carries none.
    func categoryEntries(request: RestV1Request, userID: Int) async throws -> Response {
        let categoryID = try request.id(.category)
        return try await findEntries(request: request, userID: userID, pathFeedID: 0,
            pathCategoryID: categoryID)
    }

    /// `getEntryHandler` through `getEntryFromBuilder`: the segment is read before anything is read
    /// against the storage layer, and the read answers the 404 shape for a row it does not find.
    ///
    /// The reference's builder reads the row with the joined feed fields and fetches the entry's
    /// enclosures in one more query, and the handler then rewrites the content and the enclosure urls
    /// through the media proxy before the document is built. The same reads run here on one checked-out
    /// connection: the row, its enclosures, the account's feeds for the nested feed, and the feed
    /// context.
    func entry(request: RestV1Request, userID: Int) async throws -> Response {
        let entryID = try request.id(.entry)

        let query = EntryQuery(userID: userID, entryIDs: [entryID])
        let document = try await storage.withConnection { connection -> JSONValue? in
            let entries = EntryRepository(connection)
            guard let row = try await entries.list(query).first else { return nil }
            let rowID = try row.requireID()
            let enclosures = try await entries.fetchEnclosures(entryIDs: [rowID])
            let feeds = try await entryFeeds(connection, userID: userID)
            let context = try await RestV1FeedContext.read(connection, userID: userID)
            let nestedFeed = feeds[row.feedID].map {
                RestV1Shape.entryFeedDocument($0, userID: row.userID, context: context)
            } ?? .null
            return RestV1Shape.entryDocument(row, content: mediaProxy.rewriteDocument(row.content),
                enclosures: proxify(enclosures[rowID] ?? []), feed: nestedFeed)
        }

        guard let document else { throw RestV1Error.notFound }
        return RestV1Response.response(status: .ok, document: document, headers: request.headers)
    }

    /// `setEntryStatusAndStarredHandler`: the body is read before the rule block, and the block's rules
    /// are answered in the order the reference reads them. Each half of the request writes only when the
    /// request carried it, and the answer is 204 whatever the statements updated.
    func updateEntries(request: RestV1Request, userID: Int) async throws -> Response {
        let update = try request.decode(RequestBody.entriesStatusUpdate)

        if let rule = EntryValidation.validateStatusAndStarred(entryIDs: update.entryIDs,
            status: update.status, starred: update.starred) {
            throw RestV1Error.badRequest(rule.rawValue)
        }

        try await storage.withConnection { connection in
            let entries = EntryRepository(connection)
            // The block already admitted the value, so this is the check that the request carried the
            // field: an empty status answers nothing, and the write runs only for the half carried.
            if let status = EntryStatus(rawValue: update.status) {
                try await entries.setStatus(userID: userID, entryIDs: update.entryIDs, status: status)
            }
            if let starred = update.starred {
                try await entries.setStarred(userID: userID, entryIDs: update.entryIDs,
                    starred: starred)
            }
        }
        return RestV1Response.noContent(headers: request.headers)
    }

    /// `toggleStarredHandler`: the segment is read before the statement runs, and the answer is the one
    /// the reference's builder writes for a statement that updated nothing.
    func toggleStarred(request: RestV1Request, userID: Int) async throws -> Response {
        let entryID = try request.id(.entry)

        _ = try await storage.withConnection { connection in
            try await EntryRepository(connection).toggleStarred(userID: userID, entryID: entryID)
        }
        return RestV1Response.noContent(headers: request.headers)
    }

    /// `saveEntryHandler`: the segment read, the rule, the row read, the settings read, the send the
    /// reference starts with `go`, and the accepted answer the reference writes before the send finishes.
    ///
    /// The rule this port has for the save path is `IntegrationRepository.hasSaveEntry`, the two flags of
    /// the settings row, and it runs before the row read, so an input that fails both answers the rule's
    /// 400. Of those two flags this port has the webhook send, so an account with Apprise alone passes the
    /// rule and answers the accepted answer with nothing sent: the reference's `SendEntry` has no Apprise
    /// branch either, and the other flags its rule reads have no provider here (`docs/parity.md`).
    ///
    /// The attachment urls are sent as the row holds them: the reference's `SendEntry` does not run the
    /// media proxy, so this handler does not either, unlike the entry document path.
    func saveEntry(request: RestV1Request, userID: Int) async throws -> Response {
        let entryID = try request.id(.entry)

        let outcome = try await saveEntryOutcome(userID: userID, entryID: entryID)

        switch outcome {
        case .noIntegration:
            throw RestV1Error.badRequest("no third-party integration enabled")
        case .noRow:
            throw RestV1Error.notFound
        case .prepared(let prepared):
            // The send is the reference's `go`: the handler answers before the send finishes, and an empty
            // event list does nothing. The dispatcher tracks the send so its `shutdown()` can cut it short.
            if let dispatcher {
                await dispatcher.startSaveEntries(prepared)
            }
            return RestV1Response.accepted(headers: request.headers)
        }
    }

    /// The answers the three reads give, read on one connection: the rule, then the row scoped to the
    /// account, then the settings read `prepareSaveEntries` runs for the row the handler read.
    private func saveEntryOutcome(userID: Int, entryID: Int) async throws -> SaveOutcome {
        try await storage.withConnection { connection in
            guard await IntegrationRepository(connection).hasSaveEntry(userID: userID) else {
                return .noIntegration
            }

            // The reference's `GetEntry` is the query builder this path reads entries with, so the row is
            // read scoped to the account: a row that belongs to another account answers no row.
            let entries = EntryRepository(connection)
            guard let entry = try await entries.list(EntryQuery(userID: userID, entryIDs: [entryID])).first
            else { return .noRow }

            return .prepared(try await dispatcher?.prepareSaveEntries(connection, userID: userID,
                entries: [entry], readsEnclosures: true) ?? [])
        }
    }

    /// The three answers the save handler's reads give.
    private enum SaveOutcome {
        case noIntegration
        case noRow
        case prepared([PreparedSaveEntry])
    }

    /// Validate category ownership before feed ownership, then apply the same filters to rows and count.
    private func findEntries(request: RestV1Request, userID: Int, pathFeedID: Int, pathCategoryID: Int)
        async throws -> Response {
        let query = try RestV1Query.entries(request.query, userID: userID,
            pathFeedID: pathFeedID, pathCategoryID: pathCategoryID)
        if let id = query.categoryID, try await !categoryExists(userID: userID, categoryID: id) {
            throw RestV1Error.badRequest("invalid category ID")
        }
        if let id = query.feedID, try await !feedExists(userID: userID, feedID: id) {
            throw RestV1Error.badRequest("invalid feed ID")
        }

        let page = try await entryPage(query)
        let document = RestV1Shape.entriesPageDocument(total: page.total, entries: page.rows,
            content: { mediaProxy.rewriteDocument($0.content) },
            enclosures: page.enclosures.mapValues(proxify), feeds: page.feeds, context: page.context)
        return RestV1Response.response(status: .ok, document: document, headers: request.headers)
    }

    /// What the listing reads for one answer, in the reference's order: the page, then the count
    /// without the page, then the enclosures for the ids the page answered — which the reference's
    /// builder fetches in one query (`EnclosuresByEntryIDs`) — then the account's feeds for the nested
    /// feed, and the feed context the pairs read.
    private struct EntryPage {
        let total: Int
        let rows: [Entry]
        let enclosures: [Int: [Enclosure]]
        let feeds: [Int: Feed]
        let context: RestV1FeedContext
    }

    /// The listing, the count, the enclosures, the feeds and the context, on one checked-out
    /// connection.
    private func entryPage(_ query: EntryQuery) async throws -> EntryPage {
        // Bound as a constant before the read, because the read runs in concurrently-executing code.
        try await storage.withConnection { connection in
            let entries = EntryRepository(connection)
            let rows = try await entries.list(query)
            let total = try await entries.count(query)
            let enclosures = try await entries.fetchEnclosures(entryIDs: rows.compactMap(\.id))
            let feeds = try await entryFeeds(connection, userID: query.userID)
            let context = try await RestV1FeedContext.read(connection, userID: query.userID)
            return EntryPage(total: total, rows: rows, enclosures: enclosures,
                feeds: feeds, context: context)
        }
    }

    /// The account's feeds, keyed by row id, for the entry documents' nested feed.
    private func entryFeeds(_ connection: any Database, userID: Int) async throws -> [Int: Feed] {
        Dictionary(uniqueKeysWithValues: try await FeedRepository(connection).list(userID: userID)
            .map { (try $0.requireID(), $0) })
    }

    /// `ProxifyEnclosureURL`: the reference points every attachment url at the media proxy next to the
    /// content rewrite, so the document writer receives the urls as the proxy answers them.
    private func proxify(_ enclosures: [Enclosure]) -> [Enclosure] {
        enclosures.map { enclosure in
            enclosure.url = mediaProxy.enclosureURL(enclosure.url, mimeType: enclosure.mimeType)
            return enclosure
        }
    }
}
