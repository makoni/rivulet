import Foundation

/// Rivulet configuration loaded from environment variables.
///
/// Variable names follow Miniflux where the settings have the same meaning. Names are
/// matched exactly and values are trimmed. An empty choice or resource list is invalid.
/// Boolean settings accept 1, yes, true or on and 0, no, false or off, ignoring case.
/// The database path is required and automatic migrations are enabled by default.
public struct Config: Sendable, Equatable {
    /// Log verbosity. Matches the Miniflux choices.
    public enum LogLevel: String, Sendable, CaseIterable {
        case debug, info, warning, error
    }

    /// Log output format.
    public enum LogFormat: String, Sendable, CaseIterable {
        case text, json
    }

    /// Address the HTTP server binds to (`LISTEN_ADDR`).
    public let listenAddress: ListenAddress

    /// Public base URL used in generated links (`BASE_URL`).
    public let baseURL: URL

    /// Path to the SQLite database file (`DATABASE_URL`).
    public let databasePath: String

    /// Minimum log level (`LOG_LEVEL`).
    public let logLevel: LogLevel

    /// Log output format (`LOG_FORMAT`).
    public let logFormat: LogFormat

    /// Whether `serve` applies pending migrations at startup (`RUN_MIGRATIONS`).
    public let runMigrations: Bool

    /// Fetcher options (`HTTP_CLIENT_*` and `FETCHER_*`).
    public let fetcher: FetcherOptions

    /// The values the refresh path reads (`POLLING_*`, `BATCH_SIZE`, `WORKER_POOL_SIZE`), as the
    /// reference reads them through `config.Opts`.
    public let scheduler: SchedulerOptions

    /// The values `serve` runs the retention pass with (`CLEANUP_*`), as the reference reads
    /// them through `config.Opts`.
    public let cleanup: CleanupOptions

    /// The scheduling policy the refresh path stamps the next check with (`POLLING_SCHEDULER` and
    /// `SCHEDULER_*`), as the reference reads them through `config.Opts`.
    public let nextCheck: NextCheckPolicy

    /// The media proxy values (`MEDIA_PROXY_*`), as the reference reads them through `config.Opts`.
    public let mediaProxy: MediaProxyOptions

    /// Whether the notification integrations may reach private and loopback addresses
    /// (`INTEGRATION_ALLOW_PRIVATE_NETWORKS`), as the reference reads it through `config.Opts`.
    /// It is off by default, and the integration client blocks private targets unless it is on.
    public let integrationAllowPrivateNetworks: Bool

    /// Creates a configuration value.
    public init(
        listenAddress: ListenAddress,
        baseURL: URL,
        databasePath: String,
        logLevel: LogLevel,
        logFormat: LogFormat,
        runMigrations: Bool,
        fetcher: FetcherOptions = FetcherOptions.defaults,
        scheduler: SchedulerOptions = SchedulerOptions.defaults,
        cleanup: CleanupOptions = CleanupOptions.defaults,
        nextCheck: NextCheckPolicy = NextCheckPolicy(),
        mediaProxy: MediaProxyOptions = MediaProxyOptions.defaults,
        integrationAllowPrivateNetworks: Bool = false
    ) {
        self.listenAddress = listenAddress
        self.baseURL = baseURL
        self.databasePath = databasePath
        self.logLevel = logLevel
        self.logFormat = logFormat
        self.runMigrations = runMigrations
        self.fetcher = fetcher
        self.scheduler = scheduler
        self.cleanup = cleanup
        self.nextCheck = nextCheck
        self.mediaProxy = mediaProxy
        self.integrationAllowPrivateNetworks = integrationAllowPrivateNetworks
    }

