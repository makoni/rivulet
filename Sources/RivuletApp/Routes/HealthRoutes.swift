// Ported from Miniflux internal/http/server/healthcheck.go (Apache-2.0); adapted for Swift/SQLite.

import Vapor

/// The health probes, registered at the root whatever path `BASE_URL` carries.
///
/// The liveness paths answer `OK` whenever the process serves requests and deliberately do not touch
/// the database. The readiness paths answer `OK` when the database ping succeeds; when it fails they
/// answer the shape `http.Error` writes: status 503, `Content-Type: text/plain; charset=utf-8`,
/// `X-Content-Type-Options: nosniff`, and the message followed by a newline.
///
/// Miniflux registers the probes on method-less `ServeMux` patterns, so nine common methods are
/// registered here to mirror that; a method outside the set answers as the router answers for an
/// unregistered path. `GET /healthcheck` is the readiness probe on the application path, registered for
/// GET only, as the reference registers it; Vapor answers HEAD through the GET route, as Go's `GET`
/// pattern matches HEAD.
enum HealthRoutes {
    /// The methods registered for a method-less upstream pattern: the port's choice of nine common
    /// methods NIO models as cases.
    private static let probeMethods: [HTTPMethod] = [
        .GET, .HEAD, .POST, .PUT, .PATCH, .DELETE, .OPTIONS, .TRACE, .CONNECT,
    ]

    /// The database check the readiness probes run, as the reference's `store.Ping()`.
    private typealias Ping = @Sendable () async throws -> Void

    /// Registers the probes on the application.
    ///
    /// - Parameters:
    ///   - application: The application the paths are registered on.
    ///   - ping: The database check the readiness paths run; the factory passes the storage ping.
    static func register(on application: Application, ping: @escaping @Sendable () async throws -> Void) {
        for method in Self.probeMethods {
            application.on(method, "healthz") { _ in "OK" }
            application.on(method, "liveness") { _ in "OK" }
            application.on(method, "readiness") { _ in try await Self.readiness(ping: ping) }
            application.on(method, "readyz") { _ in try await Self.readiness(ping: ping) }
        }
        application.get("healthcheck") { _ in try await Self.readiness(ping: ping) }
    }

    /// The readiness answer the three paths the reference routes to one probe share.
    private static func readiness(ping: Ping) async throws -> Response {
        do {
            try await ping()
            return Response(status: .ok, headers: Self.plainTextHeaders, body: Response.Body(string: "OK"))
        } catch {
            // `http.Error(w, fmt.Sprintf("Database Connection Error: %q", err), 503)`, including the
            // `nosniff` header and the newline `http.Error` adds after the message.
            var headers = Self.plainTextHeaders
            headers.add(name: "X-Content-Type-Options", value: "nosniff")
            let message = Self.quoted(String(describing: error))
            return Response(status: .serviceUnavailable, headers: headers,
                body: Response.Body(string: "Database Connection Error: \"\(message)\"\n"))
        }
    }

    /// The content type the reference's writer reports for these bodies.
    private static var plainTextHeaders: HTTPHeaders {
        ["Content-Type": "text/plain; charset=utf-8"]
    }

    /// `strconv.Quote` as far as this port models it: `\` and `"` escaped by a backslash. Go's `%q` also
    /// escapes the runes it cannot print — `\a`, `\b`, `\f`, `\n`, `\r`, `\t`, `\v`, otherwise `\xNN`
    /// or `\uXXXX` — which this does not, so a message with such a rune is quoted differently; printable
    /// non-ASCII passes through unchanged on both sides. Recorded in `docs/parity.md`.
    private static func quoted(_ message: String) -> String {
        var escaped = ""
        for character in message {
            if character == "\\" || character == "\"" {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }
}
