// Ported from Miniflux internal/storage/entry_query_builder.go (Apache-2.0);
// adapted for Swift/SQLite.
import Foundation

/// One term the scanner reads from the search text: its text, whether a `-` at
/// its start negates it, and whether it is the `or` operator (issue #100).
private struct SearchTerm {
    var text: String
    var isNegated: Bool
    /// The term is the `or` operator, which only a bare word — a term with no
    /// quotes in it — can be.
    var isOrOperator: Bool
}

extension EntryQuery {
    /// Translates `search` into an FTS5 `MATCH` expression, or `nil` when the
    /// input has no positive term.
    ///
    /// The positive terms are the groups joined with ` AND ` (issue #100): a
    /// group of one term is its string, a group of several — linked by `or` —
    /// is the group in parentheses. When there are negated terms, each is
    /// appended as ` NOT "term"`, and a positive part of more than one group is
    /// wrapped in parentheses first. A query of negated terms and no positive
    /// term cannot be a `MATCH` expression (FTS5 has no unary NOT); see
    /// ``ftsExclusion(for:)``. Every term is written as an FTS5 string, so FTS5
    /// syntax outside the two `websearch_to_tsquery` operators is searched as
    /// text and a malformed query can never make SQLite fail.
    static func ftsExpression(for search: String) -> String? {
        let terms = scanSearchTerms(for: search)
        let groups = positiveGroups(from: terms)
        guard !groups.isEmpty else { return nil }
        let negated = terms.filter(\.isNegated)
        guard !negated.isEmpty else { return writeGroups(groups) }

        var expression = writeGroups(groups)
        if groups.count > 1 { expression = "(\(expression))" }
        for term in negated { expression += " NOT \(writeTerm(term.text))" }
        return expression
    }

    /// Answers the terms of an exclusion-only query — negated terms with no
    /// positive term — joined with ` OR `, or `nil` for any other query (rule 6
    /// of issue #100). Such a query cannot be a `MATCH` expression, so the
    /// listing reads it as "every entry that does not contain any of these".
    static func ftsExclusion(for search: String) -> String? {
        let terms = scanSearchTerms(for: search)
        let negated = terms.filter(\.isNegated)
        guard !negated.isEmpty else { return nil }
        guard !terms.contains(where: { !$0.isNegated && !$0.isOrOperator }) else { return nil }
        return negated.map { writeTerm($0.text) }.joined(separator: " OR ")
    }

    /// Reads the search text into terms (rules 1 and 2 of issue #100): `"`
    /// toggles a phrase, whitespace outside quotes separates terms, a term that
    /// starts with `-` is negated, a `-` before an opening quote negates that
    /// phrase, and a lone `-` is ignored.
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
                    isOrOperator: !negated && !hadQuote && text.lowercased() == "or"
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

    /// Groups the positive terms as `or` links them (rule 3 of issue #100). The
    /// operator joins the term before it and the term after it into one group;
    /// an `or` at the start, at the end, beside another `or` or beside a
    /// negated term is ignored, and `or` binds tighter than the implicit `AND`.
    private static func positiveGroups(from terms: [SearchTerm]) -> [[String]] {
        var groups: [[String]] = []
        var pendingLink = false
        var sawPositiveTerm = false

        for index in terms.indices {
            let term = terms[index]
            if term.isOrOperator {
                let next = index + 1 < terms.count ? terms[index + 1] : nil
                if sawPositiveTerm && !pendingLink
                    && next != nil && !next!.isNegated && !next!.isOrOperator {
                    pendingLink = true
                }
            } else if term.isNegated {
                pendingLink = false
                sawPositiveTerm = false
            } else if pendingLink {
                groups[groups.count - 1].append(term.text)
                pendingLink = false
            } else {
                groups.append([term.text])
                sawPositiveTerm = true
            }
        }
        return groups
    }

    /// Writes the groups as rule 5: each group joined with ` AND `, a group of
    /// several terms in parentheses.
    private static func writeGroups(_ groups: [[String]]) -> String {
        groups.map { group in
            group.count == 1
                ? writeTerm(group[0])
                : "(\(group.map(writeTerm).joined(separator: " OR ")))"
        }.joined(separator: " AND ")
    }

    /// Writes one term as an FTS5 string, doubling an inner quote (rule 4; the
    /// scanner keeps none because quotes toggle phrases).
    private static func writeTerm(_ text: String) -> String {
        "\"\(text.replacingOccurrences(of: "\"", with: "\"\""))\""
    }
}
