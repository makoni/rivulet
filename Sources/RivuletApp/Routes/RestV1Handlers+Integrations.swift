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
    /// flags of the settings row, which is what `docs/parity.md` records as the narrowed rule.
    ///
    /// The reference's `HasSaveEntry` answers false for a read that fails rather than reporting the
    /// error, so a failing settings read answers false here too; the account read still answers the 500,
    /// as the reference's `UserByID` does. The scan half is pinned by `RestV1IntegrationsStatusTests`,
    /// which drops the `integrations` table so only that read can fail; the account half is stated here
    /// because no request the suite can build makes only it fail.
    func integrationsStatus(request: Request, userID: Int) async throws -> Response {
        let headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })

        let read: (found: Bool, hasIntegrations: Bool)
        do {
            read = try await storage.withConnection { connection in
                let found = try await UserRepository(connection).fetch(id: userID) != nil
                // `HasSaveEntry` keeps its own answer for a scan failure, so the flags are read without
                // the read's failure reaching the handler.
                let settings = try? await IntegrationRepository(connection).settings(userID: userID)
                return (found, settings.map { $0.webhookEnabled || $0.appriseEnabled } ?? false)
            }
        } catch {
            return answer(status: .internalServerError, message: String(describing: error), headers: headers)
        }

        // The reference answers the 404 shape for a row its own read does not find. No request this
        // suite can build reaches it, because the read that hands the handler the id read the same row,
        // so the branch is stated here rather than pinned.
        guard read.found else {
            return answer(status: .notFound, message: "resource not found", headers: headers)
        }
        return RestV1Response.response(status: .ok,
            document: RestV1Shape.integrationsStatusDocument(read.hasIntegrations), headers: headers)
    }
}
