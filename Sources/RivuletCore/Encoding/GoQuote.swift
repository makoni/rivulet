// Ported from Go's `strconv.Quote` (`/usr/lib/go/src/strconv/quote.go`, `appendQuotedWith` and
// `appendEscapedRune`; BSD-3-Clause); adapted for Swift. `GoQuoteTests` ports Go's own table.

import Foundation

/// Go's `strconv.Quote`: the double-quoted Go string literal that `%q` writes.
///
/// The escape classes are the reference's: the quote and the backslash are always backslashed; the
/// seven control characters that have a short form keep them; every other rune `IsPrint` refuses is
/// written as `\x` plus two lowercase hex digits below the space and for the delete, as `\u` plus
/// four for a rune below U+10000, and as `\U` plus eight otherwise; the printable runes are written
/// as they are. `IsPrint` accepts the categories L, M, N, P, S and the ASCII space, and no other
/// separator — so U+00A0 and U+2000 are escaped. A Swift `String` always holds valid UTF-8, so the
/// reference's invalid-byte branch and its invalid-rune branch cannot arise here; the table row that
/// reads an invalid byte is not ported, as the test's header says.
public enum GoQuote {
    /// `strconv.Quote(s)` for `value`, with the surrounding quotes.
    public static func quote(_ value: String) -> String {
        var written = "\""
        for scalar in value.unicodeScalars {
            written += escapedRune(scalar)
        }
        return written + "\""
    }

    /// `appendEscapedRune` for one rune, as `quote` calls it: `ASCIIonly` and `graphicOnly` are the
    /// plain `Quote` values, both false.
    private static func escapedRune(_ scalar: Unicode.Scalar) -> String {
        if scalar == "\"" || scalar == "\\" {
            return "\\" + String(scalar)
        }
        if isPrint(scalar) {
            return String(scalar)
        }
        switch scalar {
        case "\u{07}": return "\\a"
        case "\u{08}": return "\\b"
        case "\u{0C}": return "\\f"
        case "\n": return "\\n"
        case "\r": return "\\r"
        case "\t": return "\\t"
        case "\u{0B}": return "\\v"
        default:
            if scalar.value < 0x20 || scalar.value == 0x7F {
                return "\\x" + String(format: "%02x", scalar.value)
            }
            if scalar.value < 0x10000 {
                return "\\u" + String(format: "%04x", scalar.value)
            }
            return "\\U" + String(format: "%08x", scalar.value)
        }
    }

    /// `strconv.IsPrint`: the general categories L, M, N, P, S, plus the ASCII space and nothing
    /// else from the separators — Go's table prints no non-ASCII space. The Unicode version Swift's
    /// tables carry may be newer than the reference's, so a rune that Go's generated table still
    /// calls unassigned can read printable here; the pinned table rows agree on both sides.
    private static func isPrint(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.value == 0x20 { return true }
        let category = scalar.properties.generalCategory
        switch category {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark,
             .decimalNumber, .letterNumber, .otherNumber,
             .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }
}
