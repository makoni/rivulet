import Fluent
import RivuletCore

/// Feed, OPML and API key commands accept a named account or default to the only account.
enum FeedCommandAccount {
    static func resolve(name: String, users: UserRepository)
        async throws -> (userID: Int, accountName: String) {
        if !name.isEmpty {
            guard let user = try await users.fetch(username: name), let id = user.id else {
                throw CLIError(FeedValidationRule.accountNotFound.rawValue)
            }
            return (id, user.username)
        }

        let accounts = try await users.list()
        guard accounts.count == 1, let user = accounts.first, let id = user.id else {
            throw CLIError(FeedValidationRule.multipleAccounts.rawValue)
        }
        return (id, user.username)
    }

    /// Keep account lookup, feed lookup and the optional write on the same connection.
    /// Fluent tracks explicit assignments, including clearing a nullable override.
    static func settings(on storage: SQLiteStorage, name: String, url: String,
        apply: @escaping @Sendable (Feed) -> Void) async throws -> (accountName: String, feed: Feed) {
        try await storage.withConnection { connection in
            let account = try await resolve(name: name, users: UserRepository(connection))
            let feeds = FeedRepository(connection)
            guard let feed = try await feeds.fetch(userID: account.userID, url: url) else {
                throw CLIError(FeedValidationRule.feedNotFound.rawValue)
            }
            apply(feed)
            if feed.hasChanges { try await feeds.save(feed: feed) }
            return (account.accountName, feed)
        }
    }
}
