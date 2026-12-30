import Foundation
import Testing

/// Exercise only the workflow's local verification step with dummy files and no token.
@Suite struct ReleaseAssetTests {
    @Test(arguments: ["matching", "installer", "binary", "checksum", "both", "arm", "armChecksum", "armBoth"])
    func checksEveryDownloadedFileAgainstTheBuild(_ change: String) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let workflow = try String(contentsOf: root.appendingPathComponent(".github/workflows/release.yml"),
            encoding: .utf8)
        let step = try #require(workflow.components(separatedBy: "      - name: ").first {
            $0.hasPrefix("Verify downloaded release files\n")
        })
        let script = try #require(step.components(separatedBy: "        run: |\n").dropFirst().first)
        try #require(!script.contains("gh ") && !script.contains("curl "))
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.environment = ["PATH": "/usr/bin:/bin", "CHANGE": change]
        process.currentDirectoryURL = dir
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.arguments = ["-euo", "pipefail", "-c", #"""
            asset=rivulet-linux-x86_64-musl
            arm=rivulet-linux-aarch64-musl
            echo arm > "$arm"
            sha256sum "$arm" > "$arm.sha256"
            echo original > "$asset"
            sha256sum "$asset" > "$asset.sha256"
            echo 'echo install' > install.sh
            DIGEST=$(sha256sum install.sh "$asset" "$asset.sha256" "$arm" "$arm.sha256" | sha256sum | cut -d' ' -f1)
            case $CHANGE in
                installer) echo 'echo changed' > install.sh ;;
                binary) echo changed > "$asset" ;;
                checksum) echo >> "$asset.sha256" ;;
                arm) echo changed > "$arm" ;;
                armChecksum) echo >> "$arm.sha256" ;;
                armBoth) echo changed > "$arm"; sha256sum "$arm" > "$arm.sha256" ;;
                both) echo changed > "$asset"; sha256sum "$asset" > "$asset.sha256" ;;
            esac
            """# + "\n" + script]
        try process.run()
        process.waitUntilExit()
        #expect((process.terminationStatus == 0) == (change == "matching"))
    }
}
