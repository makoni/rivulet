import Testing
@testable import RivuletCore

/// Translation of user search text into FTS5 `MATCH` expressions.
///
/// The integration suite (``EntrySearchTests``) pins the observable matching
/// behaviour; these unit tests pin the translation itself, which is the seam
/// that keeps FTS5 syntax out of user input.
@Suite struct EntrySearchExpressionTests {
    @Test func bareWordsBecomeQuotedTermsJoinedByAnd() {
        #expect(EntryQuery.ftsExpression(for: "swift vapor") == "\"swift\" AND \"vapor\"")
        #expect(EntryQuery.ftsExpression(for: "  swift \n vapor  ") == "\"swift\" AND \"vapor\"")
    }

    @Test func doubleQuotesGroupAPhrase() {
        #expect(
            EntryQuery.ftsExpression(for: "\"server side\" rendering")
                == "\"server side\" AND \"rendering\""
        )
        #expect(EntryQuery.ftsExpression(for: "\"server side\"") == "\"server side\"")
    }

    @Test func orLinksTermsIntoOneGroup() {
        #expect(EntryQuery.ftsExpression(for: "cat or dog") == "(\"cat\" OR \"dog\")")
        // The operator is read in any case; the case of the words is kept.
        #expect(EntryQuery.ftsExpression(for: "CAT OR dog") == "(\"CAT\" OR \"dog\")")
    }

    @Test func orBindsTighterThanTheImplicitAnd() {
        #expect(EntryQuery.ftsExpression(for: "a b or c") == "\"a\" AND (\"b\" OR \"c\")")
    }

    @Test func severalOrsJoinOneGroup() {
        #expect(EntryQuery.ftsExpression(for: "a or b or c") == "(\"a\" OR \"b\" OR \"c\")")
    }

    @Test func aDashBeforeATermNegatesIt() {
        #expect(EntryQuery.ftsExpression(for: "cat -dog") == "\"cat\" NOT \"dog\"")
        #expect(EntryQuery.ftsExpression(for: "a b -c -d") == "(\"a\" AND \"b\") NOT \"c\" NOT \"d\"")
        // A "-" immediately before an opening quote negates that phrase.
        #expect(EntryQuery.ftsExpression(for: "cat -\"hot dog\"") == "\"cat\" NOT \"hot dog\"")
    }

    @Test func aDashInsideAWordIsPartOfTheWord() {
        #expect(EntryQuery.ftsExpression(for: "e-mail") == "\"e-mail\"")
    }

    @Test func anOrWithNothingToLinkAndALoneDashAreIgnored() {
        #expect(EntryQuery.ftsExpression(for: "or cat") == "\"cat\"")
        #expect(EntryQuery.ftsExpression(for: "cat or") == "\"cat\"")
        // The first "or" has nothing to link, the second links "cat" and "dog".
        #expect(EntryQuery.ftsExpression(for: "cat or or dog") == "(\"cat\" OR \"dog\")")
        #expect(EntryQuery.ftsExpression(for: "-") == nil)
        #expect(EntryQuery.ftsExpression(for: "cat -") == "\"cat\"")
    }

    @Test func anExclusionOnlyQueryAnswersNoExpressionButAnExclusion() {
        // FTS5 has no unary NOT, so a query with negated terms and no positive
        // term is not a MATCH expression; it becomes the exclusion list.
        #expect(EntryQuery.ftsExpression(for: "-cat") == nil)
        #expect(EntryQuery.ftsExclusion(for: "-cat") == "\"cat\"")
        #expect(EntryQuery.ftsExclusion(for: "-cat -dog") == "\"cat\" OR \"dog\"")
        // A query with a positive term has no exclusion, and a query with no
        // term at all has none either.
        #expect(EntryQuery.ftsExclusion(for: "cat -dog") == nil)
        #expect(EntryQuery.ftsExclusion(for: "cat") == nil)
        #expect(EntryQuery.ftsExclusion(for: "") == nil)
        #expect(EntryQuery.ftsExclusion(for: "   ") == nil)
        #expect(EntryQuery.ftsExclusion(for: "-") == nil)
        #expect(EntryQuery.ftsExclusion(for: "\"") == nil)
    }

    @Test func ftsSyntaxIsTreatedAsText() {
        // Updated for issue #100: "or" and a "-" at the start of a term are the
        // websearch_to_tsquery operators the reference reads, so the input is no
        // longer searched as text word for word. Here the "or" links "AND" and
        // "NOT" into one group, "NEAR" and "*" stay words and "foo" is negated;
        // the FTS5 syntax outside those two operators is still text.
        #expect(
            EntryQuery.ftsExpression(for: "AND OR NOT NEAR -foo *")
                == "((\"AND\" OR \"NOT\") AND \"NEAR\" AND \"*\") NOT \"foo\""
        )
    }

    @Test func inputWithoutSearchableTermsProducesNil() {
        #expect(EntryQuery.ftsExpression(for: "") == nil)
        #expect(EntryQuery.ftsExpression(for: "   ") == nil)
        #expect(EntryQuery.ftsExpression(for: "\"") == nil)
        #expect(EntryQuery.ftsExpression(for: "\"\"") == nil)
    }
}
