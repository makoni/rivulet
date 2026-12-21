// SPDX-FileCopyrightText: Copyright The Miniflux Authors. All rights reserved.
// SPDX-License-Identifier: Apache-2.0
// Ported from Miniflux internal/reader/icon/checker.go (`UpdateOrCreateFeedIcon` and
// `CreateFeedIconIfMissing`) (Apache-2.0); adapted for Swift/SQLite.

/// Discover the candidate without a database checkout. Link it in the same transaction
/// as the entries. A failed search or an unsupported image leaves the current icon alone.
enum IconChecker {
    static func candidate(_ finder: IconFinder, hasIcon: Bool, forceRefresh: Bool) async -> IconCandidate? {
        guard forceRefresh || !hasIcon else { return nil }
        return try? await finder.find()
    }

    // A database failure can roll back the enclosing transaction. Propagate it before
    // any subsequent statement can stamp the feed in autocommit mode.
    static func store(_ candidate: IconCandidate, feedID: Int, icons: IconRepository) async throws {
        let icon = try await icons.insert(hash: candidate.hash, mimeType: candidate.mimeType,
            content: candidate.content)
        try await icons.link(feedID: feedID, iconID: icon.requireID())
    }
}
