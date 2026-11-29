import FluentKit
import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletCore

/// A REST v1 route suite: every request it sends carries the API key `token`.
protocol RestV1Suite {
    /// The API key the suite's requests send as `X-Auth-Token`.
    var token: String { get }
}

extension RestV1Suite {
    /// Sends `method path` to the served app with the suite's API key, and `body` as JSON when given.
    func request(_ app: Application, _ base: String, method: HTTPMethod, path: String,
        body: String = "") async throws -> ClientResponse {
        try await app.client.send(method, to: URI(string: base + path)) { request in
            request.headers.add(name: "X-Auth-Token", value: token)
            if !body.isEmpty {
                request.headers.add(name: "Content-Type", value: "application/json")
                request.body = .init(string: body)
            }
        }
    }

    /// The response body as UTF-8 text; fails the test when there is no body.
    func body(of response: ClientResponse) throws -> String {
        let body = try #require(response.body)
        return String(decoding: body.readableBytesView, as: UTF8.self)
    }
}

/// Inserts an API key row for `userID` at a fixed creation time. It goes through SQL rather than the
/// repository, so a test can store a value the port would not write itself.
func insertKey(_ connection: any Database, userID: Int, token: String,
    description: String = "phone app") async throws {
    try await RawSQL.sql(on: connection).raw("""
        INSERT INTO api_keys (user_id, token, description, created_at)
        VALUES (\(bind: userID), \(bind: token), \(bind: description), \(bind: 1_000_000_000))
        """).run()
}
