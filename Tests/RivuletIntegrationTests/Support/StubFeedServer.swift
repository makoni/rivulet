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
        /// Hold even the response head until the test releases it.
        var responseGate: AsyncStream<Void>?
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
        _ = await waitForArrival(for: path)
    }

    /// Waits for one arrival and answers whether it came, answering this wait's cancellation as the
    /// cancellation it was given. A test that waits for an arrival it is sure to get has nothing to
    /// answer at its limit; a pin whose rule may be answered no arrival — the process pin that
    /// reads the loop's read as a request the child makes — needs its `timeLimit` to be a failure
    /// rather than a hang, which is the harness rule that an unbounded wait carries a limit and
    /// that the limit counts only when the wait can answer at it.
    func waitForArrival(for path: String) async -> Bool {
        await arrivals.wait(for: .head(path))
    }

    /// A request can arrive in chunks. Wait for each end marker in head order, even if
    /// another connection finishes first.
    func waitForBodies(for path: String, count: Int) async -> Bool {
        for index in 0..<count {
            guard await arrivals.wait(for: .end(path, index)) else { return false }
        }
        return true
    }

    /// Stops the server.
    func stop() async throws {
        try await channel.close()
        try await group.shutdownGracefully()
    }

    /// A head signals the first arrival. Each request gets its own end event. Record and
    /// cancellation take waiters under the same lock, then resume outside it.
    private final class Arrivals: Sendable {
        enum Event: Hashable {
            case head(String)
            case end(String, Int)
        }

        private typealias Waiter = CheckedContinuation<Bool, Never>
        private struct State {
            var seen: Set<Event> = []
            var waiters: [Event: [UUID: Waiter]] = [:]
        }

        private let state = NIOLockedValueBox(State())

        func record(_ event: Event) {
            let waiters = state.withLockedValue { state in
                state.seen.insert(event)
                return state.waiters.removeValue(forKey: event)
            }
            waiters?.values.forEach { $0.resume(returning: true) }
        }

        func wait(for event: Event) async -> Bool {
            let id = UUID()
            return await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let answer: Bool? = state.withLockedValue { state in
                        if Task.isCancelled { return false }
                        if state.seen.contains(event) { return true }
                        state.waiters[event, default: [:]][id] = continuation
                        return nil
                    }
                    if let answer { continuation.resume(returning: answer) }
                }
            } onCancel: {
                let waiter = state.withLockedValue { $0.waiters[event]?.removeValue(forKey: id) }
                waiter?.resume(returning: false)
            }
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
        private var requestIndex = 0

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
                requestIndex = received.withLockedValue { recorded in
                    let index = recorded[path]?.count ?? 0
                    recorded[path, default: []].append(Received(peerPort: peerPort, target: path,
                        method: String(describing: request.method), body: Data(), headers: headers))
                    return index
                }
                arrivals.record(.head(path))
            case .body(let buffer):
                received.withLockedValue { recorded in
                    recorded[path]?[requestIndex].body.append(contentsOf: buffer.readableBytesView)
                }
            case .end:
                arrivals.record(.end(path, requestIndex))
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
            if let gate = behavior.responseGate {
                after(gate, on: channel) { self.write(channel, behavior) }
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
                after(gate, on: channel) { self.writeBody(channel, body) }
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

        private func after(_ gate: AsyncStream<Void>, on channel: Channel, write: @escaping @Sendable () -> Void) {
            Task {
                for await _ in gate {}
                guard channel.isActive else { return }
                channel.eventLoop.execute {
                    if channel.isActive { write() }
                }
            }
        }

        private func writeBody(_ channel: Channel, _ body: Data) {
            var buffer = channel.allocator.buffer(capacity: body.count)
            buffer.writeBytes(body)
            channel.writeAndFlush(HTTPServerResponsePart.body(.byteBuffer(buffer)), promise: nil)
            channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
        }
    }
}
