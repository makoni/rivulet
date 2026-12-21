import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix

/// In-process HTTP server for the fetch integration tests.
///
/// Every test starts its own server bound to port 0 and reads the port the kernel assigned, so no
/// test depends on a fixed port. What a path answers is declared by the test, and the server keeps
/// no state beyond that table, the requests it received and the waiters a test registered on a
/// path, which keeps behavior deterministic. The table can be filled after the server starts, which
/// is what lets a document name the port the server was given; a test that declares its behaviors
/// at `start` answers as it did before. The proxy tests use `StubProxy`, not this server.
final class StubFeedServer: Sendable {
    /// What one path answers. Plain types keep the tests free of NIO imports.
    struct Behavior {
        var status: Int = 200
        var headers: [String: String] = [:]
        var body: Data = Data()
        /// Serve the body as a gzip stream and say so.
        var gzip = false
        /// Wait this long before answering.
        var delay: Duration = .zero
        /// Send the head at once, then wait this long before the body. A test that passes on a
        /// timeout can use this to show the deadline covers body reading, not only the response
        /// head.
        var bodyDelay: Duration = .zero
        /// Wait until the test finishes this stream before sending the body.
        var bodyGate: AsyncStream<Void>?
        /// Close the connection without answering at all.
        var cutConnection = false
        /// Close with TCP RST before replying.
        var resetConnection = false
        /// Close after writing fewer bytes than the advertised Content-Length.
        var truncateBody = false
        /// Answer without `Content-Length`, which makes the transfer chunked.
        var chunked = false
        /// Response headers written as ordered pairs, so one name can appear twice: `headers` is a
        /// dictionary, so it cannot hold two values for the same name, and the order the wire
        /// carries is what the tests that read a repeated name depend on.
        var headerPairs: [(String, String)] = []
    }

    /// A request the server received.
    struct Received {
        /// The peer port distinguishes successive connections to the same stub.
        let peerPort: Int?
        /// The stub delays its response only after receiving the request.
        let arrivedAt = ContinuousClock.now
        /// Request target as it arrived, which for these tests is the path the behavior table is
        /// keyed by.
        let target: String
        /// The method as it arrived, which the fetcher's method tests read.
        let method: String
        /// The request body as it arrived, recorded from the body parts, which the fetcher's body
        /// tests read. It stays empty for a request that sent none. It is filled in after the entry
        /// is recorded, so it is a `var` rather than a `let`.
        var body: Data
        let headers: [String: String]
    }

    private let group: MultiThreadedEventLoopGroup
    private let channel: Channel
    private let behaviors: NIOLockedValueBox<[String: Behavior]>
    private let received: NIOLockedValueBox<[String: [Received]]>
    private let arrivals: Arrivals

    /// The port the kernel assigned.
    let port: Int

    private init(
        group: MultiThreadedEventLoopGroup,
        channel: Channel,
        behaviors: NIOLockedValueBox<[String: Behavior]>,
        received: NIOLockedValueBox<[String: [Received]]>,
        arrivals: Arrivals
    ) {
        self.group = group
        self.channel = channel
        self.behaviors = behaviors
        self.received = received
        self.arrivals = arrivals
        self.port = channel.localAddress?.port ?? 0
    }

    /// Starts a server that answers each path with its behavior.
    static func start(behaviors: [String: Behavior]) async throws -> StubFeedServer {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let behaviors = NIOLockedValueBox<[String: Behavior]>(behaviors)
        let received = NIOLockedValueBox<[String: [Received]]>([:])
        let arrivals = Arrivals()
        let address = try SocketAddress(ipAddress: "127.0.0.1", port: 0)

        let channel = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                channel.pipeline.configureHTTPServerPipeline().flatMap {
                    channel.pipeline.addHandler(
                        StubHandler(behaviors: behaviors, received: received, arrivals: arrivals)
                    )
                }
            }
            .bind(to: address)
            .get()

