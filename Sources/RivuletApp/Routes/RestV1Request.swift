// Ported from Miniflux internal/http/request/params.go (Apache-2.0); adapted for Swift/SQLite.

import Vapor

enum RestV1Error: Error {
    case badRequest(String)
    case notFound
}

/// Read IDs and bodies only when the handler reaches that step in its validation order.
struct RestV1Request: Sendable {
    enum Resource: String {
        case feed, category, entry, icon
    }

    private let request: Request
    let headers: RestV1Headers

    init(_ request: Request) {
        self.request = request
        self.headers = RestV1Headers(lines: request.headers.map { (name: $0.name, value: $0.value) })
    }

    var query: String { request.url.query ?? "" }

    func id(_ resource: Resource) throws -> Int {
        let segment = request.parameters.get(resource.rawValue + "ID") ?? ""
        let id = RestV1RouteParam.integer(segment)
        guard id > 0 else { throw RestV1Error.badRequest("invalid \(resource.rawValue) ID") }
        return id
    }

    func decode<T>(_ parse: (String) throws -> T) throws -> T {
        do {
            return try parse(request.body.string ?? "")
        } catch {
            throw RestV1Error.badRequest(String(describing: error))
        }
    }
}
