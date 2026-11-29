import Testing
@testable import RivuletCore

/// Translation of user search text into the FTS5 reading of the query.
///
/// The integration suite (``EntrySearchTests``) pins the observable matching
/// behaviour; these unit tests pin the translation itself, which is the seam
/// that keeps FTS5 syntax out of user input.
@Suite struct EntrySearchExpressionTests {
    @Test func bareWordsBecomeQuotedTermsJoinedByAnd() {
        #expect(EntryQuery.ftsSearch(for: "swift vapor") == .match("\"swift\" AND \"vapor\""))
        #expect(EntryQuery.ftsSearch(for: "  swift \n vapor  ") == .match("\"swift\" AND \"vapor\""))
    }

    @Test func doubleQuotesGroupAPhrase() {
        #expect(
            EntryQuery.ftsSearch(for: "\"server side\" rendering")
                == .match("\"server side\" AND \"rendering\"")
        )
        #expect(EntryQuery.ftsSearch(for: "\"server side\"") == .match("\"server side\""))
    }

    @Test func orSeparatesTheQueryIntoGroups() {
        // OR binds loosest: the query is an OR of AND-groups.
        #expect(EntryQuery.ftsSearch(for: "cat or dog") == .match("\"cat\" OR \"dog\""))
        // The operator is read in any case; the case of the words is kept.
        #expect(EntryQuery.ftsSearch(for: "CAT OR dog") == .match("\"CAT\" OR \"dog\""))
        #expect(EntryQuery.ftsSearch(for: "a or b or c") == .match("\"a\" OR \"b\" OR \"c\""))
    }

    @Test func orBindsLooserThanTheImplicitAnd() {
        // PostgreSQL reads OR as the loosest operator (tsearch_op_priority:
        // NOT 4, phrase 3, AND 2, OR 1), so the implicit AND of `a b` is read
        // before the OR, not inside it.
        #expect(EntryQuery.ftsSearch(for: "a b or c") == .match("(\"a\" AND \"b\") OR \"c\""))
        // The documentation example of `websearch_to_tsquery`, the same reading.
        #expect(
            EntryQuery.ftsSearch(for: "\"fat rat\" or cat dog")
                == .match("\"fat rat\" OR (\"cat\" AND \"dog\")")
        )
    }

    @Test func aDashBeforeATermNegatesIt() {
        #expect(EntryQuery.ftsSearch(for: "cat -dog") == .match("\"cat\" NOT \"dog\""))
        #expect(EntryQuery.ftsSearch(for: "a b -c -d") == .match("\"a\" AND \"b\" NOT \"c\" NOT \"d\""))
        // A "-" immediately before an opening quote negates that phrase.
        #expect(EntryQuery.ftsSearch(for: "cat -\"hot dog\"") == .match("\"cat\" NOT \"hot dog\""))
        // A negated term is an operand of the OR like any other term, so it stays
        // inside its own group.
        #expect(EntryQuery.ftsSearch(for: "a -b or c") == .match("(\"a\" NOT \"b\") OR \"c\""))
    }

    @Test func aDashInsideAWordIsPartOfTheWord() {
        #expect(EntryQuery.ftsSearch(for: "e-mail") == .match("\"e-mail\""))
    }

    @Test func anOrOutsideTheTwoOperandsIsAnOrdinaryWord() {
        // "or" is the operator only when an operand precedes it and another follows
        // it, so an unflanked "or" is a word, and the second "or" of "cat or or
        // dog" is the operand the first one links to.
        #expect(EntryQuery.ftsSearch(for: "or cat") == .match("\"or\" AND \"cat\""))
        #expect(EntryQuery.ftsSearch(for: "cat or") == .match("\"cat\" AND \"or\""))
        #expect(EntryQuery.ftsSearch(for: "cat or or dog") == .match("\"cat\" OR (\"or\" AND \"dog\")"))
    }

    @Test func aGroupOfNegatedTermsOnlyIsAnsweredAsAnExclusion() {
        // FTS5 has no unary NOT, so a group with no positive term cannot be a
        // MATCH expression; the listing reads such a group as "every entry that
        // does not contain any of its terms", through a subquery, unranked.
        #expect(EntryQuery.ftsSearch(for: "-cat") == .anyOf(including: nil, excluding: ["\"cat\""]))
        #expect(
            EntryQuery.ftsSearch(for: "-cat -dog")
                == .anyOf(including: nil, excluding: ["\"cat\" OR \"dog\""])
        )
        // The positive half is the rule-1 expression of the groups that have a
        // positive term, or nil when none has.
        #expect(EntryQuery.ftsSearch(for: "a or -b") == .anyOf(including: "\"a\"", excluding: ["\"b\""]))
        #expect(
            EntryQuery.ftsSearch(for: "-a or -b")
                == .anyOf(including: nil, excluding: ["\"a\"", "\"b\""])
        )
        // One group per entry of `excluding`, its terms joined with ` OR `.
        #expect(
            EntryQuery.ftsSearch(for: "a b or -c")
                == .anyOf(including: "\"a\" AND \"b\"", excluding: ["\"c\""])
        )
    }

    @Test func ftsSyntaxIsTreatedAsText() {
        // Recomputed for the corrected precedence, which is what changed here:
        // "AND", "NOT", "NEAR" and "*" are words, not FTS5 syntax, so the input is
        // read as the groups the operators split it into. "OR" follows the word
        // "AND" and precedes the word "NOT", so it is the operator, and the query
        // is the group "AND" OR the group "NOT" AND "NEAR" AND "*" NOT "foo".
        #expect(
            EntryQuery.ftsSearch(for: "AND OR NOT NEAR -foo *")
                == .match("\"AND\" OR (\"NOT\" AND \"NEAR\" AND \"*\" NOT \"foo\")")
        )
    }

    @Test func inputWithoutSearchableTermsMatchesNothing() {
        #expect(EntryQuery.ftsSearch(for: "") == .nothing)
        #expect(EntryQuery.ftsSearch(for: "   ") == .nothing)
        #expect(EntryQuery.ftsSearch(for: "\"") == .nothing)
        #expect(EntryQuery.ftsSearch(for: "\"\"") == .nothing)
        #expect(EntryQuery.ftsSearch(for: "-") == .nothing)
        // A lone "-" is ignored, so the term before it stands on its own.
        #expect(EntryQuery.ftsSearch(for: "cat -") == .match("\"cat\""))
    }
}
