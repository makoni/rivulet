// Ported from Miniflux internal/api/entry_handlers.go (Apache-2.0); adapted for Swift/SQLite.

import FluentKit
import RivuletCore
import Vapor

/// The handlers the routes give the six entry paths this stage registers, one of them registered with
/// the category group because the consumer declares it as a category path.
///
/// The order each handler runs in is the reference's: the segment read, the query rules, the two
/// guarded reads, the filter, the listing. The rule names the answers carry are the names this port
/// gives the rules; the wording for a segment and for a row its read does not find is the reference's
/// own and is written here as it is written there.
extension RestV1Handlers {
    /// `getEntriesHandler`: the path carries no segment, so the two ids the listing reads start at the
    /// value the guard reads as "unset".
    func entries(request: Request, userID: Int) async throws -> Response {
        try await findEntries(request: request, userID: userID, pathFeedID: 0, pathCategoryID: 0)
    }

    /// `getFeedEntriesHandler`: the segment is read before the query rules run, so a request that fails
    /// both answers the segment's answer.
    func feedEntries(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let feedID = RestV1RouteParam.integer(request.parameters.get("feedID") ?? "")
        if feedID == 0 {
            return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
        }
        return try await findEntries(request: request, userID: userID, pathFeedID: feedID, pathCategoryID: 0)
    }

