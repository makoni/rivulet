// The port's own command: Miniflux has no per-feed retention setting, so there is no `rivulet
// retention` there to match. The wording of its line and the shape of its flags are recorded in
// `docs/parity.md`; the rule the values it writes are read by is `EntryRepository.archive`, pinned by
// `RetentionPerFeedTests`, and the write itself is pinned by `FeedRetentionCommandTests`. The name is
// the port's own too: `FeedRetention` rather than `Retention`, which `RivuletCore.Retention` already
// names and `Cleanup.swift` uses.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet retention` — one feed's own retention ages, shown or set, then exit.
    ///
    /// The row is the one the account has with that url, as `Remove` reads it: the same url on another
    /// account is a different row. A flag names one column, so a flag the run is not given leaves that
    /// column as the row holds it, and a run given neither flag writes nothing. A value is a number of
    /// days, the word `never`, which stores -1 because the command line cannot carry a negative number
    /// (ConsoleKit reads one as an option), or the word `default`, which clears the override so the
    /// row follows the global setting again; any other value is reported before anything is written. The
    /// line the run prints names the account, the row and the two ages as they stand after the write,
    /// and the migrations run when `RUN_MIGRATIONS` is on, as the other commands have them gated.
    struct FeedRetention: AsyncCommand {
        struct Signature: CommandSignature {
            @Argument(name: "url", help: "Feed url to read or set")
            var url: String

            @Option(name: "user", help: "Account the row belongs to")
            var user: String?

            @Option(name: "read-days",
                help: "The feed's own read age: a number of days, never, or default")
            var readDays: String?

            @Option(name: "unread-days",
                help: "The feed's own unread age: a number of days, never, or default")
            var unreadDays: String?

            init() {}
        }

        /// The environment the configuration is read from.
        let environment: [String: String]

        /// The line `--help` shows for this command.
        var help: String { "Shows or sets a feed's own retention ages, then exits." }

        func run(using context: CommandContext, signature: Signature) async throws {
            try await CommandRuntime.withStorage(environment: environment) { storage in
                let (accountName, feed) = try await settings(signature, on: storage)
                context.console.print("Retention for \(accountName): \(diagnosticOrigin(signature.url)): "
                    + "read \(Self.daysLabel(feed.archiveReadDays)), unread \(Self.daysLabel(feed.archiveUnreadDays))")
            }
        }

        /// Resolves the account, reads the row it has with that url, writes the values the flags name
        /// and answers the ages as the row stands after the write. The reads and the write run on one
        /// checkout, and every value is read before anything is written.
        private func settings(_ signature: Signature, on storage: SQLiteStorage) async throws
            -> (accountName: String, feed: Feed) {
            let url = signature.url
            let userName = signature.user ?? ""

            // The values are read before the row is, so a run that cannot read one of them reports it
            // without writing anything.
            let readDays = try Self.age(name: "read-days", value: signature.readDays)
            let unreadDays = try Self.age(name: "unread-days", value: signature.unreadDays)

            return try await FeedCommandAccount.settings(on: storage, name: userName, url: url) { feed in
                if signature.readDays != nil { feed.archiveReadDays = readDays }
                if signature.unreadDays != nil { feed.archiveUnreadDays = unreadDays }
            }
        }

        /// One flag as the command reads it: the word `default` answers nil — the row follows the global
        /// setting — the word `never` answers -1, an integer answers itself, and anything else is
        /// reported.
        private static func age(name: String, value: String?) throws -> Int? {
            guard let value else { return nil }
            switch value {
            case "default": return nil
            case "never": return -1
            default:
                guard let days = Int(value) else {
                    throw CLIError(
                        "invalid --\(name) value: \(value) (expected a number of days, never or default)")
                }
                return days
            }
        }

        /// The value as the line prints it: `default` when the row has none, `never` for a negative
        /// age, and the number of days otherwise.
        private static func daysLabel(_ days: Int?) -> String {
            guard let days else { return "default" }
            return days < 0 ? "never" : "\(days) days"
        }
    }
}
