import Foundation
import Vapor
import Testing
@testable import RivuletApp
import RivuletCore

/// The health probes over a real socket: which paths answer, which methods they answer for, and the
/// shape of the readiness answer when the database ping fails.
///
/// What these pins can fail on, each checked by patching the rule and reverting: that both liveness
/// paths answer for the six methods other than HEAD the pin sends (`CONNECT` and `TRACE`, the other two
/// of the registered set, are not sent, so a patch that dropped only those two is not read here); that
/// the three readiness
/// paths answer through the storage ping the factory wires — the pins on a healthy database cannot show
/// that the ping is the storage's own, so the pin on the unreachable database is the one a patch that
/// passes a no-op ping to the factory fails on, and the healthy pins claim no single-firing for that
/// rule; that `GET /healthcheck` is the readiness probe while the other methods there get whatever the
/// router answers for an unregistered method; and on the failing-ping pins: the status, the two headers,
/// the quoted message, the trailing newline, and liveness answering while the readiness paths do not.
/// The probes for the status, the headers, the newline and the readiness-without-a-ping rule fire the
/// failing-ping pin and the unreachable-database pin together, because both read the same answer. The
/// quoting is the whole `strconv.Quote` rule: the pin whose message carries a newline and a tab reads
/// the escape sequences, which a quote that escaped only `\` and `"` fails.
///
/// What these pins cannot fail on: the message text a real SQLite failure reports, which is the driver's
/// wording and no test can name — the failing-pin uses a named description so it reads the quoting rule,
/// and the pin on the unreachable database reads only the shape around the message. HEAD is answered
/// through Vapor's GET fallback whether or not HEAD is registered, so the HEAD reads pin the answer a
/// client gets, not the registration: a patch that dropped HEAD from the method set stays green. The
/// answer for another method is the router's, so the pin for `POST /healthcheck` asserts only that the
/// answer is not the probe's 200.
@Suite struct HealthRoutesTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    @Test func bootedApplicationServesHealthzOverARealSocket() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let config = try Config.load(environment: ["DATABASE_URL": directory.path("rivulet.db")])
        let rivulet = try await ApplicationFactory.make(config: config)

        do {
            // The factory wires the configured LISTEN_ADDR into the server.
            #expect(rivulet.application.http.server.configuration.hostname == config.listenAddress.host)
            #expect(rivulet.application.http.server.configuration.port == config.listenAddress.port)

            try await rivulet.storage.prepare()
            try await rivulet.application.asyncBoot()

            // Deterministic sockets: bind port 0 and use the port the kernel assigns
            // (the configured port above is never really bound by this test).
            try await rivulet.application.server.start(address: .hostname("127.0.0.1", port: 0))
            let address = try #require(rivulet.application.http.server.shared.localAddress)
            #expect(address.hostname == "127.0.0.1")
            let port = try #require(address.port)
            #expect(port != 0, "the kernel must have assigned a port")

            let response = try await rivulet.application.client.get(
                URI(string: "http://127.0.0.1:\(port)/healthz")
            )
            #expect(response.status == .ok)
            let body = try Self.bodyString(of: response)
            #expect(body == "OK")

            // Miniflux registers the probe without a method, so every method answers.
            let post = try await rivulet.application.client.post(
                URI(string: "http://127.0.0.1:\(port)/healthz")
            )
            #expect(post.status == .ok)
            let postBody = try Self.bodyString(of: post)
            #expect(postBody == "OK")

            await rivulet.application.server.shutdown()
        } catch {
            // Only Vapor's `ServeCommand` stops the server for us; a failure after
            // `server.start` must stop it explicitly, or the app shutdown trips
            // `HTTPServer`'s deinit assertion instead of reporting the real failure.
            await rivulet.application.server.shutdown()
            try? await rivulet.shutdown()
            throw error
        }
        try await rivulet.shutdown()
    }

    @Test func healthzIsALivenessProbeThatDoesNotTouchTheDatabase() async throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        // The parent directory of the database file does not exist, so any database access
        // would fail: /healthz must still answer (upstream parity — it is a liveness probe).
        let config = try Config.load(environment: ["DATABASE_URL": directory.path("missing/rivulet.db")])
        let rivulet = try await ApplicationFactory.make(config: config)

        do {
            // Pin the premise: the database really is unreachable.
            do {
                try await rivulet.storage.prepare()
                Issue.record("the database must be unreachable for this test's premise")
            } catch {}

            try await rivulet.application.asyncBoot()
            try await rivulet.application.server.start(address: .hostname("127.0.0.1", port: 0))
            let address = try #require(rivulet.application.http.server.shared.localAddress)
            let port = try #require(address.port)

            let response = try await rivulet.application.client.get(
                URI(string: "http://127.0.0.1:\(port)/healthz")
            )
            #expect(response.status == .ok)
            let body = try Self.bodyString(of: response)
            #expect(body == "OK")

            await rivulet.application.server.shutdown()
        } catch {
            // See the comment in the test above: stop a started server before the app.
            await rivulet.application.server.shutdown()
            try? await rivulet.shutdown()
            throw error
        }
        try await rivulet.shutdown()
    }

    @Test func livenessAnswersForEveryMethodTheReferencePatternMatches() async throws {
        try await withServedApp { _, application, base in
            // The liveness paths answer without reading the storage, for each standard method the
            // pin sends; a HEAD answer carries no body, so only its status is read.
            let methods: [HTTPMethod] = [.GET, .HEAD, .POST, .PUT, .PATCH, .DELETE, .OPTIONS]
            for path in ["healthz", "liveness"] {
                for method in methods {
                    let response = try await Self.request(on: application, base: base, path, method: method)
                    #expect(response.status == .ok, "\(method) \(path) must answer 200")
                    if method != .HEAD {
                        #expect(try Self.bodyString(of: response) == "OK")
                    }
                }
            }
        }
    }

    @Test func readinessProbesAnswerOKOnTheFactoryWiredDatabase() async throws {
        try await withServedApp { _, application, base in
            for path in ["readiness", "readyz", "healthcheck"] {
                let response = try await Self.request(on: application, base: base, path)
                #expect(response.status == .ok, "\(path) must answer 200 when the ping succeeds")
                #expect(try Self.bodyString(of: response) == "OK")
            }

            // The readiness paths take the method-less pattern too, unlike GET-only `/healthcheck`.
            let post = try await Self.request(on: application, base: base, "readiness", method: .POST)
            #expect(post.status == .ok)
            #expect(try Self.bodyString(of: post) == "OK")
        }
    }

    @Test func headOnHealthcheckAnswersTheProbeAsGoesGetPatternDoes() async throws {
        try await withServedApp { _, application, base in
            // Go's `GET /healthcheck` pattern matches HEAD too; here Vapor answers HEAD through the GET
            // route. The pin reads the answer a client gets: it goes red if the GET route goes, and a
            // HEAD route that answered something else would fail it too.
            let response = try await Self.request(on: application, base: base, "healthcheck", method: .HEAD)
            #expect(response.status == .ok, "HEAD /healthcheck must answer the probe, got \(response.status)")
        }
    }

    @Test func postToHealthcheckIsNotTheReadinessProbe() async throws {
        try await withServedApp { _, application, base in
            let response = try await Self.request(on: application, base: base, "healthcheck", method: .POST)
            // `GET /healthcheck` is the only method the reference registers on that path, so the answer
            // here is whatever the router gives an unregistered method — Vapor answers 404 — and the pin
            // reads that it is not the readiness probe's 200.
            #expect(response.status != .ok, "POST /healthcheck must not answer the probe, got \(response.status)")
        }
    }

    @Test func readinessAnswersThroughTheStorageAndNotThroughAStub() async throws {
        // The application is built by the factory but its storage is never prepared: the file's parent
        // directory does not exist, so the ping the factory passes fails on its own. A readiness path
        // that skipped the ping, or a factory that passed a no-op, would answer 200 here.
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let config = try Config.load(environment: ["DATABASE_URL": directory.path("missing/rivulet.db")])
        let rivulet = try await ApplicationFactory.make(config: config)

        do {
            try await rivulet.application.asyncBoot()
            try await rivulet.application.server.start(address: .hostname("127.0.0.1", port: 0))
            let address = try #require(rivulet.application.http.server.shared.localAddress)
            let port = try #require(address.port)

            for path in ["readiness", "readyz", "healthcheck"] {
                let response = try await Self.request(on: rivulet.application, base: "http://127.0.0.1:\(port)", path)
                #expect(response.status == .serviceUnavailable, "\(path) must answer 503 on a failed ping")
                let body = try Self.bodyString(of: response)
                #expect(body.hasPrefix("Database Connection Error: \""))
                #expect(body.hasSuffix("\"\n"))
                #expect(response.headers.first(name: "Content-Type") == "text/plain; charset=utf-8")
                #expect(response.headers.first(name: "X-Content-Type-Options") == "nosniff")
            }

            await rivulet.application.server.shutdown()
        } catch {
            // Stop a started server before the app, as the tests above do.
            await rivulet.application.server.shutdown()
            try? await rivulet.shutdown()
            throw error
        }
        try await rivulet.shutdown()
    }

    /// The pin that reads the whole `%q` rule, not just the two escapes this port first modelled:
    /// the error description carries a newline and a tab, so the body must carry them escaped as the
    /// literal two-character sequences `\n` and `\t`, which a quote that escaped only `\` and `"`
    /// would write as the raw control characters.
    @Test func failingPingQuotesTheRunesGoCannotPrint() async throws {
        let application = try await Application.make(.testing)
        HealthRoutes.register(on: application, ping: { throw PingFailure(description: "line one\nline two\ttab") })

        do {
            try await application.asyncBoot()
            try await application.server.start(address: .hostname("127.0.0.1", port: 0))
            let port = try #require(application.http.server.shared.localAddress?.port)

            let response = try await Self.request(on: application, base: "http://127.0.0.1:\(port)", "readiness")
            #expect(response.status == .serviceUnavailable)
            // `strconv.Quote` keeps the surrounding quotes and writes the two runes as their escape
            // sequences, so the body carries the backslash-letter pairs rather than the runes.
            let body = try Self.bodyString(of: response)
            #expect(body == "Database Connection Error: \"line one\\nline two\\ttab\"\n")

            await application.server.shutdown()
        } catch {
            await application.server.shutdown()
            try? await application.asyncShutdown()
            throw error
        }
        try await application.asyncShutdown()
    }

    @Test func failingPingAnswersTheReferenceErrorShape() async throws {
        let application = try await Application.make(.testing)
        HealthRoutes.register(on: application, ping: { throw PingFailure(description: "disk \"gone\"") })

        do {
            try await application.asyncBoot()
            try await application.server.start(address: .hostname("127.0.0.1", port: 0))
            let address = try #require(application.http.server.shared.localAddress)
            let port = try #require(address.port)
            let base = "http://127.0.0.1:\(port)"

            for path in ["readiness", "readyz", "healthcheck"] {
                let response = try await Self.request(on: application, base: base, path)
                #expect(response.status == .serviceUnavailable, "\(path) must answer 503")
                #expect(response.headers.first(name: "Content-Type") == "text/plain; charset=utf-8")
                #expect(response.headers.first(name: "X-Content-Type-Options") == "nosniff")
                // `http.Error` writes the message with its newline, and `%q` is `GoQuote`, so the
                // quoting is the reference's whole rule. This pin reads the two escapes it has in
                // common with the port's earlier partial one; the pin above reads the rest.
                let body = try Self.bodyString(of: response)
                #expect(body == "Database Connection Error: \"disk \\\"gone\\\"\"\n")
            }

            // Liveness answers without pinging, on the same application.
            let liveness = try await Self.request(on: application, base: base, "liveness")
            #expect(liveness.status == .ok)
            #expect(try Self.bodyString(of: liveness) == "OK")

            await application.server.shutdown()
        } catch {
            // Stop a started server before the app, as the tests above do.
            await application.server.shutdown()
            try? await application.asyncShutdown()
            throw error
        }
        try await application.asyncShutdown()
    }

    // MARK: - Helpers

    /// Requests `path` with `method` over the socket `application` answers on.
    private static func request(on application: Application, base: String, _ path: String,
        method: HTTPMethod = .GET) async throws -> ClientResponse {
        try await application.client.send(method, to: URI(string: "\(base)/\(path)"))
    }

    /// The response body decoded as UTF-8 (the only content our probes produce).
    private static func bodyString(of response: ClientResponse) throws -> String {
        let body = try #require(response.body)
        return String(decoding: body.readableBytesView, as: UTF8.self)
    }
}

/// An error whose description is the message the readiness answer quotes.
private struct PingFailure: Error, CustomStringConvertible, Sendable {
    let description: String
}
