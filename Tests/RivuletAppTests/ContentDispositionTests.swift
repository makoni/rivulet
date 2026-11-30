// Ported from Miniflux internal/http/response/builder.go (`formatContentDisposition`) and Go's
// standard library `mime` (`FormatMediaType`) (Apache-2.0 / BSD-3-Clause); adapted for Swift/SQLite.

import Foundation
import Testing
@testable import RivuletApp

/// The `Content-Disposition` value the media proxy route writes for a file name, as
/// `mime.FormatMediaType("inline", {"filename": name})` writes one parameter.
///
/// What these pins can fail on, each checked by patching the rule and reverting: that an empty name
/// answers the type alone with no parameter; that a name which is a token is written bare; that a
/// name which is printable ASCII but not a token is quoted, with `"` and `\` escaped — the two
/// characters the quoting path escapes, so a patch that only quoted fails on the pin that names the
/// escape; that a name holding anything outside the printable ASCII range goes to the RFC 2231 form
/// with the `utf-8''` prefix, since a name with only an accented character still needs encoding; and
/// that the bytes percent-encoded in that form are the ones the rule names, which the pin that mixes
/// a space with a literal `%` and an accented character shows: the `%` is encoded as itself, so the
/// encoding is not a plain URL escape.
@Suite struct ContentDispositionTests {
    @Test func anEmptyFileNameWritesNoParameter() {
        #expect(ContentDisposition.value(type: "inline", filename: "") == "inline")
    }

    @Test func aFileNameThatIsATokenIsWrittenBare() {
        #expect(ContentDisposition.value(type: "inline", filename: "image.png") ==
            "inline; filename=image.png")
    }

    @Test func aFileNameThatIsNotATokenIsQuoted() {
        // A space is not a token character, so the whole name takes the quoted form.
        #expect(ContentDisposition.value(type: "inline", filename: "my image.png") ==
            "inline; filename=\"my image.png\"")
    }

    @Test func aQuotedFileNameEscapesTheQuoteAndTheBackslash() {
        #expect(ContentDisposition.value(type: "inline", filename: "a\"b.png") ==
            "inline; filename=\"a\\\"b.png\"")
    }

    @Test func aFileNameOutsideASCIIIsWrittenAsAnRFC2231Value() {
        #expect(ContentDisposition.value(type: "inline", filename: "résumé.png") ==
            "inline; filename*=utf-8''r%C3%A9sum%C3%A9.png")
    }

    @Test func everyByteTheEncodingRuleNamesIsPercentEncoded() {
        // The space, the percent itself and the accented byte: the percent is encoded as `%25`, which
        // a plain URL escape would leave as it is.
        #expect(ContentDisposition.value(type: "inline", filename: "a b%é.png") ==
            "inline; filename*=utf-8''a%20b%25%C3%A9.png")
    }
}
