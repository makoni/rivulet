// Ported from Miniflux internal/ui/integration_update.go (Apache-2.0); adapted for Swift/SQLite and
// for the console path, which is the port's own: the reference has this path only as its web form.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet integration-credentials` — set one account's credential pairs, then exit.
    ///
    /// The reference reaches these values through its web form, so the prompts and the order they
    /// are asked in are the port's own; what is ported is what that handler does with the values it
    /// is given. The prompts follow the order the handler reads its rules in — the Fever pair
    /// first, then the Google Reader pair — so the reads and the checks line up.
    ///
    /// A read that comes back blank keeps what the row already holds, which is what the reference
    /// does for the two password fields. On the name side upstream writes what was submitted, so a
    /// blank field clears the stored name there; this port keeps the value instead, because a
    /// command line reads blank as "not given", and the duplicate check sees the kept name where
    /// the reference's guard would skip an empty field — recorded in `docs/parity.md`. The values
    /// stored are the derived ones: the Fever pair as the digest of `name:password`, the Google
    /// Reader pair as the hash at the reference cost, and the names as read without the lowercase
    /// the account name gets. The rules are checked before anything is written, and the wording of
    /// a failure is the port's own, because upstream reports through its session flash. The
    /// migrations run when `RUN_MIGRATIONS` is on, as the other commands have them gated.
    ///
    /// With `--provider` the command takes one provider's settings instead — webhook, ntfy, apprise,
    /// pushover or telegram — reading that provider's fields in the order the `integrations` table
    /// declares them. The ntfy api token, the ntfy password, the Pushover token and the Telegram bot
    /// token are read as secure input — the port's own choice, as the reference's form shows them as
    /// plain text fields; the webhook secret is not a prompt, because the reference generates it. A
    /// blank read keeps what the row holds, a `-` clears the text field, a flag reads
    /// `yes`/`no`/`y`/`n`/`true`/`false`/`1`/`0` in any case, the nullable topic id reads an
    /// integer, and an unparsable flag or topic id ends the run before anything is written. On the
    /// webhook the reference's rule is ported as it reads: an enabled run with no url turns the flag
    /// off and clears the secret, an enabled run with a url generates the secret when none is
    /// stored, an already-set secret is kept, and a disabled run clears the url and the secret. The
    /// run prints `Saved <provider> settings for <account>.`, and on the webhook the secret it stored
    /// before that line.
    struct IntegrationCredentials: AsyncCommand {
        struct Signature: CommandSignature {
            @Option(name: "provider",
                help: "One provider's settings instead of the credential pairs: "
                    + "webhook, ntfy, apprise, pushover or telegram")
            var provider: String?

            init() {}
        }

        /// The provider names the command reads.
        private static let providers = ["webhook", "ntfy", "apprise", "pushover", "telegram"]

        let environment: [String: String]

        var help: String {
            "Sets one account's Google Reader and Fever credentials and prints the Fever api_key, "
                + "or one provider's settings with --provider."
        }

        func run(using context: CommandContext, signature: Signature) async throws {
            // The provider is read before any prompt, so an unknown one ends the run before the
            // command asks for anything.
            let provider = try Self.providerName(signature.provider)

            let config = try Config.load(environment: environment)
            LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)

            let rivulet = try await ApplicationFactory.make(config: config)
            try await rivulet.storage.prepare()
            if config.runMigrations {
                try await rivulet.application.autoMigrate()
            }

            let console = context.console
            if provider == nil {
                let values = Values(account: read(console, prompt: "Account: ", secure: false),
                    feverName: read(console, prompt: "Fever username: ", secure: false),
                    feverPassword: read(console, prompt: "Fever password: ", secure: true),
                    googleReaderName: read(console, prompt: "Google Reader username: ", secure: false),
                    googleReaderPassword: read(console, prompt: "Google Reader password: ", secure: true))

                do {
                    try await rivulet.storage.withConnection { connection in
                        try await store(values, users: UserRepository(connection), console: console)
                    }
                } catch {
                    try? await rivulet.shutdown()
                    throw error
                }

                try await rivulet.shutdown()
                return
            }

            let account = read(console, prompt: "Account: ", secure: false)
            do {
                try await rivulet.storage.withConnection { connection in
                    try await storeProvider(provider!, account, console: console,
                        settings: IntegrationRepository(connection), users: UserRepository(connection))
                }
            } catch {
                try? await rivulet.shutdown()
                throw error
            }

            try await rivulet.shutdown()
        }

        /// What one run read: the account name and the two credential pairs, each already trimmed.
        private struct Values: Sendable {
            let account: String
            let feverName: String
            let feverPassword: String
            let googleReaderName: String
            let googleReaderPassword: String
        }

        /// The write, in the reference's order: find the row, check the names, derive, store,
        /// print.
        private func store(_ values: Values, users: UserRepository, console: any Console) async throws {
            let user = try await users.fetch(username: values.account)
            guard let user else {
                throw CLIError("There is no account named \(values.account).")
            }
            let id = try user.requireID()

            // A blank read keeps what the row holds, which is the rule the pins read on both sides.
            let fever = values.feverName.isEmpty ? user.feverUsername : values.feverName
            let googleReader = values.googleReaderName.isEmpty ? user.googleReaderUsername
                : values.googleReaderName

            if let rule = try await checkDuplicates(fever, googleReader, userID: id, users) {
                throw CLIError(message(for: rule))
            }

            // Upstream refreshes a stored value only when a password was given, so a blank read
            // leaves the stored value as it was.
            let feverToken = values.feverPassword.isEmpty ? user.feverToken
                : FeverToken.derive(username: fever ?? "", password: values.feverPassword)
            let googleReaderHash = values.googleReaderPassword.isEmpty ? user.googleReaderPasswordHash
                : try BcryptHasher().hash(values.googleReaderPassword)

            try await users.updateIntegration(user, feverUsername: fever, feverToken: feverToken,
                googleReaderUsername: googleReader, googleReaderPasswordHash: googleReaderHash)
            console.print("Fever api_key: \(feverToken ?? "")")
        }

        /// The provider settings read, resolved against the stored row, and saved, in the column
        /// order the `integrations` table declares them for the provider. The reference reads only
        /// the provider's fields and writes the whole row, so the fields of the other providers keep
        /// what the row holds.
        private func storeProvider(_ provider: String, _ account: String, console: any Console,
            settings: IntegrationRepository, users: UserRepository) async throws {
            let user = try await users.fetch(username: account)
            guard let user else {
                throw CLIError("There is no account named \(account).")
            }
            let id = try user.requireID()
            var resolved = try await settings.settings(userID: id)

            switch provider {
            case "webhook":
                let enabled = try promptFlag(console, "Webhook enabled (yes/no): ",
                    stored: resolved.webhookEnabled)
                // The reference merges the form into the row before its rule reads it, so the url as
                // read is stored first; its form submits no secret, so an already-generated one is kept
                // as the row holds it.
                resolved.webhookURL = promptText(console, "Webhook url: ", stored: resolved.webhookURL)
                if enabled {
                    if resolved.webhookURL.isEmpty {
                        resolved.webhookEnabled = false
                        resolved.webhookSecret = ""
                    } else {
                        resolved.webhookEnabled = true
                        if resolved.webhookSecret.isEmpty {
                            resolved.webhookSecret = ApiKeyToken.generate()
                        }
                    }
                } else {
                    resolved.webhookEnabled = false
                    resolved.webhookURL = ""
                    resolved.webhookSecret = ""
                }

            case "ntfy":
                resolved.ntfyEnabled = try promptFlag(console, "Ntfy enabled (yes/no): ",
                    stored: resolved.ntfyEnabled)
                resolved.ntfyURL = promptText(console, "Ntfy server url: ", stored: resolved.ntfyURL)
                resolved.ntfyTopic = promptText(console, "Ntfy topic: ", stored: resolved.ntfyTopic)
                resolved.ntfyAPIToken = promptText(console, "Ntfy api token: ", secure: true,
                    stored: resolved.ntfyAPIToken)
                resolved.ntfyUsername = promptText(console, "Ntfy username: ",
                    stored: resolved.ntfyUsername)
                resolved.ntfyPassword = promptText(console, "Ntfy password: ", secure: true,
                    stored: resolved.ntfyPassword)
                resolved.ntfyIconURL = promptText(console, "Ntfy icon url: ", stored: resolved.ntfyIconURL)
                resolved.ntfyInternalLinks = try promptFlag(console, "Ntfy internal links (yes/no): ",
                    stored: resolved.ntfyInternalLinks)

            case "apprise":
                resolved.appriseEnabled = try promptFlag(console, "Apprise enabled (yes/no): ",
                    stored: resolved.appriseEnabled)
                resolved.appriseURL = promptText(console, "Apprise api url: ", stored: resolved.appriseURL)
                resolved.appriseServicesURL = promptText(console, "Apprise services urls: ",
                    stored: resolved.appriseServicesURL)

            case "pushover":
                resolved.pushoverEnabled = try promptFlag(console, "Pushover enabled (yes/no): ",
                    stored: resolved.pushoverEnabled)
                resolved.pushoverUser = promptText(console, "Pushover user: ", stored: resolved.pushoverUser)
                resolved.pushoverToken = promptText(console, "Pushover token: ", secure: true,
                    stored: resolved.pushoverToken)
                resolved.pushoverDevice = promptText(console, "Pushover device: ",
                    stored: resolved.pushoverDevice)
                resolved.pushoverPrefix = promptText(console, "Pushover prefix: ",
                    stored: resolved.pushoverPrefix)

            default:
                resolved.telegramBotEnabled = try promptFlag(console, "Telegram bot enabled (yes/no): ",
                    stored: resolved.telegramBotEnabled)
                resolved.telegramBotToken = promptText(console, "Telegram bot token: ", secure: true,
                    stored: resolved.telegramBotToken)
                resolved.telegramBotChatID = promptText(console, "Telegram bot chat id: ",
                    stored: resolved.telegramBotChatID)
                resolved.telegramBotTopicID = try promptTopicID(console, "Telegram bot topic id: ",
                    stored: resolved.telegramBotTopicID)
                resolved.telegramBotDisableWebPagePreview = try promptFlag(
                    console, "Telegram bot disable web page preview (yes/no): ",
                    stored: resolved.telegramBotDisableWebPagePreview)
                resolved.telegramBotDisableNotification = try promptFlag(
                    console, "Telegram bot disable notification (yes/no): ",
                    stored: resolved.telegramBotDisableNotification)
                resolved.telegramBotDisableButtons = try promptFlag(
                    console, "Telegram bot disable buttons (yes/no): ",
                    stored: resolved.telegramBotDisableButtons)
            }

            try await settings.save(resolved, userID: id)
            if provider == "webhook" {
                console.print("Webhook secret: \(resolved.webhookSecret)")
            }
            console.print("Saved \(provider) settings for \(account).")
        }

        /// One text field as the command reads it: blank keeps what the row holds, the dash clears
        /// it, and anything else is the value read, trimmed as `askCredentials` trims.
        private func promptText(_ console: any Console, _ prompt: String, secure: Bool = false,
            stored: String) -> String {
            let value = read(console, prompt: prompt, secure: secure)
            if value.isEmpty { return stored }
            return value == "-" ? "" : value
        }

        /// One flag as the command reads it: blank keeps what the row holds, and the words are the
        /// port's own, accepted in any case (the reference's checkbox posts `1` or nothing).
        private func promptFlag(_ console: any Console, _ prompt: String, stored: Bool) throws -> Bool {
            let value = read(console, prompt: prompt, secure: false)
            if value.isEmpty { return stored }
            switch value.lowercased() {
            case "yes", "y", "true", "1": return true
            case "no", "n", "false", "0": return false
            default:
                throw CLIError("invalid flag value: \(value) "
                    + "(expected yes, no, y, n, true, false, 1 or 0)")
            }
        }

        /// The nullable topic id as the command reads it: blank keeps what the row holds, the dash
        /// clears it to null, and anything else must read as an integer.
        private func promptTopicID(_ console: any Console, _ prompt: String, stored: Int?) throws -> Int? {
            let value = read(console, prompt: prompt, secure: false)
            if value.isEmpty { return stored }
            if value == "-" { return nil }
            guard let id = Int(value) else {
                throw CLIError("invalid telegram bot topic id: \(value) (expected an integer, a dash or blank)")
            }
            return id
        }

        /// The provider as the command reads it, checked before any prompt so an unknown one ends the
        /// run before the command asks for anything; the wording is the port's own.
        private static func providerName(_ value: String?) throws -> String? {
            guard let value else { return nil }
            guard providers.contains(value) else {
                throw CLIError("unknown provider: \(value) "
                    + "(expected webhook, ntfy, apprise, pushover or telegram)")
            }
            return value
        }

        /// The two checks, in the order the reference reads them.
        ///
        /// Upstream guards each check with `!= ""`, so a blank name is not read against the storage
        /// layer at all; the rule function names the first rule the input fails on, and the pins
        /// for the order are `IntegrationValidationTests`.
        private func checkDuplicates(_ fever: String?, _ googleReader: String?, userID: Int,
            _ users: UserRepository) async throws -> IntegrationValidationRule? {
            let feverIsDuplicate = hasName(fever)
                ? try await users.hasDuplicateFeverUsername(userID: userID, feverUsername: fever ?? "")
                : false
            let googleReaderIsDuplicate = hasName(googleReader)
                ? try await users.hasDuplicateGoogleReaderUsername(
                    userID: userID, googleReaderUsername: googleReader ?? "")
                : false
            return IntegrationValidation.validate(feverUsername: fever ?? "",
                feverNameIsDuplicate: feverIsDuplicate,
                googleReaderUsername: googleReader ?? "",
                googleReaderNameIsDuplicate: googleReaderIsDuplicate)
        }

        /// Whether a name reaches the storage layer at all, which is upstream's `!= ""` guard.
        private func hasName(_ name: String?) -> Bool {
            name.map { !$0.isEmpty } ?? false
        }

        /// Reads one line and trims it, as `askCredentials` does. The prompt wording is the port's
        /// own; the flag says which path the read takes, and `IntegrationCredentialsTests` reads
        /// that flag.
        private func read(_ console: any Console, prompt: String, secure: Bool) -> String {
            console.print(prompt, newLine: false)
            return console.input(isSecure: secure).trimmingCharacters(in: .whitespaces)
        }

        /// The wording the port prints for a rule; the reference's locale strings are not ported.
        private func message(for rule: IntegrationValidationRule) -> String {
            switch rule {
            case .duplicateFeverUsername:
                return "Another account already uses that Fever username."
            case .duplicateGoogleReaderUsername:
                return "Another account already uses that Google Reader username."
            }
        }
    }
}
