import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    struct ApiKeys: AsyncCommand {
        struct Signature: CommandSignature {
            @Option(name: "user", help: "Account whose keys to list")
            var user: String?
        }

        let environment: [String: String]
        var help: String { "Lists API key descriptions and UTC timestamps without revealing tokens." }

        func run(using context: CommandContext, signature: Signature) async throws {
            try await RivuletCLI.withApiKeys(environment, user: signature.user, console: context.console) { keys, id in
                let rows = try await keys.list(userID: id)
                guard !rows.isEmpty else { return "No API keys." }
                var lines = ["Description\tCreated (UTC)\tLast used (UTC)"]
                for row in rows {
                    let used = row.lastUsedAt.map(Self.timestamp) ?? "never"
                    lines.append("\(row.description.debugDescription)\t\(Self.timestamp(row.createdAt))\t\(used)")
                }
                return lines.joined(separator: "\n")
            }
        }

        private static func timestamp(_ seconds: Int) -> String {
            Date(timeIntervalSince1970: TimeInterval(seconds)).ISO8601Format()
        }
    }

    struct RemoveApiKey: AsyncCommand {
        struct Signature: CommandSignature {
            // ConsoleKit consumes fields in declaration order. Read --user before the positional value.
            @Option(name: "user", help: "Account that owns the key")
            var user: String?

            @Argument(name: "description", help: "Exact description of the key to revoke")
            var description: String
        }

        let environment: [String: String]
        var help: String { "Revokes one REST API key by its exact description." }

        func run(using context: CommandContext, signature: Signature) async throws {
            let description = signature.description
            try await RivuletCLI.withApiKeys(environment, user: signature.user, console: context.console) { keys, id in
                guard try await keys.remove(userID: id, description: description) else {
                    throw CLIError("API key not found")
                }
                return "Removed API key."
            }
        }
    }

    static func withApiKeys(_ environment: [String: String], user: String?, console: any Console,
        _ action: @escaping @Sendable (ApiKeyRepository, Int) async throws -> String) async throws {
        try await AccountCommand.withStorage(environment: environment) { storage in
            let output = try await storage.withConnection { connection in
                let (id, _, rule) = try await FeedCommandAccount.resolve(
                    name: user ?? "", users: UserRepository(connection))
                if let rule { throw CLIError(rule.rawValue) }
                return try await action(ApiKeyRepository(connection), id)
            }
            console.print(output)
        }
    }
}
