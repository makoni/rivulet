import AsyncHTTPClient
import Foundation
import NIOCore
import NIOPosix
import Testing

@Suite(.timeLimit(.minutes(1))) struct StubFeedServerTests {
    @Test func concurrentUploadsKeepTheirBodiesInHeadOrder() async throws {
        try await FetchTestSupport.withServer(behaviors: [:]) { server in
            // Hold the first upload between chunks, then finish a second POST to the same path.
            let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .connect(host: "127.0.0.1", port: server.port).get()
            defer { channel.close(promise: nil) }
            let head = "POST /hook HTTP/1.1\r\nHost: localhost\r\nContent-Length: 5\r\n\r\n"
            try await channel.writeAndFlush(ByteBuffer(string: head + "fi"))
            try #require(await server.waitForArrival(for: "/hook"))
            var second = HTTPClientRequest(url: server.url("/hook").absoluteString)
            second.method = .POST
            second.body = .bytes(ByteBuffer(string: "second"))
            let response = try await HTTPClient.shared.execute(second, timeout: .seconds(10))
            #expect(response.status.code == 200)
            try await channel.writeAndFlush(ByteBuffer(string: "rst"))
            let bodies = await receivedBodies(from: server, path: "/hook", expecting: 2)
            #expect(bodies == ["first", "second"])
        }
    }

    @Test func cancellationBeforeRegistrationEndsTheWait() async throws {
        try await FetchTestSupport.withServer(behaviors: [:]) { server in
            // If cancellation is lost the waiter cannot time itself out. An actual arrival
            // then releases it with the wrong result, so the regression fails without hanging.
            let fallback = Task {
                try await Task.sleep(for: .seconds(5))
                let request = HTTPClientRequest(url: server.url("/missing").absoluteString)
                _ = try await HTTPClient.shared.execute(request, timeout: .seconds(5))
            }
            defer { fallback.cancel() }
            let waiter = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await server.waitForArrival(for: "/missing")
            }
            #expect(await waiter.value == false)
        }
    }
}
