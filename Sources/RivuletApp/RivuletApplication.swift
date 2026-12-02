import RivuletCore
import Vapor

/// A fully configured Rivulet application.
///
/// Built by ``ApplicationFactory``: the Vapor server with its HTTP routes, the SQLite storage
/// wrapper, the fetcher the routes and the refresh path share, and the notification client and
/// dispatcher the providers send through. The caller owns the lifecycle — prepare the storage,
/// migrate, then serve — and calls ``shutdown()`` exactly once.
public struct RivuletApplication: Sendable {
    /// The Vapor application (server, database, routes).
    public let application: Application

    /// The storage wrapper; the raw Fluent database stays private to it.
    public let storage: SQLiteStorage

    /// The fetcher the routes that read a document and the refresh path run through.
    public let fetcher: Fetcher

    /// The fetcher the media proxy route reads the origin through, with the media proxy's own
    /// timeout.
    public let mediaFetcher: Fetcher

    /// The client every notification provider sends through, built with the value
    /// `INTEGRATION_ALLOW_PRIVATE_NETWORKS` carries.
    public let integrationClient: IntegrationHTTPClient

    /// The notification dispatcher the refresh path and the two API write handlers send through.
    public let dispatcher: IntegrationDispatcher

    /// Shuts down the clients the two fetchers are holding, the server, the database pools and the
    /// lifecycle handlers.
    ///
    /// Runs a best-effort truncating WAL checkpoint after the clients are closed and before the
    /// teardown so the main database file holds every committed transaction and the `-wal` file
    /// does not linger. A failing checkpoint — a busy reader or a damaged database — is logged and
    /// never prevents the teardown itself.
    public func shutdown() async throws {
        try await fetcher.shutdown()
        try await mediaFetcher.shutdown()
        try await integrationClient.shutdown()

        do {
            try await storage.checkpoint()
        } catch {
            application.logger.warning("WAL checkpoint on shutdown failed: \(error)")
        }
        try await application.asyncShutdown()
    }
}
