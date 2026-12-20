import ConsoleKit
import RivuletCore

extension RivuletCLI {
    /// `rivulet migrate` — creates or updates the database schema.
    ///
    /// Always migrates, even when `RUN_MIGRATIONS=false`: that flag only controls automatic upgrades.
    struct Migrate: AsyncCommand {
        struct Signature: CommandSignature {
            init() {}
        }

        let environment: [String: String]

        var help: String { "Creates or updates the database schema." }

        func run(using context: CommandContext, signature: Signature) async throws {
            let config = try Config.load(environment: environment)
            LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)

            let rivulet = try await ApplicationFactory.make(config: config)
            do {
                try await rivulet.storage.prepare()
                try await Self.runMigrations(on: rivulet.storage, console: context.console)
            } catch {
                try? await rivulet.shutdown()
                throw error
            }
            try await rivulet.shutdown()
        }

        private static func runMigrations(on storage: SQLiteStorage, console: any Console) async throws {
            let applied = try await storage.migrate()
            guard !applied.isEmpty else {
                console.print("The database schema is up to date.")
                return
            }
            let names = applied.joined(separator: ", ")
            console.print("Applied \(applied.count) migration(s): \(names).")
        }
    }
}
