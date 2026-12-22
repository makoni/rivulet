// The port's own command: Miniflux stores these per-feed values on its feeds table
// (`migrations.go:800` and the columns added around it) but reaches them only through its web form
// (`internal/ui/integration_update.go`), so there is no `rivulet feed-notifications` there to match.
// The name, the flags, and the wording of its line are the port's own, recorded in `docs/parity.md`;
// what is ported is the meaning of the values: the row's own value wins over the account's settings,
// and the empty text field is the value that means "the account's applies", which is why the word
// `default` clears the stored value rather than storing the word.
//
// The flags are the seven per-feed columns, so a flag the run is not given leaves its column as the
// row holds it. The summary reports only whether the three text overrides are set.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet feed-notifications` — one feed's own notification values, shown or set, then exit.
    ///
    /// The row is the one the account has with that url, as `Remove` reads it: the same url on another
    /// account is a different row. A flag names one column, so a flag the run is not given leaves that
    /// column as the row holds it, and a run given no flag writes nothing. The three text flags read a
    /// value or the word `default`, which clears the stored value so the row follows the account's
    /// settings again; the two switch flags read `on` or `off`; the priority flags read an integer, and
    /// `--pushover-priority` also reads the words `lowest` and `low`, which store -2 and -1 because the
    /// command line cannot carry a negative number (ConsoleKit reads one as an option), and no word is
    /// read for `--ntfy-priority`, whose reference values are never negative. Any other value is
    /// reported before anything is written. The line names the values as the row holds them, an empty
    /// text field as `default` and a negative Pushover priority as its word, and the migrations run
    /// when `RUN_MIGRATIONS` is on, as the other commands have them gated.
    struct FeedNotifications: AsyncCommand {
        struct Signature: CommandSignature {
            @Argument(name: "url", help: "Feed url to read or set")
            var url: String

            @Option(name: "user", help: "Account the row belongs to")
            var user: String?

            @Flag(name: "prompt", help: "Read the webhook URL, ntfy topic and Apprise services without echo")
            var prompt: Bool

            @Option(name: "webhook-url",
                help: "The feed's own webhook url, or default to follow the account's")
            var webhookURL: String?

            @Option(name: "ntfy", help: "Send this feed's entries through ntfy: on or off")
            var ntfy: String?

            @Option(name: "ntfy-topic",
                help: "The feed's own ntfy topic, or default to follow the account's")
            var ntfyTopic: String?

            @Option(name: "ntfy-priority", help: "The ntfy priority for this feed: an integer")
            var ntfyPriority: String?

            @Option(name: "pushover", help: "Send this feed's entries through Pushover: on or off")
            var pushover: String?

            @Option(name: "pushover-priority",
                help: "The Pushover priority for this feed: an integer, lowest or low")
            var pushoverPriority: String?

            @Option(name: "apprise-service-urls",
                help: "The feed's own Apprise services, or default to follow the account's")
            var appriseServiceURLs: String?

            init() {}
        }

        /// What one run resolved: the account, the url, and the seven values the row carries after it.
        private struct Outcome: Sendable {
            let accountName: String
            let url: String
            let webhookURL: String
            let ntfyEnabled: Bool
            let ntfyPriority: Int
            let ntfyTopic: String
            let pushoverEnabled: Bool
            let pushoverPriority: Int
            let appriseURLs: String
        }

        /// The environment the configuration is read from.
        let environment: [String: String]

        /// The line `--help` shows for this command.
        var help: String { "Shows or sets a feed's own notification values, then exits." }

        func run(using context: CommandContext, signature: Signature) async throws {
            let config = try Config.load(environment: environment)
            LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)

            let rivulet = try await ApplicationFactory.makePrepared(config: config)

            let outcome: Outcome
            do {
                outcome = try await resolve(signature, on: rivulet.storage, console: context.console)
            } catch {
                try? await rivulet.shutdown()
                throw error
            }

            context.console.print("Notifications for \(outcome.accountName): \(diagnosticOrigin(outcome.url)): "
                + "webhook \(Self.text(outcome.webhookURL)), "
                + "ntfy \(outcome.ntfyEnabled ? "on" : "off") "
                + "(topic \(Self.text(outcome.ntfyTopic)), priority \(outcome.ntfyPriority)), "
                + "pushover \(outcome.pushoverEnabled ? "on" : "off") "
                + "(priority \(Self.pushoverLabel(outcome.pushoverPriority))), "
                + "apprise \(Self.text(outcome.appriseURLs))")

            try await rivulet.shutdown()
        }

        /// Resolves the account, reads the row it has with that url, writes the values the flags name
        /// and answers the values as the row stands after the write. The reads and the write run on one
        /// checkout, and every value is read before anything is written.
        private func resolve(_ signature: Signature, on storage: SQLiteStorage,
            console: any Console) async throws -> Outcome {
            let url = signature.url
            let userName = signature.user ?? ""

            // The values are read before the row is, so a run that cannot read one of them reports it
            // without writing anything.
            if signature.prompt && (signature.webhookURL != nil || signature.ntfyTopic != nil
                || signature.appriseServiceURLs != nil) {
                throw CLIError("--prompt cannot be combined with --webhook-url, --ntfy-topic or --apprise-service-urls")
            }
            let ntfyEnabled = try Self.switch(name: "ntfy", value: signature.ntfy)
            let ntfyPriority = try Self.priority(name: "ntfy-priority", value: signature.ntfyPriority,
                words: [:])
            let pushoverEnabled = try Self.switch(name: "pushover", value: signature.pushover)
            let pushoverPriority = try Self.priority(name: "pushover-priority",
                value: signature.pushoverPriority, words: ["lowest": -2, "low": -1])
            func readOverride(_ flag: String?, _ label: String) throws -> String? {
                var value = flag
                if signature.prompt {
                    let input = try AccountCommand.read(console,
                        prompt: "\(label) (blank keeps, default clears): ", secure: true)
                    if input.isEmpty { return nil }
                    value = input
                }
                return value == "default" ? "" : value
            }
            let webhookURL = try readOverride(signature.webhookURL, "Webhook URL")
            let ntfyTopic = try readOverride(signature.ntfyTopic, "Ntfy topic")
            let appriseURLs = try readOverride(signature.appriseServiceURLs, "Apprise service URLs")

            return try await storage.withConnection { connection in
                let users = UserRepository(connection)
                let feeds = FeedRepository(connection)

                let (userID, accountName, rule) = try await FeedCommandAccount.resolve(
                    name: userName, users: users)
                if let rule { throw CLIError(rule.rawValue) }

                // The row is read through the account, so the row the write applies is the row the
                // account has; a patch that read the url alone answered the row it found first.
                guard let feed = try await feeds.fetch(userID: userID, url: url) else {
                    throw CLIError(FeedValidationRule.feedNotFound.rawValue)
                }

                // A value that reads as nil was not given, so its column is left as the row holds it;
                // the word `default` answers the empty string, which is not nil, so it writes.
                var writes = 0
                if let value = webhookURL { feed.webhookURL = value; writes += 1 }
                if let value = ntfyEnabled { feed.ntfyEnabled = value; writes += 1 }
                if let value = ntfyTopic { feed.ntfyTopic = value; writes += 1 }
                if let value = ntfyPriority { feed.ntfyPriority = value; writes += 1 }
                if let value = pushoverEnabled { feed.pushoverEnabled = value; writes += 1 }
                if let value = pushoverPriority { feed.pushoverPriority = value; writes += 1 }
                if let value = appriseURLs { feed.appriseServiceURLs = value; writes += 1 }
                if writes > 0 { try await feeds.save(feed: feed) }

                return Outcome(accountName: accountName, url: url, webhookURL: feed.webhookURL,
                    ntfyEnabled: feed.ntfyEnabled, ntfyPriority: feed.ntfyPriority,
                    ntfyTopic: feed.ntfyTopic, pushoverEnabled: feed.pushoverEnabled,
                    pushoverPriority: feed.pushoverPriority, appriseURLs: feed.appriseServiceURLs)
            }
        }

        /// One switch flag as the command reads it: `on` or `off`, and anything else is reported.
        private static func `switch`(name: String, value: String?) throws -> Bool? {
            guard let value else { return nil }
            switch value {
            case "on": return true
            case "off": return false
            default:
                throw CLIError("invalid --\(name) value: \(value) (expected on or off)")
            }
        }

        /// One priority flag as the command reads it: an integer, the words the flag names, and
        /// anything else is reported. The words carry the negative numbers, because the command line
        /// reads `-2` as an option.
        private static func priority(name: String, value: String?, words: [String: Int]) throws -> Int? {
            guard let value else { return nil }
            if let word = words[value] { return word }
            guard let number = Int(value) else {
                throw CLIError("invalid --\(name) value: \(value) (expected an integer"
                    + (words.isEmpty ? ")" : ", lowest or low)"))
            }
            return number
        }

        /// A text field as the line prints it: `default` when the row has nothing for it, which is the
        /// value that means the account's settings apply.
        private static func text(_ value: String) -> String { value.isEmpty ? "default" : "set" }

        /// A Pushover priority as the line prints it: the word for the two negative values the flag
        /// reads as words, and the number otherwise.
        private static func pushoverLabel(_ value: Int) -> String {
            switch value {
            case -2: return "lowest"
            case -1: return "low"
            default: return "\(value)"
            }
        }
    }
}
