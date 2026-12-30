import Foundation
import Testing

/// Exercise the same offline checks a server operator can run without root or systemd.
@Suite struct LinuxInstallerTests {
    #if arch(arm64)
    private let asset = "rivulet-linux-aarch64-musl"
    #else
    private let asset = "rivulet-linux-x86_64-musl"
    #endif

    private func check(_ url: String, port: String = "18083", checksum: String? = nil,
        snippet: String = "regular") throws -> (Int32, String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        try Data("abc".utf8).write(to: directory.appendingPathComponent(asset))
        try Data((checksum ?? "\(digest)  \(asset)\n").utf8)
            .write(to: directory.appendingPathComponent(asset + ".sha256"))

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let deploy = directory.appendingPathComponent("deploy")
        try FileManager.default.copyItem(at: root.appendingPathComponent("deploy"), to: deploy)
        let config = deploy.appendingPathComponent("nginx-rivulet.conf")
        if snippet != "regular" { try FileManager.default.removeItem(at: config) }
        if snippet == "symlink" {
            try FileManager.default.createSymbolicLink(at: config,
                withDestinationURL: directory.appendingPathComponent(asset))
        }
        let process = Process()
        process.currentDirectoryURL = directory
        process.executableURL = deploy.appendingPathComponent("install.sh")
        process.arguments = ["--check", url, port]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    @Test func validatesTheLocalPackageWithoutExecutingIt() throws {
        let (status, output) = try check("https://example.org/reader/")
        #expect(status == 0)
        #expect(output.contains("BASE_URL=https://example.org/reader\n"))
        #expect(output.contains("LISTEN_ADDR=127.0.0.1:18083\n"))
    }

    @Test func refusesAnIncorrectDigestOrADifferentFilename() throws {
        let url = "https://example.org"
        let bad = String(repeating: "0", count: 64) + "  \(asset)\n"
        #expect(try check(url, checksum: bad).0 != 0)
        let other = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  other\n"
        #expect(try check(url, checksum: other).0 != 0)
        let record = other.replacingOccurrences(of: "other", with: asset)
        #expect(try check(url, checksum: record + "\n").0 != 0)
        #expect(try check(url, checksum: record + "\0").0 != 0)
    }

    @Test func optionalNginxExampleMayBeAbsentButCannotBeASymlink() throws {
        #expect(try check("https://example.org", snippet: "absent").0 == 0)
        #expect(try check("https://example.org", snippet: "symlink").0 != 0)
    }

    @Test func rejectsUnsafeOrUnusableSettings() throws {
        for url in ["http://example.org", "https://name@example.org", "https://example.org/a/../b",
                    "https://example.org/?x=1", "https://example.org/\nFETCHER_ALLOW_PRIVATE_NETWORKS=1"] {
            #expect(try check(url).0 != 0)
        }
        for port in ["80", "65536", "0", "8080\n", "1+8000"] {
            #expect(try check("https://example.org", port: port).0 != 0)
        }
    }
}