    /// Loads the configuration from an environment dictionary.
    ///
    /// Unknown variables are ignored. DATABASE_URL is the only required variable.
    ///
    /// Numeric settings must fit after conversion to seconds or bytes.
    ///
    /// - Throws: ``ConfigError`` when a required variable is missing or a value is invalid.
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Config {
        let values = EnvironmentValues(environment: environment)
        return Config(
            listenAddress: try parseListenAddress(environment["LISTEN_ADDR"]),
            baseURL: try parseBaseURL(environment["BASE_URL"]),
            databasePath: try parseDatabasePath(environment["DATABASE_URL"]),
            logLevel: try values.choice(variable: "LOG_LEVEL", fallback: .info),
            logFormat: try values.choice(variable: "LOG_FORMAT", fallback: .text),
            runMigrations: try values.boolean(variable: "RUN_MIGRATIONS", fallback: true),
            fetcher: try FetcherOptions.load(environment: environment),
            scheduler: try parseSchedulerOptions(values),
            cleanup: try parseCleanupOptions(values),
            nextCheck: try parseNextCheckPolicy(values),
            mediaProxy: try parseMediaProxyOptions(values),
            integrationAllowPrivateNetworks: try values.boolean(
                variable: "INTEGRATION_ALLOW_PRIVATE_NETWORKS", fallback: false)
        )
    }

    private static func parseSchedulerOptions(_ values: EnvironmentValues) throws -> SchedulerOptions {
        let minutes = try values.minutes(variable: "POLLING_FREQUENCY", fallback: 60)
        let defaults = SchedulerOptions.defaults
        return SchedulerOptions(
            pollingFrequency: .seconds(minutes * 60),
            batchSize: try values.integer(variable: "BATCH_SIZE", fallback: defaults.batchSize),
            workerPoolSize: try values.integer(variable: "WORKER_POOL_SIZE", fallback: defaults.workerPoolSize),
            parsingErrorLimit: try values.integer(variable: "POLLING_PARSING_ERROR_LIMIT",
                fallback: defaults.parsingErrorLimit, minimum: 0),
            limitPerHost: try values.integer(variable: "POLLING_LIMIT_PER_HOST",
                fallback: defaults.limitPerHost, minimum: 0)
        )
    }

    private static func parseCleanupOptions(_ values: EnvironmentValues) throws -> CleanupOptions {
        let hours = try values.integer(variable: "CLEANUP_FREQUENCY_HOURS", fallback: 24, maximum: Int.max / 3600)
        // Negative ages disable retention for that status.
        let defaults = RetentionPolicy.default
        let readDays = try values.integer(variable: "CLEANUP_ARCHIVE_READ_DAYS",
            fallback: defaults.readEntryAgeDays, minimum: .min)
        let unreadDays = try values.integer(variable: "CLEANUP_ARCHIVE_UNREAD_DAYS",
            fallback: defaults.unreadEntryAgeDays, minimum: .min)
        let batchSize = try values.integer(variable: "CLEANUP_ARCHIVE_BATCH_SIZE", fallback: defaults.batchSize)
        return CleanupOptions(frequency: .seconds(hours * 3600),
            retention: RetentionPolicy(readEntryAgeDays: readDays,
                unreadEntryAgeDays: unreadDays, batchSize: batchSize))
    }

    private static func parseNextCheckPolicy(_ values: EnvironmentValues) throws -> NextCheckPolicy {
        try NextCheckPolicy(
            mode: values.choice(variable: "POLLING_SCHEDULER", fallback: .roundRobin),
            roundRobinMinIntervalMinutes: values.minutes(variable: "SCHEDULER_ROUND_ROBIN_MIN_INTERVAL",
                fallback: NextCheckPolicy.defaultRoundRobinMinIntervalMinutes),
            roundRobinMaxIntervalMinutes: values.minutes(variable: "SCHEDULER_ROUND_ROBIN_MAX_INTERVAL",
                fallback: NextCheckPolicy.defaultRoundRobinMaxIntervalMinutes),
            entryFrequencyMinIntervalMinutes: values.minutes(variable: "SCHEDULER_ENTRY_FREQUENCY_MIN_INTERVAL",
                fallback: NextCheckPolicy.defaultEntryFrequencyMinIntervalMinutes),
            entryFrequencyMaxIntervalMinutes: values.minutes(variable: "SCHEDULER_ENTRY_FREQUENCY_MAX_INTERVAL",
                fallback: NextCheckPolicy.defaultEntryFrequencyMaxIntervalMinutes),
            entryFrequencyFactor: values.integer(variable: "SCHEDULER_ENTRY_FREQUENCY_FACTOR",
                fallback: NextCheckPolicy.defaultEntryFrequencyFactor)
        )
    }

