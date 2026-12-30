import Foundation
import Testing

/// Package the real deployment files, then pipe the result to sh with a local curl stand-in.
/// Only the unprivileged check path runs, even when the test container runs as root.
@Suite struct ReleaseInstallerTests {
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func run(_ script: String, download: String = "abc", machine: String = "x86_64")
        throws -> (Int32, String) {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let mock = """
            #!/bin/sh
            set -eu
            printf '%s\\n' "$@" >> "$WORK/request"
            while [ "$1" != --output ]; do shift; done
            printf '%s' "$DOWNLOAD" > "$2"
            if [ "$DOWNLOAD" = interrupted ]; then exit 18; fi
            """
        let curl = dir.appendingPathComponent("curl")
        try Data(mock.utf8).write(to: curl)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.environment = [
            "PATH": dir.path + ":/usr/bin:/bin", "WORK": dir.path, "DOWNLOAD": download,
            "PACK": root.appendingPathComponent("Scripts/package-installer.sh").path
        ]
        process.currentDirectoryURL = dir
        process.arguments = ["-euo", "pipefail", "-c", """
            printf abc > rivulet-linux-x86_64-musl
            printf arm > rivulet-linux-aarch64-musl
            "$PACK" 1.2.3 .
            # Simulate the kernel in the downloader and the embedded installer, which resets PATH.
            sed 's/$(uname -sm)/Linux \(machine)/g' install.sh > simulated
            mv simulated install.sh
            \(script)
            """]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: result, as: UTF8.self))
    }

    private let check = "cat install.sh | sh -s -- --check https://example.org/api/rivulet 18083"

    @Test func downloadsOnlyTheMatchingReleaseAndForwardsSettings() throws {
        let (status, output) = try run(check + "\ngrep '^https://' request | sed 's/^/requested /'")
        #expect(status == 0, "\(output)")
        #expect(output.contains("BASE_URL=https://example.org/api/rivulet\n"))
        #expect(output.contains("LISTEN_ADDR=127.0.0.1:18083\n"))
        let requests = output.split(separator: "\n").filter { $0.hasPrefix("requested ") }
        #expect(requests == ["requested https://github.com/makoni/rivulet/releases/download/v1.2.3/rivulet-linux-x86_64-musl"])
    }

    @Test(arguments: ["aarch64", "arm64"])
    func fetchesAndChecksOnlyTheARM64Package(_ machine: String) throws {
        let (status, output) = try run(check + "\ngrep '^https://' request", download: "arm", machine: machine)
        #expect(status == 0, "\(output)")
        #expect(output.contains("Package verified."))
        let requests = output.split(separator: "\n").filter { $0.hasPrefix("https://") }
        #expect(requests == ["https://github.com/makoni/rivulet/releases/download/v1.2.3/rivulet-linux-aarch64-musl"])
        let (bad, message) = try run(check, machine: machine)
        #expect(bad != 0)
        #expect(message.contains("checksum mismatch"))
    }

    @Test func rejectsUnsupportedMachinesBeforeDownloading() throws {
        let (status, output) = try run("if " + check + "; then exit 1; fi\ntest ! -e request",
            machine: "armv7l")
        #expect(status == 0, "\(output)")
    }

    @Test func requiresBothBinariesForACombinedInstaller() throws {
        let (status, _) = try run("""
            rm rivulet-linux-aarch64-musl
            "$PACK" 1.2.3 .
            """)
        #expect(status != 0)
    }

    @Test func verifiesAnUpgradePackageWithoutPromptingForNewSettings() throws {
        let (status, output) = try run("cat install.sh | sh -s -- --check")
        #expect(status == 0, "\(output)")
        #expect(output.contains("Package verified"))
        #expect(!output.contains("BASE_URL="))
    }

    @Test func identicalBinaryNeedsAnActiveServiceAndNoDownload() throws {
        let (status, output) = try run(#"""
            printf '#!/bin/sh\ntest -f "$WORK/active"\n' > systemctl
            chmod +x systemctl rivulet-linux-x86_64-musl
            # Delegate cached bytes to the same privileged installer as downloaded bytes.
            # Model only the privilege boundary and the service state in this fixture.
            cat > bash <<'STUB'
            #!/bin/sh
            if [ "$2" = --check ]; then exec /bin/bash "$@"; fi
            test "$1" = deploy/install.sh || exit 1
            cmp rivulet-linux-x86_64-musl "$WORK/rivulet-linux-x86_64-musl" || exit 1
            systemctl is-active --quiet rivulet.service || exit 1
            test ! -e "$WORK/locked" || exit 1
            echo 'Already installed: v1.2.3'
            STUB
            printf '#!/bin/sh\nexec "$@"\n' > sudo
            chmod +x bash sudo
            touch unit
            sed -e "s|/etc/systemd/system/rivulet.service|$WORK/unit|g" \
                -e "s|/usr/local/bin/rivulet|$WORK/rivulet-linux-x86_64-musl|g" \
                -e "s|/usr/local/sbin/rivulet-ctl|$WORK/systemctl|g" install.sh > local.sh
            if sh local.sh; then exit 1; fi
            touch active
            sh local.sh
            touch locked
            if sh local.sh; then exit 1; fi
            rm locked
            if sh local.sh http://invalid.example; then exit 1; fi
            test ! -e request
            """#)
        #expect(status == 0, "\(output)")
        #expect(output.contains("Already installed: v1.2.3"))
    }

    @Test func downloadErrorsAndMismatchedBytesStopInstallation() throws {
        let (bad, message) = try run(check, download: "different")
        #expect(bad != 0)
        #expect(message.contains("checksum mismatch"))
        let (interrupted, _) = try run(check, download: "interrupted")
        #expect(interrupted == 18)
    }

    @Test func truncatedInstallerNeverStartsADownload() throws {
        let (status, _) = try run("""
            sed '$d' install.sh | sh -s -- --check https://example.org
            # A cut just before the arguments must not turn --check into an interactive install.
            sed '$s/install_release.*/install_release/' install.sh > partial
            if sh -n partial; then exit 1; fi
            if sh -s -- --check https://example.org < partial; then exit 1; fi
            test ! -e request
            """)
        #expect(status == 0)
    }
}
