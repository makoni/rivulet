import Fluent
import FluentSQLiteDriver
import RivuletCore
import Vapor

/// Builds the Vapor application around a ``Config``.
public enum ApplicationFactory {
    /// Opens the database for a one-shot command. A failed migration must also shut down
    /// Vapor, since the caller only takes ownership once preparation succeeds.
    static func makePrepared(config: Config) async throws -> RivuletApplication {
        let rivulet = try await make(config: config)
        do {
            try await rivulet.storage.prepare()
            if config.runMigrations {
                try await rivulet.storage.migrate()
            }
            return rivulet
        } catch {
            try? await rivulet.shutdown()
            throw error
        }
    }

    /// Builds an application: the server address from `LISTEN_ADDR`, the SQLite database, the schema
    /// migrations and the HTTP routes.
    ///
    /// The application is not started and the storage is not prepared: commands prepare the storage
    /// (`journal_mode=WAL` first), run or skip migrations, boot and serve.
    ///
    /// The refresh runner is the seam the feed route reads through. The default is the pipeline built
    /// around the application's own fetcher, which is what `serve` runs; a pin that needs to record
    /// whether the half ran names its own runner here rather than standing in for the network half.
    ///
    /// The notification client and the dispatcher are built here too: the client is the one the
    /// providers send through and the one `shutdown()` closes, and the dispatcher is the one the
    /// refresh pipeline and the two API write handlers use.
    ///
    /// - Parameters:
    ///   - config: The loaded configuration.
    ///   - runner: The refresh half the routes run through, or `nil` for the pipeline.
    /// - Throws: Errors from building the Vapor application.
    public static func make(config: Config, runner: FeedRefreshRunner? = nil) async throws -> RivuletApplication {
        let application = try await Application.make(.production)

        application.http.server.configuration.hostname = config.listenAddress.host
        application.http.server.configuration.port = config.listenAddress.port

        application.databases.use(.sqlite(.file(config.databasePath)), as: .sqlite)
        application.migrations.add(SchemaMigrations.all)

        // Fluent and SQLiteKit include bound values in debug logs, including credentials.
        var databaseLogger = application.logger
        databaseLogger.logLevel = max(databaseLogger.logLevel, .info)
        let database = application.db(.sqlite, logger: databaseLogger)
        let storage = SQLiteStorage(database: database, path: config.databasePath)
        // The readiness probes run the storage's own ping, as the reference's probe runs `store.Ping()`.
        HealthRoutes.register(on: application, ping: { try await storage.ping() })
        // The fetcher belongs to the application, so the routes that read a document through it and
        // the refresh path that runs through it are the same one, and the teardown closes it once.
        let fetcher = Fetcher(options: config.fetcher)
        // One link side for the client APIs that rewrite media links and the route that serves them.
        let mediaProxy = MediaProxy(options: config.mediaProxy, baseURL: config.baseURL)
        // The notification client and the dispatcher the refresh path, the two API write handlers and the
        // save route send through, built with the private-network value the configuration carries.
        let integrationClient = IntegrationHTTPClient(
            allowPrivateNetworks: config.integrationAllowPrivateNetworks)
        let dispatcher = IntegrationDispatcher(storage: storage, client: integrationClient,
            logger: application.logger)
        IconRoutes.register(on: application, storage: storage)
        FeverRoutes.register(on: application, storage: storage, mediaProxy: mediaProxy,
            dispatcher: dispatcher)
        GoogleReaderRoutes.register(on: application, storage: storage, hasher: BcryptHasher(),
            baseURL: config.baseURL,
            finder: SubscriptionFinder(fetcher: fetcher, options: config.fetcher),
            mediaProxy: mediaProxy, dispatcher: dispatcher)
        let refreshes = ManualRefreshes(runner ?? RefreshPipeline(storage: storage, fetcher: fetcher,
            options: config.fetcher, nextCheck: config.nextCheck, clock: SystemClock(),
            dispatcher: dispatcher))
        RestV1Routes.register(on: application, storage: storage, hasher: BcryptHasher(),
            runner: refreshes, mediaProxy: mediaProxy, dispatcher: dispatcher)
        // The media proxy reads the origin through a fetcher of its own, because the reference
        // gives that request its own timeout, and it passes the body through as the origin sent it.
        let mediaOptions = Self.mediaFetcherOptions(config)
        let mediaFetcher = Fetcher(options: mediaOptions)
        MediaProxyRoutes.register(on: application, mediaProxy: mediaProxy, fetcher: mediaFetcher,
            builder: FetchRequestBuilder(options: mediaOptions))
        return RivuletApplication(application: application, storage: storage, fetcher: fetcher,
            mediaFetcher: mediaFetcher, integrationClient: integrationClient, dispatcher: dispatcher,
            refreshes: refreshes)
    }

    /// The fetcher options of the media proxy route: the configured ones, with
    /// `MEDIA_PROXY_HTTP_CLIENT_TIMEOUT` as the timeout and no content decoding, so the request asks
    /// for no encoding and a body the origin encodes anyway passes through with its
    /// `Content-Encoding`. No proxy is carried: the media request is always a direct one, so the
    /// private-network check runs on every hop.
    static func mediaFetcherOptions(_ config: Config) -> FetcherOptions {
        let options = config.fetcher
        return FetcherOptions(timeout: config.mediaProxy.httpClientTimeout, userAgent: options.userAgent,
            acceptHeader: options.acceptHeader, maxBodySize: options.maxBodySize,
            maxRedirects: options.maxRedirects, decompression: false,
            ignoreHTTPCache: options.ignoreHTTPCache, proxyURL: nil,
            allowPrivateNetworks: options.allowPrivateNetworks)
    }
}
