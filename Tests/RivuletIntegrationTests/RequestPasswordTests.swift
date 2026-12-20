import SQLKit
import Synchronization
import Testing
import Vapor
@testable import RivuletApp
import RivuletCore

@Suite struct RequestPasswordTests {
    init() { TestLogging.bootstrapOnce() }

    @Test func aMatchingDummyHashStillFailsVerification() async {
        let passwords = RequestPasswordVerifier(threadPool: .singleton) { _, _ in true }
        let matched = await passwords.matches("pw", hash: nil)
        #expect(!matched)
    }

    @Test func restBasicDoesNotRunTheComparisonOnTheCallingTask() async throws {
        try await withMigratedStorage { _, storage in
            let offloaded = Mutex(false)
            let passwords = RequestPasswordVerifier(threadPool: .singleton) { _, _ in
                let offTask = withUnsafeCurrentTask { $0 == nil }
                    && MultiThreadedEventLoopGroup.currentEventLoop == nil
                offloaded.withLock { $0 = offTask }
                return true
            }
            let auth = RestV1Auth(storage: storage, passwords: passwords)
            let outcome = try await auth.authenticate(headers: RestV1Headers(lines:
                [("Authorization", "Basic Ym9iOnB3")]))
            #expect(outcome == .unauthorized(rule: .noUserRow))
            #expect(offloaded.withLock { $0 })
        }
    }

    @Test func aFailedCombinedAccountReadIsAServerError() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                try await sqlDatabase(connection).raw("ALTER TABLE users RENAME TO offline_users").run()
            }
            let response = try await app.client.get(URI(string: base + "/v1/me"),
                headers: ["Authorization": "Basic Ym9iOnB3"])
            #expect(response.status == .internalServerError)
        }
    }

    @Test func clientLoginComparesOnceOffTaskAndNeverAuthenticatesADummyMatch() async throws {
        try await withMigratedStorage { database, storage in
            let app = database.app
            let requests = GoogleReaderRequests(app, "http://localhost")
            _ = try await requests.seedIntegrationUser(storage, name: "alice", storedHash: "stored")
            let calls = Mutex<[String]>([])
            let passwords = RequestPasswordVerifier(threadPool: app.threadPool) { password, hash in
                let offTask = withUnsafeCurrentTask { $0 == nil }
                    && MultiThreadedEventLoopGroup.currentEventLoop == nil
                calls.withLock { $0.append(offTask && password == "pw" ? hash : "unexpected") }
                return true
            }
            func login(_ name: String) async throws -> HTTPStatus {
                let request = Request(application: app, method: .POST, url: "/accounts/ClientLogin",
                    headers: ["Content-Type": "application/x-www-form-urlencoded"],
                    collectedBody: ByteBuffer(string: "Email=\(name)&Passwd=pw"), on: app.eventLoopGroup.next())
                let response = try await GoogleReaderRoutes.clientLogin(request,
                    auth: GoogleReaderAuth(storage: storage), passwords: passwords)
                return response.status
            }
            let missing = try await login("bob")
            #expect(missing == .unauthorized)
            let found = try await login("alice")
            #expect(found == .ok)
            let empty = try await login("")
            #expect(empty == .unauthorized)
            #expect(calls.withLock { $0 } == [RequestPasswordVerifier.dummyHash, "stored"])
        }
    }
}
