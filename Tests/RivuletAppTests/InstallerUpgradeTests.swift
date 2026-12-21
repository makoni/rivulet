import Foundation
import Testing

/// Run the transaction in an isolated directory. Only the systemd boundary, CLI
/// and readiness endpoint are simulated. Staging and file replacement are real.
@Suite struct InstallerUpgradeTests {
    private let fixture = #"""
        source "$LIBRARY"
        binary="$PWD/bin/rivulet"
        helper="$PWD/ctl"
        database="$PWD/state/rivulet.db"
        backups="$PWD/backups"
        port=18083
        mkdir bin state backups
        echo original > "$database"
        touch active
        cat > "$binary" <<'COMMAND'
        #!/bin/bash
        set -eu
        version=1.2.9
        if [[ $1 == version ]]; then echo "rivulet $version"; exit; fi
        [[ $1 == migrate && ! -f active && $DATABASE_URL != "$PWD/state/rivulet.db" ]]
        echo migrating >> calls
        echo migrated >> "$DATABASE_URL"
        [[ $SCENARIO != migrate ]]
        COMMAND
        sed "s/version=1.2.9/version=$TARGET/" "$binary" > candidate
        cat > "$helper" <<'COMMAND'
        #!/bin/bash
        set -eu
        [[ $1 == backup && $2 == --verify && ! -f active && $SCENARIO != backup ]]
        grep -qx 'version=1.2.9' bin/rivulet
        cp state/rivulet.db "$3"
        if [[ $SCENARIO == busy ]]; then touch state/rivulet.db-wal; fi
        COMMAND
        chmod +x "$binary" candidate "$helper"
        as_service() { "$@"; }
        systemctl() {
            echo "$1" >> calls
            case "$1" in
                stop) rm -f active ;;
                start)
                    if grep -qx 'version=1.2.9' "$binary"; then touch active; return; fi
                    echo candidate-start >> calls
                    [[ $SCENARIO != start ]] || return 1
                    touch active
                    if [[ $SCENARIO == health ]]; then
                        echo dirty >> "$database"
                        touch "$database-wal" "$database-shm" "$database-journal"
                    fi ;;
                is-active) test -f active ;;
                reset-failed) : ;;
                *) return 1 ;;
            esac
        }
        sleep() { :; }
        curl() {
            [[ ${!#} == http://127.0.0.1:18083/readiness && -f active ]] || return 1
            if ! grep -qx 'version=1.2.9' "$binary"; then
                if [[ $SCENARIO == health ]]; then echo unavailable; return; fi
                if [[ $SCENARIO == partial ]]; then echo OK; return 18; fi
            fi
            echo OK
        }
        upgrade_release "$PWD/candidate"
        """#

    private func exercise(_ scenario: String, to target: String = "1.2.10") throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let library = root.appendingPathComponent("deploy/upgrade.sh")
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        func read(_ name: String) throws -> String {
            try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.currentDirectoryURL = dir
        process.environment = ["LIBRARY": library.path, "SCENARIO": scenario, "TARGET": target, "PATH": "/usr/bin:/bin"]
        process.arguments = ["-euo", "pipefail", "-c", fixture]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let success = scenario == "success"
        #expect((process.terminationStatus == 0) == (success || scenario == "current"), "\(message)")
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("active").path), "\(message)")
        let version = success ? target : "1.2.9"
        #expect(try read("bin/rivulet").contains("version=\(version)\n"))
        #expect(try read("state/rivulet.db") == (success ? "original\nmigrated\n" : "original\n"))
        for suffix in ["-wal", "-shm", "-journal"] {
            let exists = fm.fileExists(atPath: dir.appendingPathComponent("state/rivulet.db" + suffix).path)
            #expect(exists == (scenario == "busy" && suffix == "-wal"))
        }
        let calls = (try? read("calls")) ?? ""
        #expect(calls.contains("migrating") == ["success", "migrate", "start", "health", "partial"].contains(scenario))
        #expect(calls.contains("candidate-start") == ["success", "start", "health", "partial"].contains(scenario))
        let snapshots = try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
        if ["current", "older", "invalid"].contains(scenario) {
            #expect(!calls.contains("stop"))
            #expect(snapshots.isEmpty)
        } else {
            #expect(calls.contains("stop") && calls.contains("start"), "\(message)")
            if scenario != "backup" {
                let snapshot = try #require(snapshots.first)
                #expect(try read("backups/" + snapshot) == "original\n")
            }
        }
    }

    @Test func comparesVersionsBeforeStoppingTheDaemon() throws {
        try exercise("current", to: "1.2.9")
        try exercise("older", to: "1.2.8")
        try exercise("invalid", to: "unexpected")
    }

    @Test(arguments: ["success", "backup", "busy", "migrate", "start", "health", "partial"])
    func replacesBothFilesOrRestoresTheRunningInstallation(_ scenario: String) throws {
        try exercise(scenario)
    }
}
