// Ported from Miniflux internal/config/options.go (CLEANUP_* options) (Apache-2.0); adapted for
// Swift/SQLite.

/// The values `serve` runs the retention pass with: how often, and with which ages and batch size.
public struct CleanupOptions: Sendable, Equatable {
    /// How often the retention pass runs (`CLEANUP_FREQUENCY_HOURS`, default 24 hours).
    public let frequency: Duration

    /// The ages and the batch size the pass applies (`CLEANUP_ARCHIVE_READ_DAYS`,
    /// `CLEANUP_ARCHIVE_UNREAD_DAYS`, `CLEANUP_ARCHIVE_BATCH_SIZE`).
    public let retention: RetentionPolicy

    /// Creates the options.
    public init(frequency: Duration, retention: RetentionPolicy) {
        self.frequency = frequency
        self.retention = retention
    }

    /// Miniflux's defaults: every 24 hours, with the retention defaults.
    public static let defaults = CleanupOptions(frequency: .seconds(24 * 3600), retention: .default)
}
