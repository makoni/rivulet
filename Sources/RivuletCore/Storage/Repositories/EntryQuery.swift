// Ported from Miniflux internal/storage/entry_query_builder.go (Apache-2.0);
// adapted for Swift/SQLite.
import Foundation

/// Filters, ordering and pagination for entry listings.
///
/// Ported from the reference's `EntryQueryBuilder`
/// (`internal/storage/entry_query_builder.go`); this value type carries the same
/// knobs for ``EntryRepository/list(_:)``, ``EntryRepository/listIDs(_:)`` and
/// ``EntryRepository/count(_:)``. Every query is scoped to ``userID``.
///
/// Unlike the reference builder, an identifier that is set is always applied:
/// `feedID: 0` selects nothing instead of meaning "unset". Use `nil` for
/// "unset"; callers translating request parameters where zero means absent
/// must map zero to `nil` first.
public struct EntryQuery: Sendable, Equatable {
    /// The largest limit a query may request (upstream `MaxEntryLimit`).
    public static let maximumLimit = 1_000

    /// Owner whose entries are listed.
    public var userID: Int

    /// When set, only entries of this feed (upstream `WithFeedID`).
    public var feedID: Int?

    /// When set, only entries of feeds in this category (upstream
    /// `WithCategoryID`).
    public var categoryID: Int?

    /// When non-empty, only entries with one of these ids (upstream
    /// `WithEntryIDs`); an empty list means "any entry", as in the reference.
    public var entryIDs: [Int]

    /// When non-empty, only entries with one of these statuses (upstream
    /// `WithStatuses`); an empty list means "any status".
    public var statuses: [EntryStatus]

    /// When set, entries with this status are not returned (upstream
    /// `WithoutStatus`); `nil` means no status is excluded.
    public var excludeStatus: EntryStatus?

    /// When set, only entries whose starred flag has this value (upstream
    /// `WithStarred`).
    public var starred: Bool?

    /// Only entries published strictly after this Unix second (upstream
    /// `AfterPublishedDate`).
    public var publishedAfter: Int?

    /// Only entries published strictly before this Unix second (upstream
    /// `BeforePublishedDate`).
    public var publishedBefore: Int?

    /// Only entries changed strictly after this Unix second (upstream `AfterChangedDate`).
    public var changedAfter: Int?

    /// Only entries changed strictly before this Unix second (upstream `BeforeChangedDate`).
    public var changedBefore: Int?

    /// Only entries with a strictly greater id (upstream `AfterEntryID`);
    /// powers the Fever `since_id` cursor.
    public var afterID: Int?

    /// Only entries with a strictly smaller id (upstream `BeforeEntryID`);
    /// powers the Fever `max_id` cursor.
    public var beforeID: Int?

    /// Full-text search over titles and the plain text extracted at write time.
    ///
    /// The `websearch_to_tsquery` operators of the reference (issue #100) are
    /// read as operators: `or` — in any case — between two operands is the OR
    /// operator, and it binds loosest, so the query is an OR of AND-groups
    /// (`a b or c` is `(a AND b) OR c`). An `or` with no operand on one side is an
    /// ordinary word, and a negated term counts as an operand on either side. A
    /// `-` directly before a word or a quoted phrase negates the term inside its
    /// group, and a `-` inside a word is part of the word. Every term is written
    /// as an FTS5 string, so the rest of the FTS5 syntax (`AND`, `NOT`, `NEAR`,
    /// `*`) is searched as text and a malformed query can never make SQLite fail.
    /// A group with no positive term cannot be a `MATCH` expression (FTS5 has no
    /// unary NOT), so an entry matches when it answers the expression of the
    /// groups that have a positive term, or when it carries none of that group's
    /// terms; such a query is unranked. `nil` and the empty string mean "do not
    /// search" (the reference only skips the empty string); any other input is
    /// translated, so whitespace-only input or a lone quote has no searchable term
    /// and matches nothing.
    public var search: String?

    /// Ordering; search results are ranked by relevance first (see
    /// ``EntrySort``).
    public var sort: EntrySort

