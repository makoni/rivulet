import Foundation

/// What the pool runs for one job: the seam a test drives instead of the worker.
///
/// The scheduler runs the non-forced refresh path, as in Miniflux's worker pool.
public protocol JobRunner: Sendable {
    /// Runs one job as the worker does: the refresh path without the forced flag.
    func run(job: RefreshJob) async throws
}