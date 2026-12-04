// Ported from Miniflux internal/reader/readability/readability.go (Apache-2.0); adapted for
// Swift/SQLite.

import SwiftSoup

/// `candidateList`: the scored candidates, keyed by element, kept in the order they were first
/// scored.
///
/// The reference keys its map by node pointer, and Go walks a map in random order, so the reference's
/// iteration order is not fixed; this port keeps the order in which the candidates were first scored,
/// so `Readability.topCandidate` answers the first candidate of the highest score, which is the
/// port's deliberate difference for a tie, said in its DocC.
struct ReadabilityCandidates {
    /// The stored candidates, in the order they were first stored.
    private(set) var ordered: [ReadabilityCandidate]

    /// `candidateList` itself: the position of each element in `ordered`.
    private var index: [ObjectIdentifier: Int]

    /// An empty list.
    init() {
        ordered = []
        index = [:]
    }

    /// `candidates[node]`: the candidate stored for `element`, and nothing when there is none.
    subscript(element: Element) -> ReadabilityCandidate? {
        index[ObjectIdentifier(element)].map { ordered[$0] }
    }

    /// The stored candidate for `element`, or `scoreNode(element)` stored as the new one.
    mutating func candidate(for element: Element) -> ReadabilityCandidate {
        if let stored = self[element] {
            return stored
        }
        let candidate = ReadabilityScoring.scoreNode(element)
        index[ObjectIdentifier(element)] = ordered.count
        ordered.append(candidate)
        return candidate
    }

    /// Whether no candidate has been stored.
    var isEmpty: Bool { ordered.isEmpty }
}
