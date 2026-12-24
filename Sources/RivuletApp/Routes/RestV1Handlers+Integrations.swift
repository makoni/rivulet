// Ported from Miniflux internal/api/user_handlers.go's `getIntegrationsStatusHandler` (Apache-2.0);
// adapted for Swift/SQLite.

import RivuletCore
import Vapor

extension RestV1Handlers {
    /// `getIntegrationsStatusHandler`: the account row is read, and the one-key document is the answer.
    ///
    /// The reference's rule reads the twenty-four flags of the `integrations` table; among them the two
    /// that decide this answer are `webhook_enabled` and `apprise_enabled` — not the ntfy, Pushover or
    /// Telegram flags, which are the other settings this port stores. So the answer here is those two
    /// flags of the settings row, which is what `docs/parity.md` records as the narrowed rule. The rule is
    /// `IntegrationRepository.hasSaveEntry`, the same rule the save route reads.
    ///
    /// The reference's `HasSaveEntry` answers false for a read that fails rather than reporting the
    /// error, so a failing settings read answers false here too; the account read still answers the 500,
    /// as the reference's `UserByID` does. The scan half is pinned by `RestV1IntegrationsStatusTests`,
    /// which drops the `integrations` table so only that read can fail; the account half is stated here
    /// because no request the suite can build makes only it fail.
    func integrationsStatus(request: RestV1Request, userID: Int) async throws -> Response {
        let read: (found: Bool, hasIntegrations: Bool) = try await storage.withConnection { connection in
            (try await UserRepository(connection).fetch(id: userID) != nil,
                await IntegrationRepository(connection).hasSaveEntry(userID: userID))
        }

        guard read.found else { throw RestV1Error.notFound }
        return RestV1Response.response(status: .ok,
            document: RestV1Shape.integrationsStatusDocument(read.hasIntegrations), headers: request.headers)
    }
}
