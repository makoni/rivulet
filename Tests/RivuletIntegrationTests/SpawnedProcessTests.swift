import Foundation
import Glibc
import Testing

@Suite struct SpawnedProcessTests {
    @Test func signalIsNotAnExitCode() {
        #expect(SpawnedProcess.normalExitCode(SIGHUP) == nil)
        #expect(SpawnedProcess.normalExitCode(1 << 8) == 1)
        #expect(SpawnedProcess.normalExitCode(255 << 8) == 255)
    }

    @Test(.timeLimit(.minutes(1)))
    func serverDoesNotKeepAnotherCommandsOutputPipeOpen() async throws {
        var fds: [Int32] = [0, 0]
        try #require(pipe(&fds) == 0)
        defer { close(fds[0]); close(fds[1]) }

        let files = FileManager.default
        let writer = try files.destinationOfSymbolicLink(atPath: "/proc/self/fd/\(fds[1])")
        try await SpawnedProcess.withSpawnedProcess(env: [:],
            args: { ["serve", "--port", "\($0)"] }) { child in
            _ = try await child.servePort()
            let directory = "/proc/\(child.pid)/fd"
            let descriptors = try files.contentsOfDirectory(atPath: directory)
            let targets = descriptors.compactMap { try? files.destinationOfSymbolicLink(atPath: "\(directory)/\($0)") }
            #expect(!targets.isEmpty)
            #expect(!targets.contains(writer))
        }
    }
}
