import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

/// Checks the recorded calls against the app's routes and replays selected requests over HTTP.
/// The individual API suites exercise the authenticated response bodies and side effects.
@Suite struct ClientSequenceReplayTests {
    init() {
        TestLogging.bootstrapOnce()
    }

    private let name = "alice"
    private let password = "secret"
    private let storedHash = "$2a$10$hOrIpoEkDKAMFrOt2/k1yeyHBaZKOwK8zEg9JVchReOAtQZ5mEeFu"

    // The two values the token pin reads: the half the call name carries, and the word the set names
    // for the half read through the tolerance table.
    private let slashes = CharacterSet(charactersIn: "/")
    private let toleranceRead = "read here through the tolerance table"

    ///The order the record declares, read as data: the set that names the order as declared has to
    ///be the order the pins replay, and the set that names it as a call graph has to cover the same
    ///calls.
    @Test func theRecordedOrderIsTheOrderTheSetDeclares() throws {
        for set in try CallingSets.all() {
            if set.sequenceKind.hasPrefix("not read here") {
                #expect(set.sourceOrder.isEmpty && set.declaredOrder.isEmpty,
                    "\(set.client): the record names the order as not read here and still records one")
                continue
            }

            if set.sequenceKind.contains("declares") {
                #expect(set.sourceOrder == set.declaredOrder,
                    "\(set.client): the recorded order is not the order the source declares")
            } else {
                #expect(Set(set.sourceOrder) == Set(set.declaredOrder),
                    "\(set.client): the runtime order and the declared order do not cover the same calls")
            }

            #expect(Set(set.calls.map(\.key)) == Set(set.declaredOrder),
                "\(set.client): the calls the set records do not cover the order it declares")
        }
    }

    ///The login half, as the record names it: the one route on this path that carries no transport
    ///read, and the answer it carries is the value the later requests read as the token. A pair
    ///with no `=` is a name with an empty value, so the 401 here is the guard's answer rather than
    ///the read's, and the two 401 shapes say which piece ran: the login guard's own shape is the
    ///JSON one, and the wrapper's is the text one. It fails on a patch to the write that makes the
    ///three lines carry the stored value instead of the value the row derives, and on a patch to
    ///the route that makes the wrapper cover the login too.
    @Test func theLoginHalfCarriesNoWrapperAndCarriesTheValueTheLaterReadsCompare() async throws {
        try await withServedApp { storage, app, base in
            let requests = GoogleReaderRequests(app, base)
            try await requests.seed(storage, name: name, storedHash: storedHash)

            let login = try CallingSets.set("NetNewsWire").call("accounts/ClientLogin")
            #expect(login?.names == ["Email", "Passwd"], "the record names the fields the login reads")
            #expect(login?.auth == "none", "the record names the login half as carrying no token")

            // A pair with no `=` is a name with an empty value, which the guard answers before
            // any value is read: the shape is the guard's own, which is what this route gives
            // because the wrapper is not on it.
            let reported = try await requests.post("/accounts/ClientLogin", raw: "Email")
            #expect(reported.status == .unauthorized, "the guard ends the login before the read")
            #expect(requests.contentType(of: reported) == "application/json",
                "the login guard's own shape, not the shape the wrapper answers with")

            let token = GoogleReaderToken.derive(username: name, storedHash: storedHash)
            let body = try requests.body(of: try await requests.login(
                fields: ["Email": name, "Passwd": password]))
            #expect(body == "SID=\(token)\nLSID=\(token)\nAuth=\(token)\n",
                "the three lines carry the value the read compares, each with the same value")
        }
    }

    ///Which side the read takes the token from is the field the record names for each call, and the
    ///pin reads that field for every call every set records, on the half the call name carries. The
    ///read's own decision by method is `GoogleReaderAuthTests`' pin with its own probe, so this pin's
    ///probe is the record's field: the only input the pin can fail on, and the socket half shows the
    ///two fields agree. On the half read through the tolerance table the chain reads the credential as
    ///basic auth, which is the header side for every method, so a call there names the header whatever
    ///the method is.
    @Test func theTokenHalfIsTheHalfTheReadReadsForEachMethod() async throws {
        try await withServedApp { storage, app, base in
            let requests = GoogleReaderRequests(app, base)
            try await requests.seed(storage, name: name, storedHash: storedHash)
            let token = GoogleReaderToken.derive(username: name, storedHash: storedHash)

            for set in try CallingSets.all() {
                for call in set.calls where call.auth != "none" {
                    let half = set.halves.first {
                        call.key.range(of: $0.prefix.trimmingCharacters(in: slashes)) != nil
                    }
                    let expected = half?.callsRead == toleranceRead ? "header"
                        : (call.method == "GET" ? "header" : "form")
                    #expect(call.auth == expected,
                        "\(set.client)/\(call.key): the read for a \(call.method) call on the half the record names reads the \(call.auth) half")
                }
            }

            let readByHeader = try await requests.get("/reader/api/0/token", header: "GoogleLogin auth=\(token)")
            #expect(readByHeader.status == .ok, "the record names this call as the header half")

            // The same call answered with the other half: the read does not look at the header for
            // POST and does not look at the form for GET, so each answer is the read finding
            // nothing.
            let postReadByHeader = try await requests.post("/reader/api/0/edit-tag", raw: "",
                header: "GoogleLogin auth=\(token)")
            #expect(postReadByHeader.status == .unauthorized, "a POST reads the form half, not the header half")

            let postReadByForm = try await requests.post("/reader/api/0/edit-tag",
                form: ["T": token, "i": "1", "a": "user/-/state/com.google/starred"])
            #expect(postReadByForm.status == .ok, "the form half reaches the handler for a POST")
        }
    }

    ///The call the record names with no add and no remove pair is FeedFlow's folder delete, which
    ///sends the stream value and the token only, so the guard is what answers for it.
    @Test func theGuardAnswersForTheCallWithNoAddAndNoRemovePair() async throws {
        try await withServedApp { storage, app, base in
            let requests = GoogleReaderRequests(app, base)
            try await requests.seed(storage, name: name, storedHash: storedHash)
            let token = GoogleReaderToken.derive(username: name, storedHash: storedHash)

            let call = try CallingSets.set("FeedFlow").call("reader/api/0/edit-tag#disable-tag")
            #expect(call?.names == ["s", "T"], "the record names the pair the client sends, with no add or remove")

            let response = try await requests.post("/reader/api/0/edit-tag",
                form: ["T": token, "s": "user/-/label/notes"])
            #expect(response.status == .internalServerError, "the guard is what answers for this call")

            // The wording is the guard's own, and it is the answer the handler builds for it: the
            // read that reports a form it cannot parse answers 401 before the guard, so this is the
            // guard's answer rather than the read's.
            #expect(try requests.body(of: response) ==
                GoogleReaderResponse.errorDocument(
                    "googlreader: add or/and remove tags should be supplied").written(),
                "the guard's own wording")
        }
    }

    /// NetNewsWire prefixes both IDs. A hex letter distinguishes the short form from decimal.
    @Test func theTwoItemIDFormsOfTheSameClient() async throws {
        try await withServedApp { storage, app, base in
            let requests = GoogleReaderRequests(app, base)
            let user = try await requests.seedIntegrationUser(storage, name: name, storedHash: storedHash)
            try await storage.withConnection { connection in
                let category = try await seedCategory(connection, userID: user, title: "News")
                let feed = try await seedFeed(connection, userID: user, categoryID: category,
                    url: "https://example.org/feed")
                try await sqlDatabase(connection).raw("""
                    INSERT INTO entries (id, user_id, feed_id, hash, title, published_at, created_at, updated_at)
                    VALUES (1234, \(bind: user), \(bind: feed), 'story', 'Story', 100, 101, 102)
                    """).run()
            }
            let token = GoogleReaderToken.derive(username: name, storedHash: storedHash)
            let set = try CallingSets.set("NetNewsWire")

            #expect(set.call("reader/api/0/edit-tag")?.idForm == "padded",
                "the record names the state call as the padded form")
            #expect(set.call("reader/api/0/stream/items/contents")?.idForm == "unpadded",
                "the record names the contents call as the unpadded form")

            let prefix = try #require(set.call("reader/api/0/edit-tag")?.idPrefix)
            #expect(prefix == "tag:google.com,2005:reader/item/")
            #expect(set.call("reader/api/0/stream/items/contents")?.idPrefix == prefix)
            let padded = try await requests.post("/reader/api/0/edit-tag",
                form: ["T": token, "i": prefix + "00000000000004d2", "a": "user/-/state/com.google/starred"])
            #expect(padded.status == .ok)
            let unpadded = try await requests.post("/reader/api/0/stream/items/contents",
                form: ["T": token, "i": prefix + "4d2", "output": "json"])
            #expect(unpadded.status == .ok)
            let body = try requests.body(of: unpadded)
            #expect(body.contains(prefix + "00000000000004d2"))
            #expect(body.contains("state/com.google/starred"))

            // The bare 16-digit form is valid too. A bare short ID must be decimal.
            let bare = try await requests.post("/reader/api/0/edit-tag",
                form: ["T": token, "i": "00000000000004d2", "a": "user/-/state/com.google/starred"])
            #expect(bare.status == .ok)
            let invalid = try await requests.post("/reader/api/0/stream/items/contents",
                form: ["T": token, "i": "4d2", "output": "json"])
            #expect(invalid.status == .badRequest)
            #expect(try requests.body(of: invalid) == GoogleReaderResponse.errorDocument(
                "googlereader: failed to parse item ID 4d2: failed to parse decimal item ID 4d2: "
                    + "strconv.ParseInt: parsing \"4d2\": invalid syntax").written(),
                "the read reports the value it was given as the decimal read, not as the hex scan")
        }
    }

    ///The two page sizes the records name: the one above the clamp reaches the clamp, and the one
    ///at the clamp is the value the read answers. Only the first half can fail on a patch: at the
    ///clamp both readings answer the same number, so the second half is what the pin reads and not
    ///what it can show, which the suite header names.
    @Test func thePageSizeAboveTheClampAgainstTheValueAtTheClamp() throws {
        let above = try CallingSets.set("FeedFlow").call("reader/api/0/stream/items/ids")?.pageSize
        let at = try CallingSets.set("NetNewsWire").call("reader/api/0/stream/items/ids")?.pageSize
        #expect(above == "15000" && at == "1000", "the records name the two page sizes the pins read")

        #expect(EntryQuery(userID: 1, limit: Int(above ?? "0")).effectiveLimit == EntryQuery.maximumLimit,
            "the value above the clamp reaches the storage layer as the clamp")
        #expect(EntryQuery(userID: 1, limit: Int(at ?? "0")).effectiveLimit == 1000,
            "the value at the clamp is the value the read answered, not the clamp reading it as above itself")
    }

    ///The path no route registers is FeedFlow's item read: the subpath answer is what both sides
    ///give, and the record names the class that says so.
    @Test func theCatchAllAnswerForThePathNoRouteRegisters() async throws {
        try await withServedApp { storage, app, base in
            let requests = GoogleReaderRequests(app, base)
            try await requests.seed(storage, name: name, storedHash: storedHash)
            let token = GoogleReaderToken.derive(username: name, storedHash: storedHash)

            let call = try CallingSets.set("FeedFlow").call("reader/api/0/stream/contents")
            #expect(call != nil, "the record names the call the pin reads")

            let streams = ["", "/user/-/state/com.google/reading-list", "/user/-/state/com.google/starred"]
            for suffix in streams {
                let answer = try await requests.get("/reader/api/0/stream/contents" + suffix + "?output=json",
                    header: "GoogleLogin auth=\(token)")
                #expect(answer.status == .ok)
                #expect(try requests.body(of: answer) == "[]")
            }
            #expect(try requests.body(of: try await requests.get("/reader/api/0/tag/list?output=json",
                header: "GoogleLogin auth=\(token)")) != "[]",
                "a path the port registers answers its own handler, not the catch-all")
        }
    }

    ///The name the switch has no case for is the one NewsFlash calls, and the name is read from the
    ///record's own key: the answer is the base document, which is what the record names as the
    ///branch.
    @Test func theDispatchNameTheSwitchHasNoCaseFor() async throws {
        try await withServedApp { storage, app, base in
            let requests = FeverRequests(app, base)
            let (_, token) = try await requests.seed(storage, name: "feveruser", password: "secret")
            let set = try CallingSets.set("NewsFlash")
            let noCase = try #require(set.call("fever/links")?.key.split(separator: "/").last)
            let hasCase = try #require(set.call("fever/groups")?.key.split(separator: "/").last)

            #expect(set.call("fever/links")?.dispatch == "default",
                "the record names the branch the switch has no case for")
            #expect(set.call("fever/groups")?.dispatch == "case",
                "the record names the branch the switch has a case for")

            let shape = FeverShape.baseDocument(authenticated: 1, lastRefreshed: 0).written()
            #expect(requests.document(of: try await requests.get("\(noCase)&api_key=\(token)")) ==
                shape, "the default branch answers the base document for a name with no case")
            #expect(requests.document(of: try await requests.get("\(hasCase)&api_key=\(token)")) !=
                shape, "a name the switch has a case for answers its own document")
        }
    }

    private func registeredRoutes(_ app: Application) -> Set<String> {
        Set(app.routes.all.map { route in
            route.method.rawValue + " /" + route.path.map { component in
                if case .parameter(let name) = component { return "{\(name)}" }
                return component.description
            }.joined(separator: "/")
        })
    }

    /// Each row in the architecture guide starts with a method and path, including
    /// the same parameter names used by the client inventories.
    @Test func documentedRESTEndpointsMatchRegisteredRoutes() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let guide = try String(contentsOf: root.appendingPathComponent("docs/architecture.md"), encoding: .utf8)
        let endpoints = guide.split(separator: "\n").compactMap { line -> String? in
            guard line.hasPrefix("| `"), let cell = line.split(separator: "`").dropFirst().first,
                cell.contains(" /v1/") else { return nil }
            return String(cell)
        }
        try #require(!endpoints.isEmpty)
        try await withServedApp { _, app, _ in
            let registered = registeredRoutes(app).filter { $0.contains(" /v1/") }
            #expect(endpoints.sorted() == registered.sorted())
        }
    }

    /// Match the method as well as the path. The Google Reader catch-all also answers 200.
    @Test func recordedRequestsMatchRegisteredRoutes() async throws {
        try await withServedApp { _, app, base in
            let routes = registeredRoutes(app)
            for set in try CallingSets.all() {
                for call in set.calls {
                    let path = call.path ?? call.key
                    let key: String
                    if path.hasPrefix("fever/") {
                        key = call.method + " /fever"
                    } else if path.contains(" /v1/") {
                        #expect(path.hasPrefix(call.method + " "))
                        key = path
                    } else {
                        key = call.method + " /" + path
                    }
                    let missing = key == "GET /v1/categories/{categoryID}"
                        || key == "GET /reader/api/0/stream/contents"
                    #expect(routes.contains(key) == !missing, "\(set.client) \(call.key)")
                }
            }
            let capy = try CallingSets.set("Capy Reader")
            let half = try #require(capy.halves.first { $0.callsRead != "read here" })
            #expect(capy.halves.count == 2 && half.prefix == "/v1")
            let registered = try await app.client.get(URI(string: base + half.prefix + "/me"))
            #expect(registered.status == .unauthorized)
            let noPattern = try await app.client.get(URI(string: base + half.prefix + "/version"))
            #expect(noPattern.status == .notFound)
        }
    }
}
