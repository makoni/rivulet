// The port's own command: Miniflux's CLI dispatches by flags and has no backup command, so the
// shape of its argument and the wording of its line are recorded in `docs/parity.md`; what is
// ported is the storage helper stage 1 landed.

import ConsoleKit
import Foundation
import RivuletCore

extension RivuletCLI {
    /// `rivulet backup <destination>` — a point-in-time copy, then exit. The copy is the snapshot
    /// `VACUUM INTO` writes: a self-contained database carrying the content the source had at the
    /// run, compacted, while the source stays writable. The destination is used as it was given, so
    /// a relative value means the process's working directory rather than the data directory; the
    /// command does not build the directory the storage layer needs, because a run that wrote
    /// nothing has to say so rather than build a path around itself. A destination that already
    /// holds something is refused and left as it was — the port does not overwrite a previous
    /// backup, and SQLite's refusal is reported as the run failing — unless `--force` names the
    /// destination as one the run may replace. The migrations run when `RUN_MIGRATIONS` is on, as
    /// the other commands have them gated. The run checks the room at its start, before it writes:
    /// the estimate is the bytes the source holds as the filesystem reads them, times the factor
    /// `docs/plan/stage-1-storage.md` documents for `VACUUM INTO`, and the room is read at the
    /// directory the destination is in. A run that cannot hold the copy reports it and writes
    /// nothing, which is the failure the CLI reads as the exit code. The rule is the port's own,
    /// recorded in `docs/parity.md`; `vacuum` is not checked, because it rebuilds the file it
    /// already holds rather than writing a copy beside it. `--force` is the port's own rule as
    /// well: it lets the run replace what the destination holds instead of refusing it, so the
    /// destination is read as the filesystem reads it rather than as a database the run can open.
    /// The space check and any pending migrations run before replacement. The destination
    /// cannot be the live database or its journal files. The flag does not build the directory the storage
    /// layer needs, and it does not change what the source is left as. `--verify` is the port's own
    /// rule too: the run reads the copy it wrote through the check seam, after the write, and
    /// reports what the check observed as the failure. The copy is left as written, because the
    /// runbook restores another backup rather than repairing a file the check named. The flag does
    /// not change the room check, and the run calls the check nothing without it.
    struct Backup: AsyncCommand {
        struct Signature: CommandSignature {
            @Argument(name: "destination", help: "Path the copy is written to")
            var destination: String

            @Flag(name: "force", help: "Replace what the destination holds instead of refusing it")
            var force: Bool

            @Flag(name: "verify", help: "Check the copy the run wrote, through its own connection")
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

            try checkRoom(config, destination: signature.destination)

            try Self.checkDestination(signature.destination, source: config.databasePath)
            let rivulet = try await ApplicationFactory.makePrepared(config: config)
            try await writeBackup(rivulet, destination: signature.destination, force: signature.force)

            // Without the flag the run calls the check nothing, so the copy is all it reports. With
            // it the check reads the file at the path as the run read it, through a connection of
            // its own, because the connection the run wrote the copy through cannot answer for it.
            let problems = signature.verify ? try await verifier.problems(at: signature.destination) : []

            // The failure the check observed leaves through the gate, so the app the command opened
            // is shut down before it does, as the write's storage error is. The copy is left as
            // written: the runbook restores another backup rather than repairing a file a check
            // named, so a run that reports a failing check does not remove what it read.
            try await rivulet.shutdown()
            if !problems.isEmpty {
                throw StorageError.databaseCorrupt(details: problems)
            }

            context.console.print("Backup written: \(signature.destination)")
            if signature.verify {
                context.console.print("Backup verified: \(signature.destination)")
            }
        }

        /// Reads the room at the destination before anything is written, and reports the refusal.
        private func checkRoom(_ config: Config, destination: String) throws {
            // The check is the start of the run: it reads before anything is written, so a run that
            // cannot hold the copy reports it and leaves nothing behind rather than writing and
            // failing.
            if let refusal = FreeSpaceCheck(space: space)
                .refusal(sourcePath: config.databasePath, destinationPath: destination) {
                throw refusal
            }
        }

        /// Protect the live SQLite files before opening or migrating the source.
        private static func checkDestination(_ path: String, source: String) throws {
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

        /// Replace a previous copy only after the source has passed migration.
        private func writeBackup(_ rivulet: RivuletApplication, destination: String, force: Bool) async throws {
            do {
                if force {
                    // Opening the source may have created the database or its WAL.
                    try Self.checkDestination(destination, source: rivulet.storage.path)
                    try Self.replaceDestination(at: destination)
                }
                try await rivulet.storage.backup(to: destination)
            } catch {
                try? await rivulet.shutdown()
                throw error
            }
        }

        /// Replaces the file the destination names, which is what a run without `--force` refuses.
        /// The path is read as the filesystem reads it, so the run replaces a file and nothing
        /// else: a directory at the destination is reported rather than deleted, a path whose
        /// attributes cannot be read is not read as a file, so nothing is removed there, and a
        /// symlink reads as the type its target has, so the link itself is removed. An empty file
        /// is replaced here and reused without the flag, which leaves the same path with the same
        /// content either way, so no pin tells the two apart.
        private static func replaceDestination(at path: String) throws {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            if attributes?[.type] as? FileAttributeType == .typeRegular {
                try FileManager.default.removeItem(atPath: path)
            }
        }
    }
}
