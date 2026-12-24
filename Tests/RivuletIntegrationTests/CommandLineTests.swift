import Fluent
import FluentSQLiteDriver
import Foundation
import SQLKit
import Testing
import RivuletApp
import RivuletCore

/// The command surface as runs. The set is complete now, so nothing here reads a placeholder: the two
/// pins that read the placeholder surface were removed when the last two planned entries, `import` and
/// `export`, landed, because a pin that read "not implemented yet" cannot fail once no placeholder is
/// registered. What those runs do is pinned by `OPMLCommandTests`, and the surface itself is the pin
/// that reads the names `--help` lists.
@Suite struct CommandLineTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test func helpListsEveryCommandWithoutConfiguration() async throws {
        let console = TestConsole()

        try await RivuletCLI.run(console: console, environment: [:], arguments: ["rivulet", "--help"])

        let expected = [
            "serve", "migrate", "version",
            "create-admin", "create-user", "reset-password", "remove-user",
            "add", "remove", "list",
            "import", "export", "refresh", "cleanup", "status",
            "integration-credentials", "backup", "vacuum",
        ]
        // The group help lists one command per line, starting with its name.
        let listed = Set(
            console.output
                .split(separator: "\n")
                .compactMap { $0.split(separator: " ").first.map(String.init) }
        )
        for name in expected {
            #expect(listed.contains(name), "`\(name)` is missing from --help:\n\(console.output)")
        }
    }

    @Test func versionPrintsTheVersionWithoutConfiguration() async throws {
        let console = TestConsole()

        try await RivuletCLI.run(console: console, environment: [:], arguments: ["rivulet", "version"])

        #expect(console.output.contains("rivulet \(RivuletCore.version)"), "\(console.output)")
    }

    @Test func concurrentCommandsKeepTheirOutputAndExitCodesSeparate() async throws {
        async let version = SpawnedProcess.runCommand(["version"], environment: [:])
        async let status = SpawnedProcess.runCommand(["status"], environment: [:])
        let (success, failure) = try await (version, status)
        #expect(success.exitCode == 0)
        #expect(success.output.trimmingCharacters(in: .whitespacesAndNewlines) == "rivulet \(RivuletCore.version)")
        #expect(failure.exitCode == 1)
        #expect(failure.output.contains("DATABASE_URL"))
        #expect(!failure.output.contains("rivulet \(RivuletCore.version)"))
    }

    @Test func serveHelpMentionsTheServerOptions() async throws {
        let console = TestConsole()

        try await RivuletCLI.run(console: console, environment: [:], arguments: ["rivulet", "serve", "--help"])

        #expect(console.output.contains("--port"), "\(console.output)")
    }

    @Test func bareInvocationPrintsHelpAndFails() async throws {
        let console = TestConsole()

        do {
            try await RivuletCLI.run(console: console, environment: [:], arguments: ["rivulet"])
            Issue.record("a bare invocation must not succeed")
        } catch {
            #expect(String(describing: error).contains("Missing command"), "\(error)")
        }
        #expect(console.output.contains("Usage:"), "\(console.output)")
    }

    @Test func unknownCommandIsRejected() async throws {
        let console = TestConsole()

        do {
            try await RivuletCLI.run(console: console, environment: [:], arguments: ["rivulet", "frobnicate"])
            Issue.record("an unknown command must not succeed")
        } catch {
            #expect(String(describing: error).contains("Unknown command"), "\(error)")
        }
    }

    @Test func migrateCreatesTheSchema() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        // `RUN_MIGRATIONS` only gates automatic upgrades: `migrate` always migrates.
        let environment = ["DATABASE_URL": directory.path("rivulet.db"), "RUN_MIGRATIONS": "false"]

        let first = TestConsole()
        try await RivuletCLI.run(console: first, environment: environment, arguments: ["rivulet", "migrate"])
        #expect(first.output.contains("Applied 3 migration(s): SchemaV1, SchemaV2, SchemaV3."), "\(first.output)")

        // A second run is a no-op and says so.
        let second = TestConsole()
        try await RivuletCLI.run(console: second, environment: environment, arguments: ["rivulet", "migrate"])
        #expect(second.output.contains("up to date"), "\(second.output)")

        // The schema really exists: open the same file through the application factory.
        let config = try Config.load(environment: environment)
        let rivulet = try await ApplicationFactory.make(config: config)
        do {
            let sql = try #require(rivulet.application.db(.sqlite) as? any SQLDatabase)
            let rows = try await sql.raw("SELECT name FROM sqlite_master WHERE type = 'table'").all()
            let tables = try rows.map { try $0.decode(column: "name", as: String.self) }
            #expect(tables.contains("users"), "\(tables)")
            #expect(tables.contains("entries_fts"), "\(tables)")

            let countRow = try await sql.raw("SELECT COUNT(*) AS count FROM _fluent_migrations").first()
            let count = try countRow?.decode(column: "count", as: Int.self)
            #expect(count == 3)
        } catch {
            try? await rivulet.shutdown()
            throw error
        }
        try await rivulet.shutdown()
    }

    @Test func serveRejectsUnsupportedArgumentsBeforeCreatingTheDatabase() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let databasePath = directory.path("rivulet.db")
        let environment = ["DATABASE_URL": databasePath]

        let cases: [(arguments: [String], expected: String)] = [
            (["serve", "--bogus"], "Input not recognized: --bogus"),
            (["serve", "--port", "abc"], "Could not convert option for `port`"),
            // The case that motivated the early validation: Fluent's boot scan would
            // otherwise revert the schema before Vapor rejects the flag.
            (["serve", "--auto-revert"], "Input not recognized: --auto-revert"),
        ]
        for (arguments, expected) in cases {
            let console = TestConsole()
            do {
                try await RivuletCLI.run(
                    console: console,
                    environment: environment,
                    arguments: ["rivulet"] + arguments
                )
                Issue.record("`\(arguments.joined(separator: " "))` must not succeed")
            } catch {
                #expect(String(describing: error).contains(expected), "\(arguments): \(error)")
            }
            #expect(
                !FileManager.default.fileExists(atPath: databasePath),
                "`\(arguments.joined(separator: " "))` must fail before the database is created"
            )
        }
    }

    @Test func migrateRequiresTheDatabasePath() async throws {
        let console = TestConsole()

        do {
            try await RivuletCLI.run(console: console, environment: [:], arguments: ["rivulet", "migrate"])
            Issue.record("migrate without DATABASE_URL must not succeed")
        } catch {
            #expect(String(describing: error).contains("DATABASE_URL"), "\(error)")
        }
    }

    @Test(arguments: [
        ["create-admin"], ["create-user"], ["reset-password"], ["integration-credentials"],
        ["integration-credentials", "--provider", "webhook"]
    ])
    func closedInputReportsAnErrorInsteadOfCrashing(_ arguments: [String]) throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let message = try runWithoutInput(arguments, database: directory.path("input.db"))
        #expect(message.contains("Unexpected end of input"), "\(message)")
    }

    @Test func hiddenOverridesRequireATerminalBeforeEnablingNotifications() async throws {
        try await withMigratedStorage { database, storage in
            let url = "https://example.com/feed"
            let ids = try await storage.withConnection { connection in
                try await seedFeed(connection, feedURL: url)
            }
            let message = try runWithoutInput(
                ["feed-notifications", url, "--user", "alice", "--prompt", "--ntfy", "on"],
                database: database.path)
            #expect(message.contains("interactive terminal"))
            let enabled = try await storage.withConnection { connection in
                try await FeedRepository(connection).fetch(userID: ids.userID, url: url)?.ntfyEnabled
            }
            #expect(enabled == false)
        }
    }

    @Test func failedExportShutsDownBeforeReportingTheWriteError() async throws {
        try await withMigratedStorage { database, storage in
            _ = try await storage.withConnection { try await seedUser($0) }
            let destination = database.directory.path + "/missing/feed.opml"
            let message = try runWithoutInput(["export", "--file", destination], database: database.path)
            #expect(message.contains("Error:"))
            #expect(!message.contains("Wrote the document"))
            #expect(!FileManager.default.fileExists(atPath: destination))
        }
    }

    @Test(arguments: ["POLLING_FREQUENCY", "CLEANUP_FREQUENCY_HOURS", "HTTP_CLIENT_MAX_BODY_SIZE",
        "SCHEDULER_ROUND_ROBIN_MIN_INTERVAL", "SCHEDULER_ROUND_ROBIN_MAX_INTERVAL",
        "SCHEDULER_ENTRY_FREQUENCY_MIN_INTERVAL", "SCHEDULER_ENTRY_FREQUENCY_MAX_INTERVAL"])
    func overflowingUnitsReportTheVariableBeforeOpeningSQLite(_ variable: String) throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let path = directory.path("overflow.db")
        let message = try runWithoutInput(["status"], database: path, environment: [variable: String(Int.max)])
        #expect(message.contains("invalid value for \(variable)"))
        #expect(!FileManager.default.fileExists(atPath: path))
    }

    private func runWithoutInput(_ arguments: [String], database: String,
        environment: [String: String] = [:]) throws -> String {
        var variables = environment
        variables["DATABASE_URL"] = database
        variables["SWIFT_BACKTRACE"] = "enable=no"
        let result = try SpawnedProcess.runCommand(arguments, environment: variables)
        #expect(result.exitCode == 1)
        #expect(!result.output.contains("Application.shutdown() was not called"))
        return result.output
    }
}
