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
        if [[ $SCENARIO == mismatch ]]; then echo '# other bytes' >> candidate; fi
        cat > "$helper" <<'COMMAND'
        #!/bin/bash
        set -eu
        [[ $1 == backup && $2 == --verify && ! -f active ]]
        if [[ $SCENARIO == backup ]]; then echo unverified > "$3"; exit 1; fi
        grep -qx 'version=1.2.9' bin/rivulet
        cp state/rivulet.db "$3"
        if [[ $SCENARIO == busy ]]; then touch state/rivulet.db-wal; fi
        COMMAND
        chmod +x "$binary" candidate "$helper"
        as_service() {
            if [[ $1 == mv && $3 == */next.db ]]; then
                if [[ -e $binary ]]; then echo mixed-pair >> calls; fi
                if [[ $SCENARIO == interrupt ]]; then kill -TERM "$BASHPID"; fi
            fi
            "$@"
        }
        systemctl() {
            echo "$1" >> calls
            case "$1" in
                stop)
                    rm -f active
                    if [[ $SCENARIO == stale ]]; then echo pending > "$database-journal"; fi ;;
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
            echo readiness >> calls
            if ! grep -qx 'version=1.2.9' "$binary"; then
                if [[ $SCENARIO == health ]]; then echo unavailable; return; fi
                if [[ $SCENARIO == partial ]]; then echo OK; return 18; fi
            fi
            echo OK
        }
        if [[ $SCENARIO == permissions ]]; then
            uid=$(id -u)
            gid=$(id -g)
            chmod 0600 "$database"
            has_permissions "$database" "$uid:$gid:600"
            ln -s "$database" alias
            if has_permissions alias "$uid:$gid:600"; then exit 0; fi
            if has_permissions "$database" "999999:$gid:600"; then exit 0; fi
            chmod 0660 "$database"
            if has_permissions "$database" "$uid:$gid:600"; then exit 0; fi
            echo rejected-permissions >> calls
            exit 1
        fi
        if [[ $SCENARIO == settings ]]; then
            printf 'DATABASE_URL=%s\nRUN_MIGRATIONS=false\nLISTEN_ADDR=127.0.0.1:18083\n' "$database" > config
            managed_settings config
            for extra in ' DATABASE_URL=/other' 'LISTEN_ADDR=127.0.0.1:18083' 'BASE_URL=https://example.org\' \
                $'BASE_URL=https://example.org\rDATABASE_URL=/other' "EXTRA=  '" 'EXTRA="'; do
                cp config changed
                echo "$extra" >> changed
                if managed_settings changed; then echo accepted-override >> calls; exit 0; fi
            done
            echo rejected-override >> calls
            exit 1
        fi
        if [[ $SCENARIO == interrupted ]]; then
            mkdir bin/.rivulet-upgrade.ABCDEFGH
            cp "$binary" bin/.rivulet-upgrade.ABCDEFGH/previous
        fi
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
        // Swift's runner can block SIGTERM. GNU env also unblocks the signal when
        // resetting it. Ubuntu ships it as gnuenv where uutils provides env.
        let env = fm.isExecutableFile(atPath: "/usr/bin/gnuenv") ? "/usr/bin/gnuenv" : "/usr/bin/env"
        process.executableURL = URL(fileURLWithPath: env)
        process.currentDirectoryURL = dir
        process.environment = ["LIBRARY": library.path, "SCENARIO": scenario, "TARGET": target, "PATH": "/usr/bin:/bin"]
        process.arguments = ["--default-signal=TERM", "/bin/bash", "-euo", "pipefail", "-c", fixture]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let message = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let success = scenario == "success"
        #expect((process.terminationStatus == 0) == (success || scenario == "current"), "\(message)")
        let unsafe = scenario == "stale" || scenario == "busy"
        #expect(fm.fileExists(atPath: dir.appendingPathComponent("active").path) == !unsafe, "\(message)")
        let version = success ? target : "1.2.9"
        #expect(try read("bin/rivulet").contains("version=\(version)\n"))
        #expect(try read("state/rivulet.db") == (success ? "original\nmigrated\n" : "original\n"))
        for suffix in ["-wal", "-shm", "-journal"] {
            let exists = fm.fileExists(atPath: dir.appendingPathComponent("state/rivulet.db" + suffix).path)
            let expected = (scenario == "busy" && suffix == "-wal") || (scenario == "stale" && suffix == "-journal")
            #expect(exists == expected)
        }
        let calls = (try? read("calls")) ?? ""
        #expect(!calls.contains("mixed-pair"))
        if scenario == "current" { #expect(calls.contains("readiness")) }
        if scenario == "permissions" { #expect(calls.contains("rejected-permissions")) }
        if scenario == "settings" { #expect(calls.contains("rejected-override")) }
        let migrates = ["success", "migrate", "start", "health", "partial", "interrupt"]
        #expect(calls.contains("migrating") == migrates.contains(scenario))
        #expect(calls.contains("candidate-start") == ["success", "start", "health", "partial"].contains(scenario))
        let snapshots = try fm.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
        if ["current", "mismatch", "permissions", "older", "invalid", "interrupted", "settings"].contains(scenario) {
            #expect(!calls.contains("stop"))
            #expect(snapshots.isEmpty)
        } else {
            #expect(calls.contains("stop") && calls.contains("start") == !unsafe, "\(message)")
            if scenario == "backup" {
                #expect(snapshots.allSatisfy { $0.hasSuffix(".pending") })
            } else if scenario == "stale" {
                #expect(snapshots.isEmpty)
            } else {
                let snapshot = try #require(snapshots.first)
                #expect(snapshot.hasSuffix(".db"))
                #expect(try read("backups/" + snapshot) == "original\n")
            }
        }
    }

    @Test func comparesVersionsBeforeStoppingTheDaemon() throws {
        try exercise("current", to: "1.2.9")
        try exercise("mismatch", to: "1.2.9")
        try exercise("older", to: "1.2.8")
        try exercise("invalid", to: "unexpected")
    }

    @Test func checksOwnershipModeAndSymbolicLinks() throws {
        try exercise("permissions")
    }

    @Test func rejectsAmbiguousServiceSettings() throws {
        try exercise("settings")
    }

    @Test(arguments: ["success", "backup", "migrate", "start", "health", "partial", "interrupt"])
    func replacesBothFilesOrRestoresTheRunningInstallation(_ scenario: String) throws {
        try exercise(scenario)
    }

    @Test(arguments: ["busy", "stale", "interrupted"])
    func refusesToResumeWithUnresolvedState(_ scenario: String) throws {
        try exercise(scenario)
    }
}
