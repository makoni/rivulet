import RivuletCore

/// Shared lifecycle for one-shot commands. Backup checks its destination before opening SQLite.
enum CommandRuntime {
    static func configure(environment: [String: String]) throws -> Config {
        let config = try Config.load(environment: environment)
        LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)
        return config
    }

    static func withStorage(environment: [String: String],
        _ body: (SQLiteStorage) async throws -> Void) async throws {
        let config = try configure(environment: environment)
        try await withApplication(config: config) { app in
            try await body(app.storage)
        }
    }

    /// Include output in the command's lifetime. On failure, preserve the original error.
    static func withApplication(config: Config,
        _ body: (RivuletApplication) async throws -> Void) async throws {
        let app = try await ApplicationFactory.makePrepared(config: config)
        do {
            try await body(app)
        } catch {
            try? await app.shutdown()
            throw error
        }
        try await app.shutdown()
    }
}
