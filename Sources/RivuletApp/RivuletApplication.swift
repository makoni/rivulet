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

    let refreshes: ManualRefreshes

    /// Cancels and joins manual refreshes, then stops notification sends before closing
    /// their HTTP clients and the database. A refresh already writing finishes its transaction.
    ///
    /// A sequential retry after teardown returns immediately, including the error path
    /// where a pool close error was reported after the server stopped.
    ///
    /// Runs a best-effort truncating WAL checkpoint after the clients are closed and before the
    /// teardown so the main database file holds every committed transaction and the `-wal` file
    /// does not linger. A failing checkpoint — a busy reader or a damaged database — is logged and
    /// never prevents the teardown itself.
    public func shutdown() async throws {
        guard !application.didShutdown else { return }
        await refreshes.shutdown()
        await dispatcher.shutdown()
        // A route still unwinding during teardown must not reopen an outbound pool.
        // Finish all cleanup even if one of the clients fails to close.
        var failure: (any Error)?
        for client in [fetcher, mediaFetcher] {
            do { try await client.close() } catch { failure = failure ?? error }
        }
        do { try await integrationClient.close() } catch { failure = failure ?? error }

        do {
            try await storage.checkpoint()
        } catch {
            application.logger.warning("WAL checkpoint on shutdown failed: \(error)")
        }
        do { try await application.asyncShutdown() } catch { failure = failure ?? error }
        if let failure { throw failure }
    }
}
