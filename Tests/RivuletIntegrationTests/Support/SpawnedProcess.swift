import AsyncHTTPClient
import Foundation
import Glibc

/// The process-level harness: spawns the built binary, reads events rather than time, and kills the
/// child on both paths, so a failing pin leaves no live process behind.
///
/// The built executable is the sibling of the test binary in `.build/debug`, which is where CI
/// leaves it after `swift build`. The rules this harness holds — the kill on both paths, the port
/// from the socket probe held until the run ends, the waits that answer on an event (a line the child writes, a response,
/// an exit) rather than on a timer, and the time limit every unbounded wait carries — are harness
/// rules, so no patch to production code can make a pin fail on them; `ServeProcessTests` names
/// them in its header and pins only what the process itself adds. A limit only counts when the wait
/// can answer the pin at the limit, so the exit and the line reads answer a cancelled pin as well,
/// which is the difference between a pin that fails at its limit and a run that hangs.
///
/// The child's output is read through a pipe as an event stream, and the line that names a port is
/// the serve event the pins read. Recognising that line is the harness's rule, not a pin: the pin
/// reads the port value off it, so a binary that bound a port of its own answers a different value.
final class SpawnedProcess: @unchecked Sendable {
    /// The pin env and args the child is spawned with; the harness adds `DATABASE_URL` with the
    /// temp file path so every pin names the file it reads after the run.
    private let env: [String: String]
    private let args: [String]

    /// The SQLite file the child writes to, in a fresh temp dir, and the port from the probe.
    let databasePath: String
    let port: Int

    /// The probe socket, still bound to `port`, so no other socket is given the port before the
    /// child binds it. Closed when the run ends.
    private let portReservation: Int32

    private let tempDir: TemporaryDirectory
    private let outputPipe: [Int32]
    private let stateLock = NSLock()
    private var lines: [String] = []
    private var lineWaiter: CheckedContinuation<String, Error>?
    private var lineCancelled = false
    private var outputClosed = false
    private(set) var pid: Int32 = 0
    private var reaped = false

    /// Runs `body` with the child spawned, and guarantees the child is dead after the run. The
    /// signal path is the pins' own, so the harness only guarantees the teardown: the child is
    /// killed on the failure path, and on the success path when a pin did not read its exit.
    /// `prepare` runs on the pin's side of the file the child opens, before the child is spawned,
    /// so a pin that has to put a row in place for the child to read does it while the file has no
    /// connection of the child's open. A pin that seeds nothing passes nothing.
    static func withSpawnedProcess(
        env: [String: String],
        args: (Int) -> [String],
        prepare: (SpawnedProcess) async throws -> Void = { _ in },
        _ body: (SpawnedProcess) async throws -> Void
    ) async throws {
        let harness = try SpawnedProcess(env: env, args: args)
        do {
            try await prepare(harness)
            try harness.spawn()
            harness.startReader()
            try await body(harness)
        } catch {
            harness.killChild()
            harness.reap()
            close(harness.portReservation)
            throw error
        }
        if !harness.reaped {
            harness.killChild()
            harness.reap()
        }
        close(harness.portReservation)
        harness.cleanUp()
    }

    private init(env: [String: String], args: (Int) -> [String]) throws {
        let dir = try TemporaryDirectory()
        let reservation = try SpawnedProcess.reserveEphemeralPort()
        let pipe: [Int32]
        do {
            pipe = try SpawnedProcess.makePipe()
        } catch {
            close(reservation.socket)
            throw error
        }
        var childEnv = env
        childEnv["DATABASE_URL"] = dir.path("test.sqlite")
        tempDir = dir
        databasePath = dir.path("test.sqlite")
        port = reservation.port
        portReservation = reservation.socket
        outputPipe = pipe
        self.env = childEnv
        self.args = args(port)
    }