    /// Maximum number of rows to return. `nil` means unbounded, which is how
    /// the reference lists every matching id (Fever's unread/saved ids).
    /// Non-positive values and values above ``maximumLimit`` are clamped to
    /// ``maximumLimit`` (upstream `WithLimit`).
    public var limit: Int?

    /// Number of rows to skip (upstream `WithOffset`); negative values mean no
    /// offset.
    public var offset: Int

    /// Creates a query for the entries of `userID`.
    ///
    /// - Parameters:
    ///   - userID: Owner whose entries are listed.
    ///   - feedID: When set, restrict to this feed.
    ///   - categoryID: When set, restrict to the feeds of this category.
    ///   - entryIDs: When non-empty, restrict to these ids.
    ///   - statuses: When non-empty, restrict to these statuses.
    ///   - excludeStatus: When set, remove entries with this status.
    ///   - starred: When set, restrict to this starred flag.
    ///   - publishedAfter: Strict lower bound on `published_at` (Unix seconds).
    ///   - publishedBefore: Strict upper bound on `published_at` (Unix seconds).
    ///   - changedAfter: Strict lower bound on `updated_at` (Unix seconds).
    ///   - changedBefore: Strict upper bound on `updated_at` (Unix seconds).
    ///   - afterID: Strict lower bound on the entry id.
    ///   - beforeID: Strict upper bound on the entry id.
    ///   - search: Full-text query; `nil` for no search.
    ///   - sort: Ordering of the result.
    ///   - limit: Maximum rows; `nil` for unbounded.
    ///   - offset: Rows to skip.
    public init(
        userID: Int,
        feedID: Int? = nil,
        categoryID: Int? = nil,
        entryIDs: [Int] = [],
        statuses: [EntryStatus] = [],
        excludeStatus: EntryStatus? = nil,
        starred: Bool? = nil,
        publishedAfter: Int? = nil,
        publishedBefore: Int? = nil,
        changedAfter: Int? = nil,
        changedBefore: Int? = nil,
        afterID: Int? = nil,
        beforeID: Int? = nil,
        search: String? = nil,
        sort: EntrySort = .defaultOrder,
        limit: Int? = nil,
        offset: Int = 0
    ) {
        self.userID = userID
        self.feedID = feedID
        self.categoryID = categoryID
        self.entryIDs = entryIDs
        self.statuses = statuses
        self.excludeStatus = excludeStatus
        self.starred = starred
        self.publishedAfter = publishedAfter
        self.publishedBefore = publishedBefore
        self.changedAfter = changedAfter
        self.changedBefore = changedBefore
        self.afterID = afterID
        self.beforeID = beforeID
        self.search = search
        self.sort = sort
        self.limit = limit
        self.offset = offset
    }

    /// The limit the SQL layer applies: `nil` for unbounded, otherwise
    /// `1...maximumLimit`.
    var effectiveLimit: Int? {
        guard let limit else { return nil }
        return limit <= 0 || limit > Self.maximumLimit ? Self.maximumLimit : limit
    }

    /// The offset the SQL layer applies; negative values mean zero.
    var effectiveOffset: Int {
        max(offset, 0)
    }
}

/// Ordering of an entry listing (upstream `WithSorting`).
public struct EntrySort: Sendable, Equatable {
    /// Column used for ordering.
    public enum Field: Sendable, Equatable {
        /// Publication time (`published_at`).
        case publishedAt
        /// Entry id.
        case id
    }

    /// Direction of the order.
    public enum Direction: Sendable, Equatable {
        /// Ascending.
        case ascending
        /// Descending.
        case descending
    }

    /// Column to order by.
    public var field: Field

    /// Direction of the order.
    public var direction: Direction

    /// Creates a sort order.
    ///
    /// - Parameters:
    ///   - field: Column to order by.
    ///   - direction: Direction of the order.
    public init(field: Field, direction: Direction) {
        self.field = field
        self.direction = direction
    }

    /// The reference default: publication time, oldest first.
    public static let defaultOrder = EntrySort(field: .publishedAt, direction: .ascending)
}
