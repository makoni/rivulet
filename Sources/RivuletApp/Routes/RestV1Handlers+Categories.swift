// Ported from Miniflux internal/api/category_handlers.go (Apache-2.0); adapted for Swift/SQLite.

import RivuletCore
import Vapor

/// Category updates check ownership before parsing the body.
extension RestV1Handlers {
    /// `getCategoriesHandler`: the query name decides which read runs, and the two reads answer
    /// different documents because the counts are pointers with `omitempty`.
    func categories(request: RestV1Request, userID: Int) async throws -> Response {
        let counts = RestV1Query.boolean(named: "counts", default: false, from: request.query)

        let documents: [JSONValue]? = try await storage.withConnection { connection in
            let categories = CategoryRepository(connection)
            if counts {
                // The reference reads the account row first, for the order the user row carries,
                // and this port has no column for that order, so it answers the reference's
                // default order.
                guard let user = try await UserRepository(connection).fetch(id: userID),
                    let readID = user.id else {
                    return nil
                }
                return try await categories.listWithCounts(userID: readID).map {
                    RestV1Shape.categoryDocument($0.category, counts: $0.counts)
                }
            }
            return try await categories.listByTitle(userID: userID).map {
                RestV1Shape.categoryDocument($0, counts: nil)
            }
        }

        guard let documents else { throw RestV1Error.notFound }
        return RestV1Response.response(status: .ok, document: .array(documents), headers: request.headers)
    }

    /// `createCategoryHandler`: the body is read before the rule block, and the block's first rule is
    /// answered before the duplicate read runs.
    func createCategory(request: RestV1Request, userID: Int) async throws -> Response {
        let creation = try request.decode(RequestBody.categoryCreation)

        // The read is reached only by an input that passes the block's first rule, which is what the
        // pin that names both rules reads.
        var duplicate = false
        if !creation.title.isEmpty {
            duplicate = try await storage.withConnection { connection in
                try await CategoryRepository(connection).titleExists(userID: userID,
                    title: creation.title)
            }
        }
        if let rule = CategoryValidation.validate(title: creation.title, titleIsDuplicate: duplicate) {
            throw RestV1Error.badRequest(rule.rawValue)
        }

        let document: JSONValue = try await storage.withConnection { connection in
            RestV1Shape.categoryDocument(try await CategoryRepository(connection)
                .create(userID: userID, title: creation.title, hideGlobally: creation.hideGlobally),
                counts: nil)
        }
        return RestV1Response.response(status: .created, document: document, headers: request.headers)
    }

    /// `updateCategoryHandler`: the row is read before the body, so a request that fails both answers
    /// the row's answer. The patch writes only the fields the request carried.
    func updateCategory(request: RestV1Request, userID: Int) async throws -> Response {
        let categoryID = try request.id(.category)

        guard let category = try await loadCategory(userID: userID, id: categoryID),
            let categoryID = category.id else { throw RestV1Error.notFound }

        let modification = try request.decode(RequestBody.categoryModification)

        let duplicate = try await anotherCategoryHasTitle(modification,
            categoryID: categoryID, userID: userID)
        if let rule = CategoryValidation.validate(title: modification.title,
            titleIsDuplicate: duplicate) {
            throw RestV1Error.badRequest(rule.rawValue)
        }

        // `Patch`: a field the request did not carry is left as the row has it, and the document is
        // written from the patched row, not from the row as it was read.
        apply(modification, to: category)
        let document = try await saveCategoryDocument(category, userID: userID,
            categoryID: categoryID)
        return RestV1Response.response(status: .created, document: document, headers: request.headers)
    }

    /// Reads the row the patch applies to, or `nil` when the account has no row for the segment's id.
    private func loadCategory(userID: Int, id: Int) async throws -> Category? {
        try await storage.withConnection { connection in
            try await CategoryRepository(connection).fetch(userID: userID, id: id)
        }
    }

    /// The duplicate read: the block runs only when the request carries a title, and the empty check
    /// runs before the duplicate read, so the read is reached only by an input that passes the first
    /// rule; a title the request did not carry answers nothing.
    private func anotherCategoryHasTitle(_ modification: RequestBody.CategoryModification,
        categoryID: Int, userID: Int) async throws -> Bool {
        guard let title = modification.title, !title.isEmpty else { return false }
        return try await storage.withConnection { connection in
            try await CategoryRepository(connection).anotherTitleExists(userID: userID,
                categoryID: categoryID, title: title)
        }
    }

    /// `Patch`: a field the request did not carry is left as the row has it.
    private func apply(_ modification: RequestBody.CategoryModification,
        to category: Category) {
        if let title = modification.title { category.title = title }
        if let hideGlobally = modification.hideGlobally { category.hideGlobally = hideGlobally }
    }

    /// Writes the patched row and builds the answer document from the patched row.
    private func saveCategoryDocument(_ category: Category, userID: Int, categoryID: Int)
        async throws -> JSONValue {
        try await storage.withConnection { connection in
            try await CategoryRepository(connection).update(userID: userID, id: categoryID,
                title: category.title, hideGlobally: category.hideGlobally)
            return RestV1Shape.categoryDocument(category, counts: nil)
        }
    }

    /// `removeCategoryHandler`: the pair is read before the write, and the write answers 204.
    func removeCategory(request: RestV1Request, userID: Int) async throws -> Response {
        let categoryID = try request.id(.category)

        guard try await categoryExists(userID: userID, categoryID: categoryID) else {
            throw RestV1Error.notFound
        }

        try await storage.withConnection { connection in
            try await CategoryRepository(connection).delete(userID: userID, id: categoryID)
        }
        return RestV1Response.noContent(headers: request.headers)
    }

    /// `markCategoryAsReadHandler`: the pair is read before the write, and the write answers 204. The
    /// write reaches the statement only for the row the guard read, and it marks through this account's
    /// feeds, which is the pair's other half.
    func markCategoryAsRead(request: RestV1Request, userID: Int) async throws -> Response {
        let categoryID = try request.id(.category)

        guard try await loadCategory(userID: userID, id: categoryID) != nil else {
            throw RestV1Error.notFound
        }

        try await storage.withConnection { connection in
            try await EntryRepository(connection)
                .markCategoryAsRead(userID: userID, categoryID: categoryID,
                    before: Int(Date.now.timeIntervalSince1970))
        }
        return RestV1Response.noContent(headers: request.headers)
    }

    /// `getCategoryFeedsHandler`: the row is read before the feeds, so a request that names a row that
    /// is not there answers the row's answer before the feeds read runs. The context the document needs
    /// is read once after the feeds, on the same checkout.
    func categoryFeeds(request: RestV1Request, userID: Int) async throws -> Response {
        let categoryID = try request.id(.category)

        let documents: [JSONValue]? = try await storage.withConnection { connection in
            let categories = CategoryRepository(connection)
            guard try await categories.fetch(userID: userID, id: categoryID) != nil else {
                return nil
            }
            let feeds = try await FeedRepository(connection)
                .listByCategorySortedByErrorCountThenTitle(userID: userID, categoryID: categoryID)
            let context = try await RestV1FeedContext.read(connection, userID: userID)
            return feeds.map { RestV1Shape.feedDocument($0, context: context) }
        }

        guard let documents else { throw RestV1Error.notFound }
        return RestV1Response.response(status: .ok, document: .array(documents), headers: request.headers)
    }
}
