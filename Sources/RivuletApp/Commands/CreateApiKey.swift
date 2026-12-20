// The port's own command: Miniflux has no `create-api-key`, so the shape of its line and the
// wording of what a run prints are recorded in `docs/parity.md`; what is traced to the reference is
// what its web form handler does with the values it is given — the rule order, the write, and the
// account the request carries, which here is the account the command resolves, because a command
// line has no session to read one from.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet create-api-key <description>` — one key row, the token, then exit.
    ///
    /// Creation is the only command that prints the token. Validation follows the
    /// Miniflux web form's rule order, with no duplicate lookup for an empty description.
    struct CreateApiKey: AsyncCommand {
        struct Signature: CommandSignature {
            // ConsoleKit consumes fields in declaration order. Read --user before the positional value.
            @Option(name: "user", help: "Account to write the row for")
            var user: String?

            /// What the key is named. The signature keeps it as a required argument, as ConsoleKit
            /// reads every argument, so the mandatory rule is reached by the empty value the run is
            /// given rather than by an absent argument — which is what the pin runs, and what the
            /// signature parser refuses before the command runs.
            @Argument(name: "description", help: "What the key is named")
            var description: String
        }

        let environment: [String: String]

        var help: String {
            "Creates one api key and prints the token, then exits."
        }

        func run(using context: CommandContext, signature: Signature) async throws {
            let description = signature.description
            try await RivuletCLI.withApiKeys(environment, user: signature.user, console: context.console) { keys, userID in
                let isDuplicate = description.isEmpty ? false
                    : try await keys.apiKeyExists(userID: userID, description: description)
                if let failed = ApiKeyValidation.validateCreation(description: description,
                    descriptionExists: isDuplicate) {
                    throw CLIError(failed.rawValue)
                }

                let key = try await keys.create(userID: userID, token: ApiKeyToken.generate(),
                    description: description)
                return "Api key token: \(key.token)"
            }
        }
    }
}