    private static func parseMediaProxyOptions(_ values: EnvironmentValues) throws -> MediaProxyOptions {
        let mode: MediaProxyOptions.Mode = try values.choice(variable: "MEDIA_PROXY_MODE", fallback: .httpOnly)
        var resourceTypes = MediaProxyOptions.defaults.resourceTypes
        if let raw = values.environment["MEDIA_PROXY_RESOURCE_TYPES"] {
            let value = raw.trimmingCharacters(in: .whitespaces)
            let items = MediaProxyOptions.parseList(value)
            guard !items.isEmpty else {
                throw ConfigError.invalidValue(variable: "MEDIA_PROXY_RESOURCE_TYPES", value: value,
                    reason: "at least one resource type is required")
            }
            for item in items where !MediaProxyOptions.resourceTypeChoices.contains(item) {
                throw ConfigError.invalidValue(variable: "MEDIA_PROXY_RESOURCE_TYPES", value: value,
                    reason: "expected one of: image, video, audio")
            }
            resourceTypes = items
        }

        let customURL = values.text(variable: "MEDIA_PROXY_CUSTOM_URL")
        if let customURL, (try? ParsedURL.parse(customURL)) == nil {
            throw ConfigError.invalidValue(variable: "MEDIA_PROXY_CUSTOM_URL", value: customURL,
                reason: "expected a URL")
        }
        let privateKey = values.text(variable: "MEDIA_PROXY_PRIVATE_KEY").map { Array($0.utf8) }
            ?? MediaProxyOptions.randomKey()
        let seconds = try values.integer(variable: "MEDIA_PROXY_HTTP_CLIENT_TIMEOUT", fallback: 120)
        return MediaProxyOptions(mode: mode, customURL: customURL, resourceTypes: resourceTypes,
            privateKey: privateKey, httpClientTimeout: .seconds(seconds))
    }

    /// `DATABASE_URL` is required, names a SQLite file and must not carry a URL scheme.
    private static func parseDatabasePath(_ rawValue: String?) throws -> String {
        let value = (rawValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else {
            throw ConfigError.missingRequiredVariable("DATABASE_URL")
        }
        // SQLiteKit treats even a single-slash file: URI as a URL. Filesystem
        // checks for backups and journals must address the same file SQLite opens.
        guard !value.hasPrefix("file:"),
              value.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) == nil else {
            throw ConfigError.invalidValue(
                variable: "DATABASE_URL",
                value: value,
                reason: "Rivulet stores data in SQLite, DATABASE_URL must be a file path"
            )
        }
        return value
    }

    /// `LISTEN_ADDR`; the Miniflux default is a single loopback listener.
    private static func parseListenAddress(_ rawValue: String?) throws -> ListenAddress {
        let value = (rawValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else {
            return ListenAddress(host: "127.0.0.1", port: 8080)
        }
        return try ListenAddress.parse(value)
    }

    /// `BASE_URL`; http(s) only, a single trailing slash is trimmed like upstream.
    private static func parseBaseURL(_ rawValue: String?) throws -> URL {
        let fallback = URL(string: "http://localhost")!
        let value = (rawValue ?? "").trimmingCharacters(in: .whitespaces)
        // Upstream has no validator here, so an empty value falls back to the default.
        guard !value.isEmpty else {
            return fallback
        }

        guard
            let url = URL(string: value),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            url.host != nil
        else {
            throw ConfigError.invalidValue(
                variable: "BASE_URL",
                value: value,
                reason: "expected an absolute http(s) URL"
            )
        }

        let trimmed = value.hasSuffix("/") ? String(value.dropLast()) : value
        return URL(string: trimmed) ?? url
    }
}
