// Ported from Miniflux internal/cli/cleanup_tasks.go (Apache-2.0); adapted for Swift/SQLite.
// The command entry is internal/cli/cli.go (-run-cleanup-tasks).

import ConsoleKit
import RivuletCore

extension RivuletCLI {
    /// `rivulet cleanup` — the retention pass once, then exit.
    ///
    /// The port of Miniflux's `-run-cleanup-tasks` flag, limited to the archive step: Miniflux also
    /// removes web sessions, which Rivulet does not have. It uses the `CLEANUP_ARCHIVE_*` values, or a
    /// feed's own ages (`rivulet retention`) for that feed; a negative age keeps that status.
    /// `serve` runs the same pass every `CLEANUP_FREQUENCY_HOURS`.
    /// Migrations run when `RUN_MIGRATIONS` is on, and a failing pass shuts the application down
    /// before the error leaves.
    struct Cleanup: AsyncCommand {
        /// The command takes no arguments; the settings it uses are the `CLEANUP_ARCHIVE_*` values.
        struct Signature: CommandSignature {
            init() {}
        }

        /// The environment the retention policy is read from.
        let environment: [String: String]

        /// The line `--help` shows for this command.
        var help: String { "Runs the retention pass once and exits." }

        /// Runs the archive step and reports what it archived.
        func run(using context: CommandContext, signature: Signature) async throws {
            let config = try Config.load(environment: environment)
            LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)

            let rivulet = try await ApplicationFactory.make(config: config)
            try await rivulet.storage.prepare()
            if config.runMigrations {
                try await rivulet.application.autoMigrate()
            }

            // A pass that fails leaves through the gate, so the app the command opened is shut down
            // before the error does.
            let archived: (read: Int, unread: Int)
            do {
                archived = try await Retention(policy: config.cleanup.retention).run(on: rivulet.storage)
            } catch {
                try? await rivulet.shutdown()
                throw error
            }

            context.console.print("Archived \(archived.read) read and \(archived.unread) unread entries.")
            try await rivulet.shutdown()
        }
    }
}
