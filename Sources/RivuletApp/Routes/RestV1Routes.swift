// Ported from Miniflux internal/api/api.go's mux (Apache-2.0); adapted for Swift/SQLite.

import RivuletCore
import Vapor

/// Miniflux REST v1 routes.
public enum RestV1Routes {
    /// Register the supported paths with API key and Basic authentication.
    ///
    /// Unregistered paths retain the router's response. The media proxy rewrites entry
    /// content and the optional dispatcher delivers saved entries to integrations.
    public static func register(on application: Application, storage: SQLiteStorage,
        hasher: BcryptHasher, runner: FeedRefreshRunner, mediaProxy: MediaProxy,
        dispatcher: IntegrationDispatcher? = nil) {
        let passwords = RequestPasswordVerifier(threadPool: application.threadPool, compare: hasher.verify)
        let auth = RestV1Auth(storage: storage, passwords: passwords)
        let handlers = RestV1Handlers(storage: storage, runner: runner, mediaProxy: mediaProxy,
            dispatcher: dispatcher)

        let v1 = application.grouped("v1")
        v1.get("me", use: auth.withAuth(handlers.me))

        v1.get("categories", use: auth.withAuth(handlers.categories))
        v1.post("categories", use: auth.withAuth(handlers.createCategory))
        v1.put("categories", ":categoryID", use: auth.withAuth(handlers.updateCategory))
        v1.delete("categories", ":categoryID", use: auth.withAuth(handlers.removeCategory))
        v1.get("categories", ":categoryID", "feeds", use: auth.withAuth(handlers.categoryFeeds))
        v1.get("categories", ":categoryID", "entries", use: auth.withAuth(handlers.categoryEntries))
        v1.put("categories", ":categoryID", "mark-all-as-read", use: auth.withAuth(handlers.markCategoryAsRead))

        v1.get("feeds", use: auth.withAuth(handlers.feeds))
        v1.post("feeds", use: auth.withAuth(handlers.createFeed))
        v1.get("feeds", ":feedID", use: auth.withAuth(handlers.feed))
        v1.put("feeds", ":feedID", use: auth.withAuth(handlers.updateFeed))
        v1.delete("feeds", ":feedID", use: auth.withAuth(handlers.removeFeed))
        v1.get("feeds", ":feedID", "icon", use: auth.withAuth(handlers.feedIcon))
        v1.put("feeds", ":feedID", "refresh", use: auth.withAuth(handlers.refreshFeed))
        v1.put("feeds", ":feedID", "mark-all-as-read", use: auth.withAuth(handlers.markFeedAsRead))

        v1.get("icons", ":iconID", use: auth.withAuth(handlers.iconByID))

        v1.get("feeds", ":feedID", "entries", use: auth.withAuth(handlers.feedEntries))
        v1.get("entries", use: auth.withAuth(handlers.entries))
        v1.put("entries", use: auth.withAuth(handlers.updateEntries))
        v1.get("entries", ":entryID", use: auth.withAuth(handlers.entry))
        v1.put("entries", ":entryID", "bookmark", use: auth.withAuth(handlers.toggleStarred))
        v1.post("entries", ":entryID", "save", use: auth.withAuth(handlers.saveEntry))

        v1.get("integrations", "status", use: auth.withAuth(handlers.integrationsStatus))
    }
}
