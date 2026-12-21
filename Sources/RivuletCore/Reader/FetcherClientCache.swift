import AsyncHTTPClient

/// Synchronous bookkeeping confined to the fetcher actor. Only idle clients are subject
/// to eviction. An expired client can still have borrowers while its replacement serves.
struct FetcherClientCache {
    final class Entry {
        let key: String
        let client: HTTPClient
        let expiresAt: ContinuousClock.Instant
        fileprivate var borrowers = 0

        init(key: String, client: HTTPClient, expiresAt: ContinuousClock.Instant) {
            self.key = key
            self.client = client
            self.expiresAt = expiresAt
        }
    }

    private var busy: [String: Entry] = [:]
    private var idle: [String: Entry] = [:]

    var idleCount: Int { idle.count }
    var keys: [String] { (Array(busy.keys) + idle.keys).sorted() }
    var loopCounts: [Int] {
        (Array(busy.values) + idle.values).map { Array($0.client.eventLoopGroup.makeIterator()).count }
    }

    mutating func checkout(key: String, now: ContinuousClock.Instant, make: () -> HTTPClient) -> Entry {
        let entry: Entry
        if let cached = busy[key], cached.expiresAt > now {
            // A previous, expired idle client can still await retirement on release.
            entry = cached
        } else if let cached = idle[key], cached.expiresAt > now {
            idle.removeValue(forKey: key)
            entry = cached
        } else {
            entry = Entry(key: key, client: make(), expiresAt: now + Fetcher.clientTTL)
        }
        busy[key] = entry
        entry.borrowers += 1
        return entry
    }

    /// Remove clients before awaiting any closes. The idle scan is bounded by the cache limit,
    /// even if a burst has hundreds of distinct hosts in use.
    mutating func release(_ entry: Entry, now: ContinuousClock.Instant) -> [HTTPClient] {
        entry.borrowers -= 1
        guard entry.borrowers == 0 else { return [] }

        let expired = idle.values.filter { $0.expiresAt <= now }
        var closing = expired.map(\.client)
        for old in expired { idle.removeValue(forKey: old.key) }

        if busy[entry.key] === entry { busy.removeValue(forKey: entry.key) }
        if entry.expiresAt <= now {
            closing.append(entry.client)
        } else {
            idle[entry.key] = entry
            if idle.count > Fetcher.maxCachedClients,
                let oldest = idle.values.min(by: { $0.expiresAt < $1.expiresAt }) {
                idle.removeValue(forKey: oldest.key)
                closing.append(oldest.client)
            }
        }
        return closing
    }

    mutating func drain() -> [HTTPClient] {
        precondition(busy.isEmpty)
        defer { idle.removeAll() }
        return idle.values.map(\.client)
    }
}