    /// `getCategoryEntriesHandler`: the segment is read before the query rules run, so a request that
    /// fails both answers the segment's answer, and the segment is the category the listing defaults to
    /// when the query carries none.
    func categoryEntries(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let categoryID = RestV1RouteParam.integer(request.parameters.get("categoryID") ?? "")
        if categoryID == 0 {
            return answer(status: .badRequest, message: "invalid category ID", headers: headers)
        }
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
    func entry(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let entryID = RestV1RouteParam.integer(request.parameters.get("entryID") ?? "")
        if entryID == 0 {
            return answer(status: .badRequest, message: "invalid entry ID", headers: headers)
        }

        let query = EntryQuery(userID: userID, entryIDs: [entryID])
        let document: JSONValue?
        do {
            document = try await storage.withConnection { connection -> JSONValue? in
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
        } catch {
            return answer(status: .internalServerError, message: String(describing: error), headers: headers)
        }

        guard let document else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }
        return RestV1Response.response(status: .ok, document: document, headers: headers)
    }

    /// `setEntryStatusAndStarredHandler`: the body is read before the rule block, and the block's rules
    /// are answered in the order the reference reads them. Each half of the request writes only when the
    /// request carried it, and the answer is 204 whatever the statements updated.
    func updateEntries(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let update: RequestBody.EntriesStatusUpdate
        do {
            update = try RequestBody.entriesStatusUpdate(request.body.string ?? "")
        } catch {
            return answer(status: .badRequest, message: String(describing: error), headers: headers)
        }

        if let rule = EntryValidation.validateStatusAndStarred(entryIDs: update.entryIDs,
            status: update.status, starred: update.starred) {
            return answer(status: .badRequest, message: rule.rawValue, headers: headers)
        }

        do {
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
        } catch {
            return answer(status: .internalServerError, message: String(describing: error), headers: headers)
        }
        return RestV1Response.noContent(headers: headers)
    }

    /// `toggleStarredHandler`: the segment is read before the statement runs, and the answer is the one
    /// the reference's builder writes for a statement that updated nothing.
    func toggleStarred(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let entryID = RestV1RouteParam.integer(request.parameters.get("entryID") ?? "")
        if entryID == 0 {
            return answer(status: .badRequest, message: "invalid entry ID", headers: headers)
        }

        do {
            _ = try await storage.withConnection { connection in
                try await EntryRepository(connection).toggleStarred(userID: userID, entryID: entryID)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error), headers: headers)
        }
        return RestV1Response.noContent(headers: headers)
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
    func saveEntry(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let entryID = RestV1RouteParam.integer(request.parameters.get("entryID") ?? "")
        if entryID == 0 {
            return answer(status: .badRequest, message: "invalid entry ID", headers: headers)
        }

        let outcome: SaveOutcome
        do {
            outcome = try await saveEntryOutcome(userID: userID, entryID: entryID)
        } catch {
            return answer(status: .internalServerError, message: String(describing: error), headers: headers)
        }

        switch outcome {
        case .noIntegration:
            return answer(status: .badRequest, message: "no third-party integration enabled", headers: headers)
        case .noRow:
            return answer(status: .notFound, message: "resource not found", headers: headers)
        case .prepared(let prepared):
            // The send is the reference's `go`: the handler answers before the send finishes, and an empty
            // event list does nothing. The dispatcher tracks the send so its `shutdown()` can cut it short.
            if let dispatcher {
                await dispatcher.startSaveEntries(prepared)
            }
            return RestV1Response.accepted(headers: headers)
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

    /// `findEntries`: the four rules in the order the reference reads them, then the two guarded reads,
    /// then the filter the consumer sends, then the listing and the count.
    ///
    /// The filter block reads only the name the consumer sends. The reference's block reads nine names,
    /// and the `changed_at` pair among them has no field in this port's query, so the consumer's
    /// `changed_after` has nothing here to be applied to; `docs/parity.md` records both.
    private func findEntries(request: Request, userID: Int, pathFeedID: Int, pathCategoryID: Int)
        async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })
        let queryString = request.url.query ?? ""
        let query = GoogleReaderQuery(query: queryString)

        let values = findEntriesValues(from: query)
        if let rule = values.rule {
            return answer(status: .badRequest, message: rule.rawValue, headers: headers)
        }

        do {
            // The two guards, in the reference's order, each reading the account the handler was given.
            let categoryID = query.integer(named: "category_id", default: pathCategoryID)
            if categoryID > 0 {
                guard try await findEntriesCategoryExists(categoryID: categoryID, userID: userID) else {
                    return answer(status: .badRequest, message: "invalid category ID", headers: headers)
                }
            }

            let feedID = query.integer(named: "feed_id", default: pathFeedID)
            if feedID > 0 {
                guard try await findEntriesFeedExists(feedID: feedID, userID: userID) else {
                    return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
                }
            }

            let built = findEntriesRequest(values: values, query: query, queryString: queryString,
                userID: userID, feedID: feedID, categoryID: categoryID)

            let page = try await findEntriesPage(built)
            let document = RestV1Shape.entriesPageDocument(total: page.total, entries: page.rows,
                content: { mediaProxy.rewriteDocument($0.content) },
                enclosures: page.enclosures.mapValues(proxify),
                feeds: page.feeds, context: page.context)
            return RestV1Response.response(status: .ok, document: document, headers: headers)
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
    }

    /// The values the consumer's query gives `findEntries`, and the first rule they break, in the
    /// reference's order.
    private struct FindEntriesValues {
        /// The statuses the query carries, in the order the pairs came in.
        let statuses: [String]

        /// The order and the direction, each resolved to its default.
        let order: String
        let direction: String

        /// The page, resolved to its defaults.
        let limit: Int
        let offset: Int

        /// The first rule the values fail on, or `nil` when they fail none.
        let rule: EntryValidationRule?
    }

    /// Reads the query values, then applies the four rules in the reference's order and names the first
    /// one the input fails on.
    private func findEntriesValues(from query: GoogleReaderQuery) -> FindEntriesValues {
        let statuses = query.list(named: "status")
        let order = query.string(named: "order", default: "published_at")
        let direction = query.string(named: "direction", default: "asc")
        let limit = query.integer(named: "limit", default: 100)
        let offset = query.integer(named: "offset", default: 0)

        for status in statuses {
            if let rule = EntryValidation.validate(status: status) {
                return FindEntriesValues(statuses: statuses, order: order, direction: direction,
                    limit: limit, offset: offset, rule: rule)
            }
        }
        if let rule = EntryValidation.validate(order: order) {
            return FindEntriesValues(statuses: statuses, order: order, direction: direction,
                limit: limit, offset: offset, rule: rule)
        }
        if let rule = EntryValidation.validate(direction: direction) {
            return FindEntriesValues(statuses: statuses, order: order, direction: direction,
                limit: limit, offset: offset, rule: rule)
        }
        return FindEntriesValues(statuses: statuses, order: order, direction: direction,
            limit: limit, offset: offset, rule: EntryValidation.validate(offset: offset, limit: limit))
    }

    /// The category guard's read for the account the handler was given.
    private func findEntriesCategoryExists(categoryID: Int, userID: Int) async throws -> Bool {
        try await storage.withConnection { connection in
            try await CategoryRepository(connection).categoryExists(userID: userID,
                categoryID: categoryID)
        }
    }

    /// The feed guard's read for the account the handler was given.
    private func findEntriesFeedExists(feedID: Int, userID: Int) async throws -> Bool {
        try await storage.withConnection { connection in
            try await FeedRepository(connection).feedExists(userID: userID, id: feedID)
        }
    }

    /// Builds the storage request from the values the query gave, with the zero ids read as nothing, and
    /// applies the filter the consumer sends.
    ///
    /// `configureFilters` applies the filter only when the name is present and the value parses, so a
    /// value the parse fails on applies nothing rather than the default.
    private func findEntriesRequest(values: FindEntriesValues, query: GoogleReaderQuery, queryString: String,
        userID: Int, feedID: Int, categoryID: Int) -> EntryQuery {
        var entryQuery = EntryQuery(
            userID: userID,
            feedID: feedID == 0 ? nil : feedID,
            categoryID: categoryID == 0 ? nil : categoryID,
            statuses: values.statuses.compactMap { EntryStatus(rawValue: $0) },
            sort: EntrySort(field: values.order == "id" ? .id : .publishedAt,
                direction: values.direction == "desc" ? .descending : .ascending),
            limit: values.limit,
            offset: values.offset
        )

        if query.has(named: "starred"), let starred = RestV1Query.optionalBoolean(named: "starred",
            from: queryString) {
            entryQuery.starred = starred
        }
        return entryQuery
    }

    /// What the listing reads for one answer, in the reference's order: the page, then the count
    /// without the page, then the enclosures for the ids the page answered — which the reference's
    /// builder fetches in one query (`EnclosuresByEntryIDs`) — then the account's feeds for the nested
    /// feed, and the feed context the pairs read.
    private struct FindEntriesPage {
        let total: Int
        let rows: [Entry]
        let enclosures: [Int: [Enclosure]]
        let feeds: [Int: Feed]
        let context: RestV1FeedContext
    }

    /// The listing, the count, the enclosures, the feeds and the context, on one checked-out
    /// connection.
    private func findEntriesPage(_ query: EntryQuery) async throws -> FindEntriesPage {
        // Bound as a constant before the read, because the read runs in concurrently-executing code.
        try await storage.withConnection { connection in
            let entries = EntryRepository(connection)
            let rows = try await entries.list(query)
            let total = try await entries.count(query)
            let enclosures = try await entries.fetchEnclosures(entryIDs: rows.compactMap(\.id))
            let feeds = try await entryFeeds(connection, userID: query.userID)
            let context = try await RestV1FeedContext.read(connection, userID: query.userID)
            return FindEntriesPage(total: total, rows: rows, enclosures: enclosures,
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
