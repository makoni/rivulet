// Ported from Go's `time.Time` JSON write (`time.RFC3339Nano`, which `encoding/json` uses for a
// time value; Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// A time as `encoding/json` writes a `time.Time`, which is `time.RFC3339Nano`: the second, then the
/// fraction of the second with its trailing zeros removed — no separator at all when the fraction is
/// zero — and the zone as `Z`. Microsecond precision, because PostgreSQL's `now()` has microseconds,
/// and the second count is read to the nearest microsecond because a `Double` is not exact. The
/// reference writes it in the user's timezone; the accounts this port serves are the reference's
/// default `UTC`, so `Z` is the zone here.
public enum GoTime {
    /// The UTC time in the shape `encoding/json` writes it for a `time.Time`.
    public static func format(_ date: Date) -> String {
        let total = Int((date.timeIntervalSince1970 * 1_000_000).rounded())
        // The remainder keeps the sign of the dividend, so the split is done through a non-negative
        // fraction: a time before 1970 answers the second before it, not the second toward zero.
        let fraction = ((total % 1_000_000) + 1_000_000) % 1_000_000
        let seconds = (total - fraction) / 1_000_000

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let second = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))

        guard fraction != 0 else { return second + "Z" }
        var digits = String(format: "%06d", fraction)
        while digits.hasSuffix("0") { digits.removeLast() }
        return second + "." + digits + "Z"
    }

    /// The same shape written for a whole second, which is what the feed and entry rows hold for
    /// their clock fields: a second count and not a timestamp with microseconds, so the fraction is
    /// always zero and there is no separator at all.
    public static func format(seconds: Int) -> String {
        Self.format(Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}
