// Ported from Miniflux internal/http/request/params.go's `QueryBoolParam` (Apache-2.0); adapted for
// Swift/SQLite.

import RivuletCore

/// Miniflux query defaults and validation order.
enum RestV1Query {
    /// `QueryBoolParam`: a name the query does not carry answers the default, and a value the parse
    /// fails on answers the default too. The parse admits the two digits, the four words in the three
    /// cases the reference writes, and the two single letters, and nothing else.
    static func boolean(named name: String, default value: Bool, from query: String) -> Bool {
        optionalBoolean(named: name, from: QueryParameters(query: query)) ?? value
    }

    /// Invalid or absent values leave the REST entry filter unset.
    static func optionalBoolean(named name: String, from query: QueryParameters) -> Bool? {
        switch query.value(named: name) {
        case "1", "t", "T", "true", "TRUE", "True": return true
        case "0", "f", "F", "false", "FALSE", "False": return false
        default: return nil
        }
    }

    /// Path IDs are defaults. An explicit zero clears the corresponding filter.
    static func entries(_ raw: String, userID: Int, pathFeedID: Int, pathCategoryID: Int) throws -> EntryQuery {
        let query = QueryParameters(query: raw)
        let statuses = query.list(named: "status")
        let order = query.string(named: "order", default: "published_at")
        let direction = query.string(named: "direction", default: "asc")
        let limit = query.integer(named: "limit", default: 100)
        let offset = query.integer(named: "offset", default: 0)

        for status in statuses {
            if let rule = EntryValidation.validate(status: status) {
                throw RestV1Error.badRequest(rule.rawValue)
            }
        }
        if let rule = EntryValidation.validate(order: order)
            ?? EntryValidation.validate(direction: direction)
            ?? EntryValidation.validate(offset: offset, limit: limit) {
            throw RestV1Error.badRequest(rule.rawValue)
        }

        let categoryID = query.integer(named: "category_id", default: pathCategoryID)
        let feedID = query.integer(named: "feed_id", default: pathFeedID)
        func positive(_ name: String) -> Int? {
            let value = query.integer(named: name, default: 0)
            return value > 0 ? value : nil
        }

        let search = query.value(named: "search")
        return EntryQuery(
            userID: userID,
            feedID: feedID == 0 ? nil : feedID,
            categoryID: categoryID == 0 ? nil : categoryID,
            statuses: statuses.compactMap { EntryStatus(rawValue: $0) },
            starred: optionalBoolean(named: "starred", from: query),
            publishedAfter: ["after", "published_after"].compactMap(positive).max(),
            publishedBefore: ["before", "published_before"].compactMap(positive).min(),
            changedAfter: positive("changed_after"),
            changedBefore: positive("changed_before"),
            afterID: positive("after_entry_id"),
            beforeID: positive("before_entry_id"),
            search: search.isEmpty ? nil : search,
            sort: EntrySort(field: order == "id" ? .id : .publishedAt,
                direction: direction == "desc" ? .descending : .ascending),
            limit: limit,
            offset: offset
        )
    }
}
