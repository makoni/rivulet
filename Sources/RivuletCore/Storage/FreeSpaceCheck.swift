import Foundation

/// Checks room for `VACUUM INTO` in the destination directory, using the current
/// directory for a bare filename. The estimate includes the source WAL because
/// uncheckpointed changes also enter the snapshot. Exactly enough space is accepted.
/// If available space cannot be determined, the command refuses the backup.
public struct FreeSpaceCheck: Sendable {
    /// Multiplier for the combined byte size of the source database and its WAL.
    public static let factor: Int64 = 2

    private let space: any FileSystemSpace

    /// Builds the check around the filesystem it reads.
    /// - Parameter space: The filesystem the sizes and the room are read through, so a test
    /// answers the numbers it names instead of the numbers of the machine.
    public init(space: any FileSystemSpace) {
        self.space = space
    }

    /// The bytes the copy is expected to need.
    ///
    /// - Parameter sourcePath: The database file the run copies.
    /// - Returns: The bytes the main file and the `-wal` beside it hold, as read, times the
    /// factor. A size the filesystem cannot read counts as nothing, because a source that is not
    /// there has nothing to copy.
    public func estimate(sourcePath: String) -> Int64 {
        let main = space.size(of: sourcePath) ?? 0
        let wal = space.size(of: sourcePath + "-wal") ?? 0
        return (main + wal) * Self.factor
    }

    /// The refusal the run reports, or nothing when the room is enough.
    ///
    /// - Parameters:
    /// - sourcePath: The database file the run copies.
    /// - destinationPath: The path the copy is written to; the directory it names is the
    /// filesystem read.
    /// - Returns: The error the run reports, or `nil` when the copy fits.
    public func refusal(sourcePath: String, destinationPath: String) -> StorageError? {
        let needed = estimate(sourcePath: sourcePath)
        let directory = (destinationPath as NSString).deletingLastPathComponent
        let reported = directory.isEmpty ? "." : directory
        guard let room = space.freeSpace(at: reported) else {
            return StorageError.freeSpaceUnreadable(directory: reported)
        }
        return room < needed ? StorageError.notEnoughSpace(needed: needed, available: room) : nil
    }
}