        return StubFeedServer(group: group, channel: channel, behaviors: behaviors,
            received: received, arrivals: arrivals)
    }

    /// Answers `path` with `behavior` from now on. The test that needs it is the one whose document
    /// names the port the server was given, which cannot be written before the server starts.
    func setBehavior(_ path: String, _ behavior: Behavior) {
        behaviors.withLockedValue { $0[path] = behavior }
    }

    /// URL of `path` on this server.
    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path.hasPrefix("/") ? path : "/\(path)")")!
    }

    /// Requests received for `path`, in arrival order.
    func received(for path: String) -> [Received] {
        received.withLockedValue { $0[path] ?? [] }
    }

    /// Waits until a request for `path` has arrived.
    ///
    /// The check and the wait are one step under the lock, so a request that arrives in between is
    /// not missed. A test that has to act while a request is in flight waits here instead of
    /// sleeping.
    func waitForRequest(for path: String) async {
        await arrivals.wait(for: path)
    }

    /// Waits for one arrival and answers whether it came, answering this wait's cancellation as the
    /// cancellation it was given. A test that waits for an arrival it is sure to get has nothing to
    /// answer at its limit; a pin whose rule may be answered no arrival — the process pin that
    /// reads the loop's read as a request the child makes — needs its `timeLimit` to be a failure
    /// rather than a hang, which is the harness rule that an unbounded wait carries a limit and
    /// that the limit counts only when the wait can answer at it.
    func waitForArrival(for path: String) async -> Bool {
        await arrivals.waitForArrival(for: path)
    }

    /// Stops the server.
    func stop() async throws {
        try await channel.close()
        try await group.shutdownGracefully()
    }

    /// Arrivals per path, with a way to wait for one without polling. The handler records a path as
    /// soon as the request head is read, which is after the fetcher took its client from the cache,
    /// so a test that waits here knows the client was in use when the head arrived. That holds only
    /// while the answer is still pending — a quick response releases the client before the test can
    /// act — which is why the cache test holds the body back.
    private final class Arrivals: Sendable {
        private struct State {
            var paths: [String: Int] = [:]
            var waiters: [String: [Waiter]] = [:]
        }

        private let state = NIOLockedValueBox(State())

        func record(_ path: String) {
            let waiters: [Waiter] = state.withLockedValue { state in
                state.paths[path, default: 0] += 1
                return state.waiters.removeValue(forKey: path) ?? []
            }
            for waiter in waiters {
                guard let continuation = waiter.continuation else { continue }
                waiter.continuation = nil
                continuation.resume(returning: true)
            }
        }

        func wait(for path: String) async {
            _ = await waitForArrival(for: path)
        }

        /// One arrival read, answered by an arrival or by this wait's own cancellation.
        ///
        /// The waiter is kept so the cancellation is known to belong to the wait it was given: a
        /// wait that was already answered has nothing left to answer, which is the same rule the
        /// signal seam keeps.
        func waitForArrival(for path: String) async -> Bool {
            let waiter = Waiter()

            return await withTaskCancellationHandler {
                let arrived = await withCheckedContinuation { (continuation:
                    CheckedContinuation<Bool, Never>) in
                    let counted = state.withLockedValue { state -> Bool in
                        if state.paths[path] ?? 0 > 0 {
                            return true
                        }
                        waiter.continuation = continuation
                        state.waiters[path, default: []].append(waiter)
                        return false
                    }
                    if counted {
                        continuation.resume(returning: true)
                    }
                }
                return arrived
            } onCancel: {
                let cancelled = state.withLockedValue { state -> CheckedContinuation<Bool, Never>? in
                    guard let continuation = waiter.continuation else { return nil }
                    waiter.continuation = nil
                    state.waiters[path] = (state.waiters[path] ?? []).filter { $0 !== waiter }
                    return continuation
                }
                cancelled?.resume(returning: false)
            }
        }

        /// One wait, with the continuation it answers, so the cancellation belongs to this wait.
        private final class Waiter: @unchecked Sendable {
            var continuation: CheckedContinuation<Bool, Never>?
        }
    }

    // A NIO handler is used by its own event loop thread only, so its state is not shared;
    // `@unchecked Sendable` records that.
    private final class StubHandler: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = HTTPServerRequestPart
        typealias OutboundOut = HTTPServerResponsePart

        private let behaviors: NIOLockedValueBox<[String: Behavior]>
        private let received: NIOLockedValueBox<[String: [Received]]>
        private let arrivals: Arrivals
        private var path = ""

        init(behaviors: NIOLockedValueBox<[String: Behavior]>,
            received: NIOLockedValueBox<[String: [Received]]>, arrivals: Arrivals) {
            self.behaviors = behaviors
            self.received = received
            self.arrivals = arrivals
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            switch unwrapInboundIn(data) {
            case .head(let request):
                path = request.uri
                var headers: [String: String] = [:]
                for (name, value) in request.headers {
                    headers[name] = value
                }
                let peerPort = context.channel.remoteAddress?.port
                received.withLockedValue { $0[path, default: []].append(
                    Received(peerPort: peerPort, target: path, method: String(describing: request.method),
                        body: Data(), headers: headers)
                ) }
                arrivals.record(path)
            case .body(let buffer):
                // The body parts come after the head, so they fill in the last entry recorded for
                // this path; the stub assumes one request in flight per path at a time.
                received.withLockedValue { recorded in
                    guard var entries = recorded[path], !entries.isEmpty else {
                        return
                    }
                    var entry = entries[entries.count - 1]
                    entry.body += Data(buffer.readableBytesView)
                    entries[entries.count - 1] = entry
                    recorded[path] = entries
                }
            case .end:
                answer(context.channel, behaviors.withLockedValue { $0[path] ?? Behavior() })
            }
        }

        private func answer(_ channel: Channel, _ behavior: Behavior) {
            if behavior.resetConnection {
                guard let socket = channel as? any SocketOptionProvider else {
                    preconditionFailure("The TCP fixture needs socket options")
                }
                socket.setSoLinger(linger(l_onoff: 1, l_linger: 0)).whenComplete { result in
                    if case .failure(let error) = result { preconditionFailure("SO_LINGER: \(error)") }
                    channel.close(promise: nil)
                }
                return
            }
            if behavior.cutConnection {
                channel.close(promise: nil)
                return
            }
            if behavior.delay > .zero {
                // `components.seconds` alone drops a sub-second delay, so the duration is converted
                // through attoseconds; the timing tests depend on a fraction of a second being
                // real.
                let amount = TimeAmount.nanoseconds(Int64(behavior.delay.attoseconds / 1_000_000_000))
                channel.eventLoop.scheduleTask(in: amount) { self.write(channel, behavior) }
                return
            }
            self.write(channel, behavior)
        }

        private func write(_ channel: Channel, _ behavior: Behavior) {
            var head = HTTPResponseHead(
                version: HTTPVersion(major: 1, minor: 1),
                status: HTTPResponseStatus(statusCode: behavior.status)
            )
            for (name, value) in behavior.headers {
                head.headers.add(name: name, value: value)
            }
            // The pairs are written after the dictionary, so a test that depends on the order the
            // wire carries uses only the pairs and not both at once.
            for (name, value) in behavior.headerPairs {
                head.headers.add(name: name, value: value)
            }

            let body = behavior.gzip ? GzipStream.compress(behavior.body) : behavior.body
            // Without a Content-Length the encoder answers with chunked transfer encoding.
            if !behavior.chunked {
                let length = behavior.truncateBody ? body.count + 1 : body.count
                head.headers.add(name: "Content-Length", value: String(length))
            }

            var buffer = channel.allocator.buffer(capacity: body.count)
            buffer.writeBytes(body)

            channel.writeAndFlush(HTTPServerResponsePart.head(head), promise: nil)

            if behavior.truncateBody {
                channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer))).whenComplete { _ in
                    channel.close(promise: nil)
                }
                return
            }
            if body.isEmpty {
                channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
                return
            }

            if let gate = behavior.bodyGate {
                Task {
                    for await _ in gate {}
                    guard channel.isActive else { return }
                    channel.eventLoop.execute {
                        if channel.isActive { self.writeBody(channel, body) }
                    }
                }
                return
            }

            if behavior.bodyDelay > .zero {
                // The head is already on the wire, so the body arriving after the deadline is what
                // the timing test asks for. `components.seconds` alone would drop a sub-second duration.
                let amount = TimeAmount.nanoseconds(Int64(behavior.bodyDelay.attoseconds / 1_000_000_000))
                channel.eventLoop.scheduleTask(in: amount) { self.writeBody(channel, body) }
                return
            }

            writeBody(channel, body)
        }

        private func writeBody(_ channel: Channel, _ body: Data) {
            var buffer = channel.allocator.buffer(capacity: body.count)
            buffer.writeBytes(body)
            channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
            channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
        }
    }
}
