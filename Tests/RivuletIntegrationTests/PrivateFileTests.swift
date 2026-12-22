import Foundation
import Testing

@Suite struct PrivateFileTests {
    @Test func refusesAnEmptyDestinationWithAnotherNameBeforeChangingItsMode() async throws {
        try await withMigratedStorage { database, _ in
            let original = URL(fileURLWithPath: database.path + ".empty")
            let alias = original.appendingPathExtension("link")
            let files = FileManager.default
            defer {
                try? files.removeItem(at: alias)
                try? files.removeItem(at: original)
            }
            try Data().write(to: original)
            try files.setAttributes([.posixPermissions: 0o640], ofItemAtPath: original.path)
            try files.linkItem(at: original, to: alias)
            let result = try await runCommand(databasePath: database.path, arguments: ["backup", alias.path])
            #expect(result.failed)
            #expect(try Data(contentsOf: original).isEmpty)
            let attributes = try files.attributesOfItem(atPath: original.path)
            #expect(attributes[.posixPermissions] as? Int == 0o640)
        }
    }

    @Test func databaseAndSnapshotsArePrivateEvenWithAPermissiveShellMask() throws {
        let directory = try TemporaryDirectory()
        defer { directory.remove() }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("rivulet")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.currentDirectoryURL = URL(fileURLWithPath: directory.path("."))
        process.environment = ["DATABASE_URL": directory.path("live.db")]
        process.arguments = ["-ec", """
            umask 022
            "$1" migrate
            "$1" backup --verify new.db
            : > empty.db
            "$1" backup --verify empty.db
            "$1" backup --force --verify forced.db
            """, "private-files", executable.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        for name in ["live.db", "new.db", "empty.db", "forced.db"] {
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path(name))
            #expect(attributes[.posixPermissions] as? Int == 0o600, "\(name)")
        }
    }
}
