import Foundation

/// Rivulet configuration loaded from environment variables.
///
/// Variable names mirror Miniflux where a single value maps cleanly. Parsing follows the
/// upstream semantics (`internal/config/parser.go`): keys and values are trimmed; empty
/// values fall back to the defaults — except `LOG_LEVEL`/`LOG_FORMAT`, whose choices are
/// validated first (an empty value is an error, like upstream); booleans accept
/// `1/yes/true/on` and `0/no/false/off` (case-insensitive). The deliberate deviations are
/// listed in `docs/architecture.md` (`DATABASE_URL` is required and points to a SQLite
/// file, `RUN_MIGRATIONS` defaults to `true`, `LISTEN_ADDR` accepts a single TCP address).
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
    /// Unknown variables are ignored. Keys and values are trimmed; empty values fall back to
    /// the defaults — except the choice options, which validate first (an empty `LOG_LEVEL`
    /// or `LOG_FORMAT` is an error). `DATABASE_URL` is the only required variable.
    ///
    /// - Throws: ``ConfigError`` when a required variable is missing or a value is invalid.
    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> Config {
        Config(
            listenAddress: try parseListenAddress(environment["LISTEN_ADDR"]),
            baseURL: try parseBaseURL(environment["BASE_URL"]),
            databasePath: try parseDatabasePath(environment["DATABASE_URL"]),
            logLevel: try parseEnum(
                LogLevel.self,
                variable: "LOG_LEVEL",
                value: environment["LOG_LEVEL"],
                fallback: .info
            ),
            logFormat: try parseEnum(
                LogFormat.self,
                variable: "LOG_FORMAT",
                value: environment["LOG_FORMAT"],
                fallback: .text
            ),
            runMigrations: try parseBoolean(
                variable: "RUN_MIGRATIONS",
                value: environment["RUN_MIGRATIONS"],
                fallback: true
            ),
            fetcher: try FetcherOptions.load(environment: environment),
            scheduler: try parseSchedulerOptions(environment: environment),
            cleanup: try parseCleanupOptions(environment: environment),
            nextCheck: try parseNextCheckPolicy(environment: environment),
            mediaProxy: try parseMediaProxyOptions(environment: environment),
            integrationAllowPrivateNetworks: try parseBoolean(
                variable: "INTEGRATION_ALLOW_PRIVATE_NETWORKS",
                value: environment["INTEGRATION_ALLOW_PRIVATE_NETWORKS"],
                fallback: false
            )
        )
    }

    /// The scheduler values, with the upstream defaults and the upstream validators: the three
    /// that a positive number is read as require at least one, while `POLLING_LIMIT_PER_HOST`
    /// and `POLLING_PARSING_ERROR_LIMIT` allow zero because there zero is the switch that reads
    /// no filter, and `POLLING_FREQUENCY` is the upstream minute type, so the value is read as
    /// minutes.
    private static func parseSchedulerOptions(
        environment: [String: String]
    ) throws -> SchedulerOptions {
        let minutes = try parseInteger(variable: "POLLING_FREQUENCY",
            rawValue: environment["POLLING_FREQUENCY"], fallback: 60, minimum: 1)
        return SchedulerOptions(
            pollingFrequency: .seconds(minutes * 60),
            batchSize: try parseInteger(variable: "BATCH_SIZE", rawValue: environment["BATCH_SIZE"],
                fallback: 100, minimum: 1),
            workerPoolSize: try parseInteger(variable: "WORKER_POOL_SIZE",
                rawValue: environment["WORKER_POOL_SIZE"], fallback: 16, minimum: 1),
            parsingErrorLimit: try parseInteger(variable: "POLLING_PARSING_ERROR_LIMIT",
                rawValue: environment["POLLING_PARSING_ERROR_LIMIT"], fallback: 3, minimum: 0),
            limitPerHost: try parseInteger(variable: "POLLING_LIMIT_PER_HOST",
                rawValue: environment["POLLING_LIMIT_PER_HOST"], fallback: 0, minimum: 0)
        )
    }

    /// The cleanup values, with the upstream defaults and the upstream validators: hours and the
    /// batch size require at least one, while the two day options have no validator upstream, so a
    /// negative age is read as it is, and the retention pass keeps that status for every feed without
    /// an age of its own.
    private static func parseCleanupOptions(
        environment: [String: String]
    ) throws -> CleanupOptions {
        let hours = try parseInteger(variable: "CLEANUP_FREQUENCY_HOURS",
            rawValue: environment["CLEANUP_FREQUENCY_HOURS"], fallback: 24, minimum: 1)
        let readDays = try parseInteger(variable: "CLEANUP_ARCHIVE_READ_DAYS",
            rawValue: environment["CLEANUP_ARCHIVE_READ_DAYS"], fallback: 60, minimum: Int.min)
        let unreadDays = try parseInteger(variable: "CLEANUP_ARCHIVE_UNREAD_DAYS",
            rawValue: environment["CLEANUP_ARCHIVE_UNREAD_DAYS"], fallback: 180, minimum: Int.min)
        let batchSize = try parseInteger(variable: "CLEANUP_ARCHIVE_BATCH_SIZE",
            rawValue: environment["CLEANUP_ARCHIVE_BATCH_SIZE"], fallback: 10_000, minimum: 1)
        return CleanupOptions(frequency: .seconds(hours * 3600),
            retention: RetentionPolicy(readEntryAgeDays: readDays,
                unreadEntryAgeDays: unreadDays, batchSize: batchSize))
    }

    /// The scheduling policy, with the upstream defaults and the upstream validators: the mode is
    /// a choice, and each of the five numbers is read as positive — the four intervals as minutes,
    /// the factor as a plain count — so zero is rejected for all of them.
    private static func parseNextCheckPolicy(
        environment: [String: String]
    ) throws -> NextCheckPolicy {
        NextCheckPolicy(
            mode: try parseEnum(NextCheckPolicy.Mode.self,
                variable: "POLLING_SCHEDULER",
                value: environment["POLLING_SCHEDULER"],
                fallback: .roundRobin),
            roundRobinMinIntervalMinutes: try parseInteger(
                variable: "SCHEDULER_ROUND_ROBIN_MIN_INTERVAL",
                rawValue: environment["SCHEDULER_ROUND_ROBIN_MIN_INTERVAL"],
                fallback: NextCheckPolicy.defaultRoundRobinMinIntervalMinutes, minimum: 1),
            roundRobinMaxIntervalMinutes: try parseInteger(
                variable: "SCHEDULER_ROUND_ROBIN_MAX_INTERVAL",
                rawValue: environment["SCHEDULER_ROUND_ROBIN_MAX_INTERVAL"],
                fallback: NextCheckPolicy.defaultRoundRobinMaxIntervalMinutes, minimum: 1),
            entryFrequencyMinIntervalMinutes: try parseInteger(
                variable: "SCHEDULER_ENTRY_FREQUENCY_MIN_INTERVAL",
                rawValue: environment["SCHEDULER_ENTRY_FREQUENCY_MIN_INTERVAL"],
                fallback: NextCheckPolicy.defaultEntryFrequencyMinIntervalMinutes, minimum: 1),
            entryFrequencyMaxIntervalMinutes: try parseInteger(
                variable: "SCHEDULER_ENTRY_FREQUENCY_MAX_INTERVAL",
                rawValue: environment["SCHEDULER_ENTRY_FREQUENCY_MAX_INTERVAL"],
                fallback: NextCheckPolicy.defaultEntryFrequencyMaxIntervalMinutes, minimum: 1),
            entryFrequencyFactor: try parseInteger(
                variable: "SCHEDULER_ENTRY_FREQUENCY_FACTOR",
                rawValue: environment["SCHEDULER_ENTRY_FREQUENCY_FACTOR"],
                fallback: NextCheckPolicy.defaultEntryFrequencyFactor, minimum: 1)
        )
    }

    /// The media proxy values, with the upstream defaults and the upstream validators: the mode is a
    /// choice, the resource list needs at least one item and only the three known kinds, the custom
    /// URL must parse as Go's `url.Parse` reads it, the key is the value's bytes, and the timeout
    /// is at least one second.
    private static func parseMediaProxyOptions(
        environment: [String: String]
    ) throws -> MediaProxyOptions {
        let mode = try parseEnum(MediaProxyOptions.Mode.self, variable: "MEDIA_PROXY_MODE",
            value: environment["MEDIA_PROXY_MODE"], fallback: .httpOnly)

        var resourceTypes = MediaProxyOptions.defaults.resourceTypes
        if let raw = environment["MEDIA_PROXY_RESOURCE_TYPES"] {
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

        var customURL: String?
        let rawCustomURL = (environment["MEDIA_PROXY_CUSTOM_URL"] ?? "").trimmingCharacters(in: .whitespaces)
        if !rawCustomURL.isEmpty {
            do {
                _ = try ParsedURL.parse(rawCustomURL)
            } catch {
                throw ConfigError.invalidValue(variable: "MEDIA_PROXY_CUSTOM_URL", value: rawCustomURL,
                    reason: "expected a URL")
            }
            customURL = rawCustomURL
        }

        let rawKey = (environment["MEDIA_PROXY_PRIVATE_KEY"] ?? "").trimmingCharacters(in: .whitespaces)
        let privateKey = rawKey.isEmpty ? MediaProxyOptions.randomKey() : Array(rawKey.utf8)

        let seconds = try parseInteger(variable: "MEDIA_PROXY_HTTP_CLIENT_TIMEOUT",
            rawValue: environment["MEDIA_PROXY_HTTP_CLIENT_TIMEOUT"], fallback: 120, minimum: 1)

        return MediaProxyOptions(mode: mode, customURL: customURL, resourceTypes: resourceTypes,
            privateKey: privateKey, httpClientTimeout: .seconds(seconds))
    }

    // MARK: - Parsing helpers

    /// Parses an integer option. An empty value falls back to the default; the value must be at
    /// least `minimum`, like the upstream validators.
    static func parseInteger(
        variable: String,
        rawValue: String?,
        fallback: Int,
        minimum: Int
    ) throws -> Int {
        let value = (rawValue ?? "").trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else {
            return fallback
        }
        guard let parsed = Int(value) else {
            throw ConfigError.invalidValue(
                variable: variable,
                value: value,
                reason: "expected an integer"
            )
        }
        guard parsed >= minimum else {
            throw ConfigError.invalidValue(
                variable: variable,
                value: value,
                reason: "must be at least \(minimum)"
            )
        }
        return parsed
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

    /// Parses a case-insensitive choice value.
    ///
    /// Upstream runs the choices validator before the empty-value fallback, so an empty
    /// value is an error for these options (unlike string/boolean options).
    static func parseEnum<Value: RawRepresentable & CaseIterable>(
        _ type: Value.Type,
        variable: String,
        value: String?,
        fallback: Value
    ) throws -> Value where Value.RawValue == String {
        guard let value else {
            return fallback
        }
        let normalized = value.trimmingCharacters(in: .whitespaces).lowercased()
        guard let parsed = Value(rawValue: normalized) else {
            let allowed = Value.allCases.map(\.rawValue).joined(separator: ", ")
            throw ConfigError.invalidValue(
                variable: variable,
                value: value,
                reason: "expected one of: \(allowed)"
            )
        }
        return parsed
    }

    /// Parses booleans the way Miniflux does.
    ///
    /// Ported from Miniflux `internal/config/parser.go` (`parseBoolValue`, Apache-2.0);
    /// adapted for Swift. Values are trimmed; empty values fall back to the default.
    static func parseBoolean(
        variable: String,
        value: String?,
        fallback: Bool
    ) throws -> Bool {
        let normalized = (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard !normalized.isEmpty else {
            return fallback
        }
        switch normalized {
        case "1", "yes", "true", "on":
            return true
        case "0", "no", "false", "off":
            return false
        default:
            throw ConfigError.invalidValue(
                variable: variable,
                value: value ?? "",
                reason: "expected a boolean (1/0, true/false, yes/no, on/off)"
            )
        }
    }
}
