import Foundation
import Testing

@Suite struct ReleaseVersionTests {
    @Test(arguments: ["v1.2.3", "v1.2.4", "1.2.3", "v1.2.3-dev"])
    func releaseTagMustMatchTheDeclaredVersion(_ tag: String) throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let core = directory.appendingPathComponent("Sources/RivuletCore")
        try FileManager.default.createDirectory(at: core, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let version = tag.hasSuffix("-dev") ? "1.2.3-dev" : "1.2.3"
        try Data("public static let version = \"\(version)\"\n".utf8)
            .write(to: core.appendingPathComponent("RivuletCore.swift"))
        try Data("## \(version)\n".utf8).write(to: directory.appendingPathComponent("CHANGELOG.md"))
        let process = Process()
        process.currentDirectoryURL = directory
        process.executableURL = root.appendingPathComponent("Scripts/release-version.sh")
        process.environment = ["GITHUB_EVENT_NAME": "push", "GITHUB_REF_NAME": tag]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let result = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        #expect(process.terminationStatus == (tag == "v1.2.3" ? 0 : 1))
        #expect(result == (tag == "v1.2.3" ? "1.2.3\n" : ""))
    }
}
