import SQLKit
@testable import RivuletCore

/// Seeds one feed row with the values the batch reads. The row is created due at the process
/// clock, so every pin that reads due-ness sets its own schedule through the same checkout.
func seedRow(_ storage: SQLiteStorage, _ graph: (userID: Int, categoryID: Int),
    url: String, nextCheckAt: Int, errorCount: Int = 0, disabled: Bool = false) async throws
    -> Int {
    try await storage.withConnection { connection in
        let feedID = try await seedFeed(connection, userID: graph.userID,
            categoryID: graph.categoryID, url: url)
        try await sqlDatabase(connection).raw("""
            UPDATE feeds SET next_check_at = \(bind: nextCheckAt),
                parsing_error_count = \(bind: errorCount), disabled = \(bind: disabled)
            WHERE id = \(bind: feedID)
            """).run()
        return feedID
    }
}

/// The expected job for a row, in the order the batch query scans the reference's `model.Job`.
func job(_ feedID: Int, _ graph: (userID: Int, categoryID: Int), _ url: String) -> RefreshJob {
    RefreshJob(feedID: feedID, userID: graph.userID, feedURL: url)
}

/// Seeds a feed row with nothing set beyond the defaults, for the pins that only read entries.
func seedRow(_ storage: SQLiteStorage, _ graph: (userID: Int, categoryID: Int),
    url: String) async throws -> Int {
    try await storage.withConnection { connection in
        try await seedFeed(connection, userID: graph.userID, categoryID: graph.categoryID,
            url: url)
    }
}

/// One stored entry through the repository, so the read sees the rows the rule counts.
func putEntry(_ storage: SQLiteStorage, _ graph: (userID: Int, categoryID: Int), feedID: Int,
    publishedAt: Int) async throws {
    _ = try await storage.withConnection { connection in
        try await seedEntry(connection, userID: graph.userID, feedID: feedID,
            hash: "e\(publishedAt)", publishedAt: publishedAt)
    }
}

/// An RSS document with one item per entry, for the pins that read it through the fetcher.
func rss(_ entries: [(content: String, url: String)]) -> String {
    var document = "<rss version=\"2.0\"><channel><title>T</title>"
    for entry in entries {
        document += "<item><title>E</title><link>\(entry.url)</link>"
            + "<description>\(entry.content)</description></item>"
    }
    return document + "</channel></rss>"
}
