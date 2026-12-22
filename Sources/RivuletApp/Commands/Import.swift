// The port's own command: Miniflux has no `import`, so the shape of its flags and the wording of
// its lines are recorded in `docs/parity.md`; what is ported is what the reference's OPML handler
// does with the records it reads.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet import` — the rows an OPML document names, then exit.
    ///
    /// The document is the bytes the argument names: for a path, the read gets the file, and for an
    /// `http://` or `https://` value the fetcher answers them, as the reference's import-from-URL
    /// form does — the argument is trimmed first, the request is built from the configured fetcher
    /// options, and a response that carries a failure is reported before its bytes reach the import
    /// path. The rows are the records the import path answers, in the order it answers them, and the
    /// steps it applies are the reference's: the duplicate answer, the category resolution, the
    /// rules, the row. A record that fails a rule stops the run with the earlier rows standing,
    /// because the reference applies the steps per record. The account is the one `--user` names,
    /// read as the account lookup reads a name, or the single account when none is named; both are
    /// the rule `FeedCommandAccount` pins. The migrations run when `RUN_MIGRATIONS` is on, as the
    /// other commands have them gated.
    struct Import: AsyncCommand {
        struct Signature: CommandSignature {
            @Argument(name: "file", help: "OPML file or http(s) URL to read")
            var file: String

            @Option(name: "user", help: "Account to write the rows for")
            var user: String?

            init() {}
        }

        /// What one run resolved: the account and the value the document was read from.
        private struct Outcome: Sendable {
            let accountName: String
            let value: String
        }

        let environment: [String: String]

        var help: String { "Imports the feed rows an OPML file or an http(s) URL names and exits." }

        func run(using context: CommandContext, signature: Signature) async throws {
            let config = try Config.load(environment: environment)
            LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)

            let rivulet = try await ApplicationFactory.makePrepared(config: config)

            let outcome: Outcome
            do {
                outcome = try await resolve(signature, config: config, on: rivulet)
            } catch {
                try? await rivulet.shutdown()
                throw error
            }

            // The name reported is the stored one, not the text the flag carried, because the rows
            // are written for the account the lookup found.
            context.console.print("Imported \(outcome.value) for \(outcome.accountName)")

            try await rivulet.shutdown()
        }

        /// Reads the bytes the document carries, resolves the account and runs the import path for it.
        /// The account is resolved on its own checkout and the import path takes the checkout it
        /// names, so the run does not hold two at once.
        private func resolve(_ signature: Signature, config: Config, on rivulet: RivuletApplication)
            async throws -> Outcome {
            let value = signature.file.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowered = value.lowercased()
            let remote = lowered.hasPrefix("http://") || lowered.hasPrefix("https://")
            let data = try await readDocument(value, remote: remote, config: config, fetcher: rivulet.fetcher)

            let account = try await rivulet.storage.withConnection { connection in
                let resolved = try await FeedCommandAccount.resolve(
                    name: signature.user ?? "", users: UserRepository(connection))
                if let rule = resolved.rule { throw CLIError(rule.rawValue) }
                return (userID: resolved.userID, accountName: resolved.accountName)
            }

            try await OPMLHandler(rivulet.storage).importFeeds(userID: account.userID, data: data)
            return Outcome(accountName: account.accountName, value: remote ? diagnosticOrigin(value) : value)
        }

        /// Answers the bytes for either a path or a URL. The read is the run's own one-shot file read:
        /// the reference reads the request body as a stream, so there is no stream rule here to
        /// mirror. For a URL the fetcher answers the document with its own timeout, size cap and
        /// address policy, and the response is judged the way the refresh pipeline judges one — the
        /// failure a failing status carries is reported before the body is imported.
        private func readDocument(_ value: String, remote: Bool, config: Config, fetcher: Fetcher)
            async throws -> Data {
            guard remote else {
                return try Data(contentsOf: URL(fileURLWithPath: value))
            }

            do {
                let response = try await fetcher.fetch(
                    try FetchRequestBuilder(options: config.fetcher).build(url: value))
                if let failure = response.error() { throw failure }
                return response.body
            } catch let error as FetchError {
                throw CLIError(RefreshPipeline.failureMessage(error))
            }
        }
    }
}