    /// The next line the child wrote, read as an event: nothing here waits on a timer. The check
    /// and the registration run under one lock with the exit state, so a line that arrives between
    /// them cannot be lost. The end of the stream is the exit event, not a line: a child that exits
    /// before writing its serve line answers the read with the status the harness decoded for it,
    /// which is what tells that child from one that has written nothing yet — the second is answered
    /// by the pin's own cancellation, since a wait answers on its cancellation only when nothing
    /// else can answer it. That is what a pin's time limit needs: a patch that leaves the child
    /// silent fails at the limit, and a patch that answers the end of the stream as a line fails on
    /// the pin that names this rule.
    func line() async throws -> String {
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation:
                CheckedContinuation<String, Error>) in
                stateLock.lock()
                if !lines.isEmpty {
                    let line = lines.removeFirst()
                    stateLock.unlock()
                    continuation.resume(returning: line)
                    return
                }
                if outputClosed {
                    stateLock.unlock()
                    continuation.resume(throwing: exitAnswer())
                    return
                }
                if lineCancelled {
                    stateLock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                lineWaiter = continuation
                stateLock.unlock()
            }
        }, onCancel: {
            cancelLineRead()
        })
    }

    /// A line read that is cancelled is answered as the cancellation, and the child is killed so it
    /// does not outlive the pin that asked for it.
    private func cancelLineRead() {
        stateLock.lock()
        lineCancelled = true
        if let waiter = lineWaiter {
            lineWaiter = nil
            stateLock.unlock()
            killChild()
            waiter.resume(throwing: CancellationError())
        } else {
            stateLock.unlock()
        }
    }

    /// The serve event: the first line that names a port, read as the port the child bound to.
    /// Which line is recognised as the serve event is the harness's rule; the pin reads only the
    /// value, which a patch to the port the server uses changes. An empty line here is a line the
    /// child wrote that names no port; the child being gone is not a line, so that answer reaches
    /// the read as the exit event rather than as no serve event.
    func servePort() async throws -> Int {
        while true {
            let line = try await line()
            if line.isEmpty {
                throw SpawnedProcessError.noServeEvent
            }
            if let named = SpawnedProcess.portIn(line) {
                return named
            }
        }
    }

    /// The response event the pin reads on the probed port. No timeout is applied by the harness:
    /// the request answers when the child answers, and the pins read it only after the serve event,
    /// so the child is listening when the request goes out. The client carries its own default
    /// timeout of 30 seconds, so a request that no child answers fails on that bound rather than
    /// hanging, which is the rule an unbounded wait carries a limit; the pins carry their own limit
    /// as well.
    func response(path: String) async throws -> Int {
        let client = HTTPClient()
        let response = try await client.execute(
            request: HTTPClient.Request(url: "http://127.0.0.1:\(port)\(path)")
        ).get()
        try await client.shutdown()
        return Int(response.status.code)
    }

    /// The event that the child is gone, read as the status the harness decoded: 0..255 is the exit
    /// code, and `128 + n` names the signal that ended it. The wait answers on the exit event, not
    /// on a timer, and the poll loop runs in the pin's own task context so the pin's time limit can
    /// fire on a child that never exits — a limit that could not fire would only rename a hang, and
    /// the harness needs to be able to fail a pin, not wait forever for it. A normal run answers on
    /// the first check, because the child is already gone when the harness asks; a read that reached
    /// the end of the stream first has already decoded the status, so this read answers the recorded
    /// one instead of asking for a child the harness no longer has. The interval between those checks
    /// is the harness's own poll bound, not a wait a pin names, and no pin asserts anything from it.
    func waitExit() async throws -> Int32 {
        // The status is the fact the harness recorded for the exit event, so a read that reached the
        // end of the stream first and this read answer the same thing: whichever got there first
        // recorded it, and the other one reads that record.
        let recorded = recordedStatus()
        if let recorded { return recorded }

        let status = try await withCheckedThrowingContinuation { (continuation:
            CheckedContinuation<Int32, Error>) in
            while true {
                let ended = waitpid(pid, &rawStatus, WNOHANG)
                if ended > 0 {
                    let decoded = status(of: rawStatus)
                    stateLock.lock()
                    reaped = true
                    exitStatus = decoded
                    stateLock.unlock()
                    continuation.resume(returning: decoded)
                    return
                }
                if ended < 0 {
                    // The read failed for the child, most often because the other read got there
                    // first and recorded the status, so this read answers that record. Only a child
                    // that is gone with nothing recorded is the failure this read names.
                    if let recorded = recordedStatus() {
                        continuation.resume(returning: recorded)
                        return
                    }
                    continuation.resume(throwing: SpawnedProcessError.noExitStatus)
                    return
                }
                if Task.isCancelled {
                    // The pin is gone, so the child must not outlive it.
                    killChild()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                usleep(pollInterval)
            }
        }
        return status
    }

    private var rawStatus: Int32 = 0

    private var exitStatus: Int32?

    /// The status the harness recorded for the child's exit, read under the lock. Nothing is recorded
    /// until a read reaches the exit event, so this answers nil before then.
    private func recordedStatus() -> Int32? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return exitStatus
    }

    /// The answer a read gets for a stream that ended: the exit the child reached, as the same status
    /// the exit read answers — whichever read reached the exit event first recorded it. A child that
    /// is gone with nothing recorded is the failure the exit read already names.
    private func exitAnswer() -> SpawnedProcessError {
        recordedStatus().map(SpawnedProcessError.childExited) ?? SpawnedProcessError.noExitStatus
    }

    /// The harness's poll bound: 50 ms between checks for the exit event and for the pin's
    /// cancellation, so the loop is not a hot spin. Nothing a pin reads comes from this value.
    private let pollInterval: UInt32 = 50_000

    /// Linux waitpid encodes a terminating signal in the low seven bits.
    static func normalExitCode(_ raw: Int32) -> Int32? {
        raw & 0x7f == 0 ? (raw >> 8) & 0xff : nil
    }

    private func status(of raw: Int32) -> Int32 {
        Self.normalExitCode(raw) ?? (128 + (raw & 0x7f))
    }

    /// Sends the signal the pin names to the child, without waiting for anything, and answers
    /// whether the child was alive to receive it. A child that was already gone answers `false`, so
    /// a pin can read that the signal is what ended the run rather than an exit the child reached
    /// on its own.
    func send(signal: Int32) -> Bool {
        return Glibc.kill(pid, signal) == 0
    }

    /// The WAL file the child left behind, read after the exit event: nothing left uncheckpointed,
    /// read as the file being empty or absent. Absence is the fact a clean close leaves, because
    /// SQLite removes the `-wal` file when the last connection closes, so this is the one place
    /// where the rule of `FileSize.swift` — an assertion that a WAL is empty cannot be satisfied by
    /// a deleted file — does not apply, and the pin names that in its header.
    func walIsEmpty() -> Bool {
        let wal = databasePath + "-wal"
        guard FileManager.default.fileExists(atPath: wal) else { return true }
        return (try? fileSize(wal)) == 0
    }

    /// The child is only signalled when it was actually spawned: with no child, `kill(0, …)`
    /// signals the caller's process group, which would kill the test runner.
    private func killChild() {
        stateLock.lock()
        defer { stateLock.unlock() }
        if reaped || pid == 0 { return }
        Glibc.kill(pid, SIGKILL)
    }

    private func reap() {
        stateLock.lock()
        defer { stateLock.unlock() }
        if reaped || pid == 0 { return }
        var raw: Int32 = 0
        _ = waitpid(pid, &raw, 0)
        reaped = true
        exitStatus = status(of: raw)
    }

    private func spawn() throws {
        defer { close(outputPipe[1]) }
        pid = try Self.launch(args, environment: env) { actions in
            posix_spawn_file_actions_adddup2(&actions, outputPipe[1], STDOUT_FILENO)
        }
    }

    /// A short-lived command needs no server port. Capture each invocation in its own file so it
    /// can exit even if it writes more than a pipe can hold. A signal never counts as an exit code.
    static func runCommand(_ arguments: [String], environment: [String: String]) throws
        -> (exitCode: Int32?, output: String) {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let output = directory.path("output")
        let pid = try launch(arguments, environment: environment) { actions in
            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, output, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        }
        var raw: Int32 = 0
        while waitpid(pid, &raw, 0) == -1 {
            if errno != EINTR { throw SpawnedProcessError.noExitStatus }
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: output))
        return (normalExitCode(raw), String(decoding: data, as: UTF8.self))
    }

    /// Use the same POSIX launcher for concurrent CLI and server tests. Set up all redirections
    /// in the child so the test runner never changes its own standard streams.
    private static func launch(_ arguments: [String], environment: [String: String],
        redirectOutput: (inout posix_spawn_file_actions_t) -> Int32) throws -> pid_t {
        func check(_ result: Int32) throws {
            if result != 0 { throw SpawnedProcessError.spawnFailed(result) }
        }

        var actions = posix_spawn_file_actions_t()
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(redirectOutput(&actions))
        try check(posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO))
        // An inherited write end would keep another test's reader waiting for this child to exit.
        try check(posix_spawn_file_actions_addclosefrom_np(&actions, STDERR_FILENO + 1))

        let binary = resolveBuiltBinary()
        let argv = ([binary] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, binary, &actions, nil, argv, envp))
        return pid
    }

    private func startReader() {
        DispatchQueue.global().async {
            var pending = ""
            while true {
                var buffer = [UInt8](repeating: 0, count: 4096)
                let count = read(self.outputPipe[0], &buffer, buffer.count)
                if count <= 0 { break }
                pending += String(decoding: buffer[0..<count], as: UTF8.self)
                while let breakAt = pending.firstIndex(of: "\n") {
                    let line = String(pending[pending.startIndex..<breakAt])
                    pending = String(pending[pending.index(after: breakAt)...])
                    self.deliver(line)
                }
            }
            self.closeOutput()
        }
    }

    private func deliver(_ line: String) {
        stateLock.lock()
        if let waiter = lineWaiter {
            lineWaiter = nil
            stateLock.unlock()
            waiter.resume(returning: line)
        } else {
            lines.append(line)
            stateLock.unlock()
        }
    }

    /// The end of the stream: only the read end is still open here, because the parent closed its
    /// copy of the write end at spawn, so this is reached when no process still holds the write end —
    /// for the child the harness spawns, its exit, since the child does not close its own output. The
    /// read that is open for it is answered with the exit the child reached, not with a line.
    private func closeOutput() {
        // The child is gone here, so this records the status without blocking.
        reap()
        stateLock.lock()
        outputClosed = true
        let waiter = lineWaiter
        lineWaiter = nil
        stateLock.unlock()

        close(outputPipe[0])
        if let waiter = waiter {
            waiter.resume(throwing: exitAnswer())
        }
    }

    private func cleanUp() {
        tempDir.remove()
    }

    /// The child binary is the sibling of the test binary; the pins run the built executable, not a
    /// recompile.
    private static func resolveBuiltBinary() -> String {
        let testBinary = CommandLine.arguments[0]
        return (testBinary as NSString).deletingLastPathComponent + "/rivulet"
    }

    /// The port comes from the socket probe, never from a fixed number: bind port 0, read what the
    /// system answers, and keep the socket bound until the run ends. A probe that closed its socket
    /// left the port free while the child started, and the suites running beside it could be given
    /// it — the child then exited on `Address already in use` before its serve event. While the socket
    /// is bound, the kernel does not pick the port for another `bind` to port 0 or for a `connect`, and
    /// a socket without `SO_REUSEADDR` cannot bind it. The child's own bind still succeeds, on the
    /// same address, because both sockets set `SO_REUSEADDR` (Vapor's server socket does by default)
    /// and the probe never listens, which is also why requests to the port reach the child. `SOCK_CLOEXEC` keeps the socket out of every spawned child.
    private static func reserveEphemeralPort() throws -> (socket: Int32, port: Int) {
        let probe = socket(AF_INET, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        if probe < 0 { throw SpawnedProcessError.probeFailed }

        var reuse: Int32 = 1
        if setsockopt(probe, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size)) != 0 {
            close(probe)
            throw SpawnedProcessError.probeFailed
        }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0

        func bindTo(_ name: inout sockaddr_in) -> Int32 {
            withUnsafePointer(to: &name) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(probe, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        func readName(_ name: inout sockaddr_in) -> Int32 {
            withUnsafeMutablePointer(to: &name) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                    return getsockname(probe, $0, &length)
                }
            }
        }

        if bindTo(&address) != 0 {
            close(probe)
            throw SpawnedProcessError.probeFailed
        }
        var name = sockaddr_in()
        if readName(&name) != 0 {
            close(probe)
            throw SpawnedProcessError.probeFailed
        }
        return (probe, Int(ntohs(name.sin_port)))
    }

    private static func makePipe() throws -> [Int32] {
        var fds: [Int32] = [0, 0]
        if pipe(&fds) != 0 { throw SpawnedProcessError.pipeFailed }
        return fds
    }

    /// The port a line names, as the harness reads it: the digits after the last colon.
    private static func portIn(_ line: String) -> Int? {
        guard let colon = line.lastIndex(of: ":") else { return nil }
        let tail = line[line.index(after: colon)...]
        guard !tail.isEmpty, tail.allSatisfy({ $0.isNumber }) else { return nil }
        return Int(tail)
    }
}

enum SpawnedProcessError: Error, Equatable {
    case spawnFailed(Int32)
    case probeFailed
    case pipeFailed
    case noServeEvent
    case noExitStatus
    case childExited(Int32)
}
