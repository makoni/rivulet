// Ported from Miniflux internal/api/feed_handlers.go and internal/api/icon_handlers.go
// (Apache-2.0); adapted for Swift/SQLite.

import RivuletCore
import Vapor

/// The handlers the routes give the eight feed paths this stage registers, and the icon path.
///
/// The order each handler runs in is the reference's: the segment read, the body read, the row read,
/// the rule block, the write, the document. The update handler reads the body before the row, which is
/// the opposite order from the category update, and the two suites pin the two orders. The three paths
/// that write without a document answer 204; the two write paths answer 201.
///
/// The rule names the answers carry are the names this port gives the rules; the reference's wording for
/// the segment and for a row its read does not find is the reference's own and is written here as it is
/// written there.
extension RestV1Handlers {
    /// `getFeedsHandler`: the read answers the order the reference's query builder sorts by, which is
    /// the parsing-error count descending with the lowercased title as the tiebreaker. The two values
    /// the reference's builder joins onto each row, the category and the icon external id, are read
    /// once for the answer on the same checkout rather than for each row.
    func feeds(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let documents: [JSONValue]
        do {
            documents = try await storage.withConnection { connection in
                let feeds = try await FeedRepository(connection)
                    .listSortedByErrorCountThenTitle(userID: userID)
                let context = try await RestV1FeedContext.read(connection, userID: userID)
                return feeds.map { RestV1Shape.feedDocument($0, context: context) }
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        return RestV1Response.response(status: .ok, document: .array(documents), headers: headers)
    }

    /// `getFeedHandler`: the segment is read before anything is read against the storage layer. The
    /// row is read before the context, both on the same checkout, and the document is built after the
    /// guard for a row that is not there.
    func feed(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let feedID = RestV1RouteParam.integer(request.parameters.get("feedID") ?? "")
        if feedID == 0 {
            return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
        }

        let document: JSONValue?
        do {
            document = try await storage.withConnection { connection in
                let feed = try await FeedRepository(connection).fetch(userID: userID, id: feedID)
                guard let feed else { return nil }
                return RestV1Shape.feedDocument(feed,
                    context: try await RestV1FeedContext.read(connection, userID: userID))
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        guard let document else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }
        return RestV1Response.response(status: .ok, document: document, headers: headers)
    }

    /// `createFeedHandler`: the body is read, then the category fallback runs for a zero category, then
    /// the rule block, then the write. The reference fetches the feed before it writes it; this port
    /// writes the row without fetching, which `docs/parity.md` records as a divergence, so the document
    /// this path writes carries the values the create defaults gave rather than the values a fetch would
    /// have filled in.
    func createFeed(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let creation: RequestBody.FeedCreation
        do {
            creation = try RequestBody.feedCreation(request.body.string ?? "")
        } catch {
            return answer(status: .badRequest, message: String(describing: error), headers: headers)
        }

        do {
            // "Make the feed category optional for clients who don't support categories": the fallback runs
            // before the rule block, so a request that carries a zero category reaches the category rule with
            // the row the fallback read.
            let resolvedCategoryID = try await createFeedCategoryID(creation: creation, userID: userID)

            // The two reads the rule block consults are reached only by an input that passes the rules
            // before them, which is the reference's order: the mandatory guard, the absolute-URL rule, then
            // the duplicate read, then the category read.
            let reads = try await createFeedRuleReads(creation: creation, categoryID: resolvedCategoryID,
                userID: userID)
            if let rule = FeedValidation.validate(url: creation.feedURL, categoryID: resolvedCategoryID,
                urlIsAbsolute: URLRules.isAbsoluteURL(creation.feedURL), feedURLExists: reads.duplicate,
                categoryExists: reads.categoryExists) {
                return answer(status: .badRequest, message: rule.rawValue, headers: headers)
            }

            let feed = try await createFeedRow(userID: userID, categoryID: resolvedCategoryID,
                url: creation.feedURL)
            return RestV1Response.response(status: .created,
                document: RestV1Shape.feedCreationDocument(feed), headers: headers)
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
    }

    /// Resolves the category the create writes: the value the request carried, or the account's first row
    /// when it carried zero.
    private func createFeedCategoryID(creation: RequestBody.FeedCreation, userID: Int)
        async throws -> Int {
        if creation.categoryID != 0 { return creation.categoryID }
        let fallback = try await storage.withConnection { connection in
            try await CategoryRepository(connection).first(userID: userID)
        }
        return fallback?.id ?? 0
    }

    /// The two reads the create rule block consults, in the reference's order: the duplicate read, then the
    /// category read.
    private func createFeedRuleReads(creation: RequestBody.FeedCreation, categoryID: Int, userID: Int)
        async throws -> (duplicate: Bool, categoryExists: Bool) {
        guard !creation.feedURL.isEmpty && categoryID > 0
            && URLRules.isAbsoluteURL(creation.feedURL) else {
            return (false, false)
        }

        let duplicate = try await storage.withConnection { connection in
            try await FeedRepository(connection).feedURLExists(userID: userID, url: creation.feedURL)
        }
        guard !duplicate else { return (duplicate, false) }

        let categoryExists = try await storage.withConnection { connection in
            try await CategoryRepository(connection).categoryExists(userID: userID,
                categoryID: categoryID)
        }
        return (duplicate, categoryExists)
    }

    /// Writes the row for the create path.
    private func createFeedRow(userID: Int, categoryID: Int, url: String) async throws -> Feed {
        try await storage.withConnection { connection in
            try await FeedRepository(connection).create(userID: userID,
                categoryID: categoryID, url: url)
        }
    }

    /// `updateFeedHandler`: the segment, then the body, then the row, then the rule block, then the
    /// patch and the reset, then the write, then the row is read again for the document.
    func updateFeed(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let feedID = RestV1RouteParam.integer(request.parameters.get("feedID") ?? "")
        if feedID == 0 {
            return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
        }

        let modification: RequestBody.FeedModification
        do {
            modification = try RequestBody.feedModification(request.body.string ?? "")
        } catch {
            return answer(status: .badRequest, message: String(describing: error), headers: headers)
        }

        do {
            let feed = try await updateFeedRow(feedID: feedID, userID: userID)
            guard let feed else {
                return answer(status: .notFound, message: "resource not found", headers: headers)
            }

            let duplicate = try await updateFeedURLExists(modification, feedID: feedID, userID: userID)
            let categoryExists = try await updateFeedCategoryExists(modification, userID: userID)

            if let rule = FeedValidation.validateModification(feedURL: modification.feedURL,
                siteURL: modification.siteURL, title: modification.title,
                categoryID: modification.categoryID,
                feedURLIsAbsolute: URLRules.isAbsoluteURL(modification.feedURL ?? ""),
                siteURLIsAbsolute: URLRules.isAbsoluteURL(modification.siteURL ?? ""),
                anotherFeedURLExists: duplicate, categoryExists: categoryExists) {
                return answer(status: .badRequest, message: rule.rawValue, headers: headers)
            }

            updateFeedPatch(modification, to: feed)
            let document = try await updateFeedDocument(feed: feed, feedID: feedID, userID: userID)
            return RestV1Response.response(status: .created, document: document, headers: headers)
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
    }

    /// Reads the row the update modifies, or `nil` when the account has no row for the segment's id.
    private func updateFeedRow(feedID: Int, userID: Int) async throws -> Feed? {
        try await storage.withConnection { connection in
            try await FeedRepository(connection).fetch(userID: userID, id: feedID)
        }
    }

    /// The duplicate read, reached only for a url the request carried.
    private func updateFeedURLExists(_ modification: RequestBody.FeedModification, feedID: Int, userID: Int)
        async throws -> Bool {
        guard let url = modification.feedURL, !url.isEmpty else { return false }
        return try await storage.withConnection { connection in
            try await FeedRepository(connection).anotherFeedURLExists(userID: userID, feedID: feedID,
                url: url)
        }
    }

    /// The category read is reached only for a field the request carried, which is what the rule block's
    /// shape means: a field the request did not carry is nothing, not a value to read for.
    private func updateFeedCategoryExists(_ modification: RequestBody.FeedModification, userID: Int)
        async throws -> Bool {
        guard let categoryID = modification.categoryID else { return true }
        return try await storage.withConnection { connection in
            try await CategoryRepository(connection).categoryExists(userID: userID,
                categoryID: categoryID)
        }
    }

    /// `Patch`: a field the request did not carry is left as the row has it, and the reset runs before the
    /// write, so the document reads the values the reset left.
    private func updateFeedPatch(_ modification: RequestBody.FeedModification, to feed: Feed) {
        if let url = modification.feedURL { feed.url = url }
        if let siteURL = modification.siteURL { feed.siteURL = siteURL }
        if let title = modification.title { feed.title = title }
        if let categoryID = modification.categoryID { feed.categoryID = categoryID }
        feed.resetErrorCounter()
    }

    /// Writes the row and builds the answer document. The reference reads the row again after the write
    /// and answers that read, so the document is built from the row as it is after the write, with the
    /// context read after it on the same checkout.
    private func updateFeedDocument(feed: Feed, feedID: Int, userID: Int) async throws -> JSONValue {
        try await storage.withConnection { connection in
            let repository = FeedRepository(connection)
            try await repository.save(feed: feed)
            let written = try await repository.fetch(userID: userID, id: feedID)
            let context = try await RestV1FeedContext.read(connection, userID: userID)
            guard let written else {
                return RestV1Shape.feedDocument(feed, context: context)
            }
            return RestV1Shape.feedDocument(written, context: context)
        }
    }

    /// `removeFeedHandler`: the pair is read before the write, and the write answers 204.
    func removeFeed(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let feedID = RestV1RouteParam.integer(request.parameters.get("feedID") ?? "")
        if feedID == 0 {
            return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
        }

        let found: Bool
        do {
            found = try await storage.withConnection { connection in
                try await FeedRepository(connection).feedExists(userID: userID, id: feedID)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        guard found else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }

        do {
            try await storage.withConnection { connection in
                try await FeedRepository(connection).delete(id: feedID, userID: userID)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        return RestV1Response.noContent(headers: headers)
    }

    /// `getIconByFeedIDHandler`: the pair is read through the mapping this port keeps, and the document
    /// is the three keys the reference's response struct declares.
    func feedIcon(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let feedID = RestV1RouteParam.integer(request.parameters.get("feedID") ?? "")
        if feedID == 0 {
            return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
        }

        let icon: Icon?
        do {
            icon = try await storage.withConnection { connection in
                try await IconRepository(connection).iconForFeed(userID: userID, feedID: feedID)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        guard let icon else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }
        return RestV1Response.response(status: .ok, document: RestV1Shape.feedIconDocument(icon),
            headers: headers)
    }

    /// `getIconByIconIDHandler`: the segment is read before anything is read against the storage layer,
    /// and the row is answered only for the account a feed of which points at it, which is the pair this
    /// port reads through `feeds.icon_id`. The document is the same three keys `feedIcon` writes.
    func iconByID(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let iconID = RestV1RouteParam.integer(request.parameters.get("iconID") ?? "")
        if iconID == 0 {
            return answer(status: .badRequest, message: "invalid icon ID", headers: headers)
        }

        let icon: Icon?
        do {
            icon = try await storage.withConnection { connection in
                try await IconRepository(connection).iconForUser(userID: userID, iconID: iconID)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        guard let icon else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }
        return RestV1Response.response(status: .ok, document: RestV1Shape.feedIconDocument(icon),
            headers: headers)
    }

    /// `refreshFeedHandler`: the pair is read before the refresh half runs, and the half is the seam the
    /// pin names. The reference's answer for a refresh that fails is 500; this port answers the same
    /// status for the error the runner throws.
    func refreshFeed(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let feedID = RestV1RouteParam.integer(request.parameters.get("feedID") ?? "")
        if feedID == 0 {
            return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
        }

        let found: Bool
        do {
            found = try await storage.withConnection { connection in
                try await FeedRepository(connection).feedExists(userID: userID, id: feedID)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        guard found else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }

        do {
            _ = try await runner.run(userID: userID, feedID: feedID)
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        return RestV1Response.noContent(headers: headers)
    }

    /// `markFeedAsReadHandler`: the pair is read before the write, and the write answers 204.
    func markFeedAsRead(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let feedID = RestV1RouteParam.integer(request.parameters.get("feedID") ?? "")
        if feedID == 0 {
            return answer(status: .badRequest, message: "invalid feed ID", headers: headers)
        }

        let found: Bool
        do {
            found = try await storage.withConnection { connection in
                try await FeedRepository(connection).feedExists(userID: userID, id: feedID)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        guard found else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }

        do {
            try await storage.withConnection { connection in
                try await EntryRepository(connection)
                    .markFeedAsRead(userID: userID, feedID: feedID,
                        before: Int(Date.now.timeIntervalSince1970))
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error),
                headers: headers)
        }
        return RestV1Response.noContent(headers: headers)
    }
}
