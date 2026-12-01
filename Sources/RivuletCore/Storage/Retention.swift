// Ported from Miniflux internal/cli/cleanup_tasks.go and
// internal/storage/entry.go (ArchiveEntries) (Apache-2.0); adapted for Swift/SQLite.
import Foundation

/// Daily cleanup of archived entries (reference `runCleanupTasks`).
///
/// Archives all users' old entries in two passes — read first, then unread,
/// each in its own write transaction — mirroring the reference, which runs the
/// two `ArchiveEntries` calls back to back (retention is not scoped to one
/// user). Age is keyed on `created_at`, not `published_at`; starred entries
/// are always kept. The age a pass applies is the policy's global value, except
/// for a feed that carries its own: a feed's own age replaces the global one for
/// its entries, which the reference cannot do because it has no per-feed age.
public struct Retention: Sendable {
    /// The ages and batch size applied by ``run(on:now:)``; a feed's own value
    /// wins over them for that feed's entries.
    public let policy: RetentionPolicy

    /// Creates a retention driver.
    /// - Parameter policy: Ages and batch size; the reference defaults apply
    ///   when omitted.
    public init(policy: RetentionPolicy = .default) {
        self.policy = policy
    }

    /// Runs the daily cleanup.
    ///
    /// A non-positive `batchSize` archives nothing (reference guard `limit <= 0`). Both passes run
    /// whatever the sign of the global ages: where the reference skips a status for a negative age
    /// (`interval < 0`), here a negative global age means never for a feed with no value of its own,
    /// while a feed with a value of its own is still cleaned. A zero age clamps to one day (reference
    /// `max(days, 1)`), for the global age and for a feed's own.
    ///
    /// - Parameters:
    ///   - storage: The storage to clean.
    ///   - now: The current Unix seconds; the process clock applies when
    ///     omitted (tests pass a fixed value).
    /// - Returns: The number of archived entries per status.
    /// - Throws: The error of a failed archive transaction; an earlier pass that
    ///   committed keeps what it archived.
    public func run(
        on storage: SQLiteStorage,
        now: Int = Int(Date.now.timeIntervalSince1970)
    ) async throws -> (read: Int, unread: Int) {
        var archived = (read: 0, unread: 0)
        guard policy.batchSize > 0 else {
            return archived
        }
        archived.read = try await storage.withTransaction {
            try await EntryRepository($0).archive(
                status: .read,
                now: now,
                defaultAgeDays: policy.readEntryAgeDays,
                limit: policy.batchSize
            )
        }
        archived.unread = try await storage.withTransaction {
            try await EntryRepository($0).archive(
                status: .unread,
                now: now,
                defaultAgeDays: policy.unreadEntryAgeDays,
                limit: policy.batchSize
            )
        }
        return archived
    }
}
