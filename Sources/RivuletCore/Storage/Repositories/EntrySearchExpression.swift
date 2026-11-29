// Ported from Miniflux internal/storage/entry_query_builder.go (Apache-2.0);
// adapted for Swift/SQLite.
import Foundation

/// How the entry listing answers a search query, as the scanner reads it.
///
/// The reference reads the search text with PostgreSQL's `websearch_to_tsquery`,
/// whose precedence is `NOT` 4, phrase 3, `AND` 2, `OR` 1, so the query is an OR
/// of AND-groups (issue #100). FTS5 cannot read what the reference answers for a
/// group of negated terms, so the answer is shaped by whether every group has a
/// positive term; see ``FTSSearch/anyOf(including:excluding:)``.
enum FTSSearch: Equatable, Sendable {
    /// Every group has a positive term, so the whole query is one `MATCH`
    /// expression the listing reads through the FTS index, which ranks it.
    case match(String)
    /// At least one group is negation-only. `including` is the `MATCH`
    /// expression of the groups that have a positive term, `nil` when none has,
    /// and `excluding` has one expression per negation-only group, its terms
    /// joined with ` OR `. An entry matches when it answers `including`, or when
    /// for some entry of `excluding` it carries none of that group's terms. Such
    /// a query is read through subqueries and cannot be ranked.
    case anyOf(including: String?, excluding: [String])
    /// The input has no searchable term, so the query matches nothing.
    case nothing
}

extension EntryQuery {
    /// Translates `search` into the reading ``FTSSearch`` describes.
    ///
    /// Terms are the words and quoted phrases the scanner reads; `or` between two
    /// operands separates the AND-groups, and a `-` before a word or a phrase
    /// negates the term inside its group. Every term is written as an FTS5 string,
    /// so FTS5 syntax outside those two operators is searched as text and a
    /// malformed query can never make SQLite fail.
    static func ftsSearch(for search: String) -> FTSSearch {
        let groups = orGroups(from: scanSearchTerms(for: search))
        guard !groups.isEmpty else { return .nothing }

        let negationOnly = groups.filter(\.positiveTerms.isEmpty)
        guard negationOnly.isEmpty else {
            let positive = groups.filter { !$0.positiveTerms.isEmpty }
            return .anyOf(
                including: positive.isEmpty ? nil : writeGroups(positive),
                excluding: negationOnly.map { $0.negatedTerms.map(writeTerm).joined(separator: " OR ") }
            )
        }
        return .match(writeGroups(groups))
    }

    /// Reads the search text into terms: `"` toggles a phrase, whitespace outside
    /// quotes separates terms, a term that starts with `-` is negated, a `-`
    /// before an opening quote negates that phrase, and a lone `-` is ignored.
    private static func scanSearchTerms(for search: String) -> [SearchTerm] {
        var terms: [SearchTerm] = []
        var current = ""
        var negated = false
        var hadQuote = false
        var inQuotes = false

        func finishTerm() {
            let text = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                terms.append(SearchTerm(
                    text: text,
                    isNegated: negated,
                    isOrWord: !negated && !hadQuote && text.lowercased() == "or"
                ))
            }
            current = ""
            negated = false
            hadQuote = false
        }

        for character in search {
            if character == "\"" {
                hadQuote = true
                inQuotes.toggle()
            } else if character.isWhitespace && !inQuotes {
                finishTerm()
            } else if character == "-" && current.isEmpty && !inQuotes {
                negated = true
            } else {
                current.append(character)
            }
        }
        finishTerm()
        return terms
    }

    /// Splits the terms into the AND-groups the query is an OR of: a term that
    /// reads as `or` is the operator only when an operand precedes it and another
    /// operand follows it, and a negated term counts as an operand on either side.
    /// Any other `or` is an ordinary word and joins its group as a term.
    private static func orGroups(from terms: [SearchTerm]) -> [SearchGroup] {
        var groups: [SearchGroup] = []
        var group = SearchGroup()

        for index in terms.indices {
            let term = terms[index]
            if term.isOrWord && !group.isEmpty && index + 1 < terms.count {
                groups.append(group)
                group = SearchGroup()
            } else if term.isNegated {
                group.negatedTerms.append(term.text)
            } else {
                group.positiveTerms.append(term.text)
            }
        }
        if !group.isEmpty { groups.append(group) }
        return groups
    }

    /// Writes the groups as one expression: the groups joined with ` OR `, each
    /// group its positive terms joined with ` AND ` followed by ` NOT "term"` for
    /// each negated term. A group of more than one term is parenthesized when
    /// another group is joined with it, so the `OR` cannot bind inside it.
    private static func writeGroups(_ groups: [SearchGroup]) -> String {
        groups.map { group in
            var part = group.positiveTerms.map(writeTerm).joined(separator: " AND ")
            for term in group.negatedTerms { part += " NOT \(writeTerm(term))" }
            return groups.count > 1 && group.termCount > 1 ? "(\(part))" : part
        }.joined(separator: " OR ")
    }

    /// Writes one term as an FTS5 string, doubling an inner quote (the scanner
    /// keeps none because quotes toggle phrases).
    private static func writeTerm(_ text: String) -> String {
        "\"\(text.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}

/// One term the scanner reads from the search text: its text, whether a `-` at
/// its start negates it, and whether it is the bare word `or` — which only a term
/// with no quotes in it can be, and which is the operator only in its place.
private struct SearchTerm {
    var text: String
    var isNegated: Bool
    var isOrWord: Bool
}

/// One AND-group of the query: the positive terms and the negated terms the
/// scanner read into it, in the order it read them.
private struct SearchGroup {
    var positiveTerms: [String] = []
    var negatedTerms: [String] = []

    var isEmpty: Bool { positiveTerms.isEmpty && negatedTerms.isEmpty }

    /// Every term of the group, negated ones included, which is what decides
    /// whether the group is parenthesized.
    var termCount: Int { positiveTerms.count + negatedTerms.count }
}
