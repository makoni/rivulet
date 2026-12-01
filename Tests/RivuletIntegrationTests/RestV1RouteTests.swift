import FluentKit
import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

///The route this stage registers, read over a real socket: what the port answers for the call Capy
///Reader's `minifluxclient` declares, `GET /v1/me`. What each pin can fail on, with the
///patch its probe names: - the path the pattern registers — a patch that renamed the path the
///registration line writes. This is the patch that reaches every pin here except the one for the
///method, because that pin reads an answer the router gives either way, and it reaches the pin for
///this prefix in `ClientSequenceReplayTests`, so it fires on 11 assertions; - the row the read
///hands the handler — a patch that read the first row of the table instead of the row the id names,
///which fires on both of this pin's assertions; - the status the guard answers — a patch that
///answered another status for the guard rule, which reaches the pin for this prefix and the pure
///status pin in `RestV1ResponseTests`; - the name written for every request and the name written
///for no request — two patches, one for each half of the rule, each firing on its own assertion
///here and on the pure pin that reads the same rule; - the three CORS names — one patch per name,
///each firing on its own assertion here and on the pure CORS pin, and the fourth assertion, the
///name the reference writes only on its OPTIONS branch, is shown by a patch that wrote it here; -
///the content type — a patch that wrote the framework's charset; - the key order the struct
///declares — a patch that swapped two of them, which fires on its own assertion here and reaches
///the row pin and the pure shape pin; - the method the pattern registers — a patch that
///registered the same path for another method, which fires on this pin alone; - the key set the
///account document writes as the reference model, read through the decoder Capy Reader's
///`minifluxclient` uses, which a patch that dropped one of those keys fires on. What these pins
///cannot show: the single-row limit of the key read; the constant-time form of the password
///compare; the wording of a storage failure this suite cannot trigger; the value of the login time,
///which the pins here read only as the request's own time — the byte pins read the document on each
///side of that key, and the format rule is the pure shape pin's; the 404 the handler answers
///for a row its own read does not find, because the read that reaches the handler has already found
///the row; the `Vary` name the reference writes only above its compression threshold; the order the
///two keys of the router's answer are written in, which was not fixed across runs; and the
///reference's 405 for a method the pattern does not register, which this port answers with the
///router's 404, recorded as a divergence in `docs/parity.md`. The value of the realm is shown here,
///which is the half the pure suite of PR #87 named as not pinnable because it read the rule that
///decides whether the name is written rather than the value it carries: the patch that changed the
///value fires on this suite alone. The wording the guard answer carries is read here on the body,
///but no probe in this round crafts it: the patch for the wording is the one
///`RestV1ResponseTests` names, and it fires there on that suite's own wording assertions, so the
///assertion here is falsifiable through the same rule rather than shown to fail by a patch run
///against this suite.
@Suite struct RestV1RouteTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private let storedHash = "$2a$10$hOrIpoEkDKAMFrOt2/k1yeyHBaZKOwK8zEg9JVchReOAtQZ5mEeFu"

    @Test func theRouteAnswersTheReadForThePathTheReferenceRegisters() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await insertUser(connection, username: "alice",
                    passwordHash: storedHash)
                try await insertKey(connection, userID: alice, token: "key-for-alice")
            }

            let response = try await get(app, base, "/v1/me", token: "key-for-alice")
            #expect(response.status == .ok, "the registered path answers the read, not the router")
        }
    }

    @Test func theRowTheReadHandsTheHandler() async throws {
        try await withServedApp { storage, app, base in
            let rows = try await storage.withConnection { connection in
                let first = try await insertUser(connection, username: "alice",
                    passwordHash: storedHash)
                let second = try await insertUser(connection, username: "bob",
                    passwordHash: storedHash)
                try await insertKey(connection, userID: second, token: "key-for-bob")
                return (first, second)
            }

            let response = try await get(app, base, "/v1/me", token: "key-for-bob")
            let document = try fixedParts(of: try body(of: response)).before
            #expect(document.hasPrefix("{\"id\":\(rows.1),\"username\":\"bob\",\"is_admin\":false"),
                "the document names the row the read found")
            #expect(!document.hasPrefix("{\"id\":\(rows.0),\"username\":\"alice\""),
                "and not the first row, which is what a patch that read the first row answers")
        }
    }

    @Test func theStatusTheGuardAnswersOverTheSocket() async throws {
        try await withServedApp { _, app, base in
            let response = try await get(app, base, "/v1/me")
            #expect(response.status == .unauthorized, "the guard answers 401 over the socket")
            #expect(try body(of: response) == "{\"error_message\":\"access unauthorized\"}",
                "the reference's wording for a guard")
        }
    }

    @Test func theWwwAuthenticateNameOnTheSocketAnswer() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await insertUser(connection, username: "alice",
                    passwordHash: storedHash)
                try await insertKey(connection, userID: alice, token: "key-for-alice")
            }

            let guarded = try await get(app, base, "/v1/me")
            #expect(guarded.headers.first(name: "WWW-Authenticate") == "Basic realm=\"Restricted\"",
                "the name is on the answer for a request whose token value was empty")

            let keyed = try await get(app, base, "/v1/me", token: "key-for-alice")
            #expect(keyed.headers.first(name: "WWW-Authenticate") == nil,
                "the key half answered this request, so the name is not on its answer")
        }
    }

    @Test func theThreeCorsNamesOnTheSocketAnswer() async throws {
        try await withServedApp { _, app, base in
            let response = try await get(app, base, "/v1/me")
            #expect(response.headers.first(name: "Access-Control-Allow-Origin") == "*",
                "the first name, read on its own")
            #expect(response.headers.first(name: "Access-Control-Allow-Methods") ==
                "GET, POST, PUT, DELETE, OPTIONS", "the second name, read on its own")
            #expect(response.headers.first(name: "Access-Control-Allow-Headers") ==
                "X-Auth-Token, Authorization, Content-Type, Accept", "the third name, read alone")
            #expect(response.headers.first(name: "Access-Control-Max-Age") == nil,
                "the reference writes that name only on its OPTIONS branch")
        }
    }

    @Test func theContentTypeOnTheSocketAnswer() async throws {
        try await withServedApp { _, app, base in
            let response = try await get(app, base, "/v1/me")
            #expect(response.headers.first(name: "Content-Type") == "application/json",
                "the value the reference's builder writes with no charset")
        }
    }

    @Test func theDocumentReadAsBytesOverTheSocket() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await insertUser(connection, username: "alice",
                    passwordHash: storedHash)
                try await insertKey(connection, userID: alice, token: "key-for-alice")
            }

            let response = try await get(app, base, "/v1/me", token: "key-for-alice")
            let parts = try fixedParts(of: try body(of: response))
            #expect(parts.before == "{\"id\":1,\"username\":\"alice\",\"is_admin\":false,"
                + "\"theme\":\"light_serif\",\"language\":\"en_US\",\"timezone\":\"UTC\","
                + "\"entry_sorting_direction\":\"asc\",\"entry_sorting_order\":\"published_at\","
                + "\"stylesheet\":\"\",\"custom_js\":\"\",\"external_font_hosts\":\"\","
                + "\"google_id\":\"\",\"openid_connect_id\":\"\",\"entries_per_page\":100,"
                + "\"keyboard_shortcuts\":true,\"show_reading_time\":true,\"entry_swipe\":true,"
                + "\"gesture_nav\":\"tap\",",
                "the keys before the login time, in the order the struct declares them")
            #expect(parts.after == ",\"display_mode\":\"standalone\",\"default_reading_speed\":265,"
                + "\"cjk_reading_speed\":500,\"default_home_page\":\"unread\","
                + "\"categories_sorting_order\":\"unread_count\",\"mark_read_on_view\":true,"
                + "\"mark_read_on_media_player_completion\":false,\"media_playback_rate\":1,"
                + "\"block_filter_entry_rules\":\"\",\"keep_filter_entry_rules\":\"\","
                + "\"always_open_external_links\":false,\"open_external_links_in_new_tab\":true}",
                "the keys after it, in the same order")
            #expect(parts.loginTime.hasSuffix("Z"),
                "the login time is the request's own time, written in UTC, as the shape pin writes it")
        }
    }

    @Test func theMethodThePatternRegisters() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await insertUser(connection, username: "alice",
                    passwordHash: storedHash)
                try await insertKey(connection, userID: alice, token: "key-for-alice")
            }

            let response = try await app.client.post(URI(string: base + "/v1/me")) { request in
                request.headers.add(name: "X-Auth-Token", value: "key-for-alice")
            }
            #expect(response.status == .notFound,
                "the pattern registers the method it names, so another method reaches the router")
        }
    }

    @Test func theAccountDocumentDecodesAsCapyReadersUserModel() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await insertUser(connection, username: "alice",
                    passwordHash: storedHash)
                try await insertKey(connection, userID: alice, token: "key-for-alice")
            }

            let response = try await get(app, base, "/v1/me", token: "key-for-alice")
            let body = try #require(response.body)
            let document = try #require(
                JSONSerialization.jsonObject(with: Data(body.readableBytesView)) as? [String: Any])

            // The key list is Capy Reader 2026.11.1217's minifluxclient `User` model, every field of
            // which is non-null: a key the answer does not carry makes the model fail to decode, which
            // is where Capy's Miniflux login failed. The types are the ones that model declares.
            // `JSONSerialization` gives NSNumber for both the booleans and the numbers on Linux, so
            // the booleans are read through the Bool cast and the numbers through the NSNumber check.
            let stringKeys = ["username", "theme", "language", "timezone", "entry_sorting_direction",
                "stylesheet", "google_id", "openid_connect_id", "last_login_at"]
            let boolKeys = ["is_admin", "keyboard_shortcuts", "show_reading_time", "entry_swipe"]
            let numberKeys = ["id", "entries_per_page"]

            for key in stringKeys {
                #expect(document[key] is String, "Capy declares \(key) as a non-null String")
            }
            for key in boolKeys {
                #expect((document[key] as? Bool) != nil, "Capy declares \(key) as a non-null Boolean")
            }
            for key in numberKeys {
                #expect(document[key] is NSNumber, "Capy declares \(key) as a non-null number")
            }
        }
    }

    // MARK: - Requests and rows

    private func insertUser(_ connection: any Database, username: String,
        passwordHash: String) async throws -> Int {
        let row = try await sqlDatabase(connection).raw("""
            INSERT INTO users (username, password_hash, is_admin, created_at, updated_at)
            VALUES (\(bind: username), \(bind: passwordHash), \(bind: 0),
                \(bind: 1_000_000_000), \(bind: 1_000_000_000))
            RETURNING id
            """).first()
        return try #require(row).decode(column: "id", as: Int.self)
    }

    private func get(_ app: Application, _ base: String, _ path: String,
        token: String? = nil) async throws -> ClientResponse {
        try await app.client.get(URI(string: base + path)) { request in
            if let token {
                request.headers.add(name: "X-Auth-Token", value: token)
            }
        }
    }

    private func body(of response: ClientResponse) throws -> String {
        let body = try #require(response.body)
        return String(decoding: body.readableBytesView, as: UTF8.self)
    }

    /// The account document as bytes, cut at the login time: that key carries the time of the request,
    /// so the byte pins here read the keys on each side of it and the value itself is read as the
    /// string Capy decodes.
    private func fixedParts(of body: String) throws
        -> (before: String, loginTime: String, after: String) {
        let marker = "\"last_login_at\":\""
        let cut = try #require(body.range(of: marker))
        let rest = body[cut.upperBound...]
        let closing = try #require(rest.range(of: "\""))
        return (String(body[body.startIndex..<cut.lowerBound]),
            String(rest[rest.startIndex..<closing.lowerBound]),
            String(rest[closing.upperBound...]))
    }
}
