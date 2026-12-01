// Ported from Go TestQuote (`/usr/lib/go/src/strconv/quote_test.go`, `quotetests`, the `out`
// column; BSD-3-Clause); adapted for Swift. The row `"abc\xffdef"` is not ported: its input carries
// an invalid UTF-8 byte, which a Swift `String` cannot hold.

import Testing
import RivuletCore

/// `strconv.Quote` — the Go string literal `%q` writes.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the short forms for
/// the seven runes that have them; the quote, read by an extra row because Go's table has none, and
/// the backslash; `\x` plus two lowercase hex digits
/// for the runes below the space and for the delete; `\u` plus four lowercase hex digits for a rune
/// below U+10000 and `\U` plus eight for one above it; the printable runes written as they are, which
/// a write that escaped everything fails, and the non-printable ones, which a write that escaped
/// nothing fails — the U+00A0 and U+2000 rows are the ones that read the `IsPrint` categories, since
/// they are graphic but not printable; the ASCII space, which `IsPrint` accepts although it is a
/// separator; and the categories Go's table rows do not reach — the initial and final punctuation and
/// the spacing marks, which a category list without them escapes, and the format characters and an
/// unassigned rune, which a list that accepted every assigned rune writes as they are. What these
/// pins cannot fail on: the reference's invalid-byte row, which is the only unported table row and
/// which a Swift `String` cannot carry.
@Suite struct GoQuoteTests {
    /// The rows of Go's own table, with the invalid-UTF-8 row left out as the header says.
    private static let table: [(input: String, output: String)] = [
        ("\u{07}\u{08}\u{0C}\u{0D}\u{0A}\u{09}\u{0B}", "\"\\a\\b\\f\\r\\n\\t\\v\""),
        ("\\", "\"\\\\\""),
        ("\u{263A}", "\"\u{263A}\""),
        ("\u{10FFFF}", "\"\\U0010ffff\""),
        ("\u{04}", "\"\\x04\""),
        ("!\u{00A0}!\u{2000}!\u{3000}!", "\"!\\u00a0!\\u2000!\\u3000!\""),
        ("\u{7F}", "\"\\x7f\""),
    ]

    @Test func everyTableRowQuotesAsGoQuotesIt() {
        for row in Self.table {
            #expect(GoQuote.quote(row.input) == row.output, "Go's output for its own input \(row.input)")
        }
    }

    /// Rows beyond Go's table, with the output `strconv.Quote` gives for them: the double quote, which
    /// Go's table has no row for although it is printable and still escaped; the punctuation and mark
    /// categories Go's table does not reach — the initial and final quotes (Pi, Pf) and a spacing mark
    /// (Mc) are printable — and the format characters (Cf) and an unassigned rune, which are not.
    @Test func everyPrintableCategoryIsWrittenAsItIsAndTheFormatRunesAreEscaped() {
        #expect(GoQuote.quote("say \"hi\"") == "\"say \\\"hi\\\"\"")
        #expect(GoQuote.quote("\u{00AB}a\u{00BB}") == "\"\u{00AB}a\u{00BB}\"")
        #expect(GoQuote.quote("\u{201C}x\u{201D}") == "\"\u{201C}x\u{201D}\"")
        #expect(GoQuote.quote("\u{0915}\u{0903}") == "\"\u{0915}\u{0903}\"")
        #expect(GoQuote.quote("\u{1F600}") == "\"\u{1F600}\"")
        #expect(GoQuote.quote("\u{00AD}\u{200B}") == "\"\\u00ad\\u200b\"")
        #expect(GoQuote.quote("\u{0378}") == "\"\\u0378\"")
        #expect(GoQuote.quote("\u{E0001}") == "\"\\U000e0001\"")
    }

    @Test func theASCIISeventhBitIsTheControlRuneThatGetsTheShortHexForm() {
        // `IsPrint` accepts the categories L, M, N, P, S and the ASCII space, and no other
        // separator, so the U+00A0 row above is escaped while the ASCII space is written as it is.
        #expect(GoQuote.quote(" ! ") == "\" ! \"")
    }
}
