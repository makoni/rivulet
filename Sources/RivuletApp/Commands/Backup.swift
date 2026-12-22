import ConsoleKit
import Foundation
import RivuletCore

#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#else
import Darwin
#endif

extension RivuletCLI {
    /// Write a compact snapshot. Forced replacements are published only after the
    /// source closes and any requested verification succeeds.
    struct Backup: AsyncCommand {
        struct Signature: CommandSignature {
            @Argument(name: "destination", help: "Path the copy is written to")
            var destination: String

            @Flag(name: "force", help: "Atomically replace a previous backup on success")
            var force: Bool

            @Flag(name: "verify", help: "Check SQLite integrity, foreign keys and the search index")
            var verify: Bool

            init() {}
        }

        let environment: [String: String]
        let space: any FileSystemSpace
        let verifier: any DatabaseVerifier

        var help: String { "Writes a point-in-time copy of the database to `destination`, then exits." }

        func run(using context: CommandContext, signature: Signature) async throws {
            let config = try Config.load(environment: environment)
            LoggingSetup.bootstrap(logLevel: config.logLevel, format: config.logFormat)

            let path = signature.destination
            try SQLiteStorage.validateBackupPath(path)
            if let refusal = FreeSpaceCheck(space: space).refusal(sourcePath: config.databasePath, destinationPath: path) {
                throw refusal
            }
            try Self.checkDestination(path, source: config.databasePath)
            if signature.force {
                if FileManager.default.fileExists(atPath: path) {
                    let source = URL(fileURLWithPath: config.databasePath).resolvingSymlinksInPath().path
                    let attributes = try? FileManager.default.attributesOfItem(atPath: source)
                    guard let size = attributes?[.size] as? NSNumber, size.int64Value > 0 else {
                        throw CLIError("Cannot replace a backup when the source database is missing or empty.")
                    }
                }
                let temporary = try Self.temporaryFile(beside: path)
                defer { _ = unlink(temporary) }
                try await writeBackup(config, to: temporary, verify: signature.verify)
                try Self.checkDestination(path, source: config.databasePath)
                guard rename(temporary, path) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } else {
                try Self.protectEmptyDestination(path)
                try await writeBackup(config, to: path, verify: signature.verify)
            }

            context.console.print("Backup written: \(signature.destination)")
            if signature.verify {
                context.console.print("Backup verified: \(signature.destination)")
            }
        }

        private func writeBackup(_ config: Config, to path: String, verify: Bool) async throws {
            let rivulet = try await ApplicationFactory.makePrepared(config: config)
            do {
                try await rivulet.storage.backup(to: path)
            } catch {
                try? await rivulet.shutdown()
                throw error
            }
            try await rivulet.shutdown()
            guard verify else { return }
            do {
                let problems = try await verifier.problems(at: path)
                if !problems.isEmpty {
                    throw StorageError.databaseCorrupt(details: problems)
                }
            } catch StorageError.databaseCorrupt(let details) {
                throw CLIError("Backup verification failed: " + details.joined(separator: " | "))
            }
        }

        /// SQLite accepts an existing empty file, whose mode is unaffected by the process umask.
        private static func protectEmptyDestination(_ path: String) throws {
            let descriptor = open(path, O_WRONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else {
                if errno == ENOENT { return }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { _ = close(descriptor) }
            var info = stat()
            guard fstat(descriptor, &info) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard info.st_size == 0 else { return }
            guard info.st_nlink == 1 else {
                throw CLIError("Choose a backup destination without hard links.")
            }
            guard fchmod(descriptor, 0o600) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        /// Keep the temporary file on the destination filesystem for atomic rename.
        private static func temporaryFile(beside path: String) throws -> String {
            let parent = path.lastIndex(of: "/").map { String(path[...$0]) } ?? "./"
            var template = Array((parent + ".rivulet-backup-XXXXXX").utf8CString)
            let descriptor = mkstemp(&template)
            guard descriptor >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            _ = close(descriptor)
            return String(decoding: template.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }

        /// A stale journal could be replayed against the new snapshot.
        private static func checkDestination(_ path: String, source: String) throws {
            let files = FileManager.default
            if let attributes = try? files.attributesOfItem(atPath: path),
               attributes[.type] as? FileAttributeType != .typeRegular {
                throw CLIError("The backup destination must be a regular file.")
            }
            for suffix in ["-wal", "-shm", "-journal"] where files.fileExists(atPath: path + suffix) {
                throw CLIError("The backup destination has SQLite sidecar files. Choose a fresh path.")
            }
            let database = URL(fileURLWithPath: source).resolvingSymlinksInPath().path
            let destination = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            let target = fileIdentity(at: destination)
            for suffix in ["", "-wal", "-shm", "-journal"] {
                let live = database + suffix
                if live == destination || (target != nil && target == fileIdentity(at: live)) {
                    throw CLIError("The backup destination must be separate from the live database files.")
                }
            }
        }

        // A bind mount or a hard link can give the same file two distinct absolute paths.
        private struct FileIdentity: Equatable {
            let device: UInt64
            let inode: UInt64
        }

        private static func fileIdentity(at path: String) -> FileIdentity? {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let device = attributes[.systemNumber] as? NSNumber,
                  let inode = attributes[.systemFileNumber] as? NSNumber else { return nil }
            return FileIdentity(device: device.uint64Value, inode: inode.uint64Value)
        }
    }
}
