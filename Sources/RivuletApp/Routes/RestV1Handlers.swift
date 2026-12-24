// Ported from Miniflux internal/api/user_handlers.go's currentUserHandler (Apache-2.0);
// adapted for Swift/SQLite.

import Foundation
import RivuletCore
import Vapor

/// REST v1 operations share the same account-scoped storage and application services.
struct RestV1Handlers: Sendable {
    let storage: SQLiteStorage
    let runner: FeedRefreshRunner
    let mediaProxy: MediaProxy
    let dispatcher: IntegrationDispatcher?

    func feedExists(userID: Int, feedID: Int) async throws -> Bool {
        try await storage.withConnection { connection in
            try await FeedRepository(connection).feedExists(userID: userID, id: feedID)
        }
    }

    func categoryExists(userID: Int, categoryID: Int) async throws -> Bool {
        try await storage.withConnection { connection in
            try await CategoryRepository(connection).categoryExists(userID: userID, categoryID: categoryID)
        }
    }

    /// The current account uses the authentication error document if the read fails.
    func me(request: RestV1Request, userID: Int) async throws -> Response {
        let user: User?
        do {
            user = try await storage.withConnection { connection in
                try await UserRepository(connection).fetch(id: userID)
            }
        } catch {
            return RestV1Response.answer(for: .userReadFailed, headers: request.headers)
        }

        guard let user else { throw RestV1Error.notFound }
        return RestV1Response.response(status: .ok,
            document: RestV1Shape.userDocument(user, lastLoginAt: Date.now), headers: request.headers)
    }
}
