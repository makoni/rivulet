// Ported from golang.org/x/net/html (`tokenizer.go` and `parse.go`) (BSD-3-Clause), the parser goquery
// builds its documents with in Miniflux internal/reader/readability (Apache-2.0); adapted for
// Swift/SQLite.

import SwiftSoup

/// The SwiftSoup document the scraper reads a page into, with the two steps of the HTML parsing rules
/// that `golang.org/x/net/html` applies and SwiftSoup's parser does not.
///
/// The first is the preprocessing of the input stream: a CR LF pair and a lone CR become one LF before
/// anything is tokenized, so no text, attribute value or comment holds a CR the page did not write as
/// a character reference. The second is the tree builder's rule for `pre`, `listing` and `textarea`:
/// a newline that is the first text of the element is dropped, because the start tag's line ending is
/// not content. The pins are in `ReadabilityRenderTests`, read against the reference renderer's output
/// for the same input.
enum ScraperDocument {
    /// The elements whose first newline the tree builder drops.
    private static let leadingNewlineElements = "pre, listing, textarea"

    /// Parses `html` as `goquery.NewDocumentFromReader` would.
    ///
    /// - Parameter html: The decoded page.
    /// - Returns: The document, with the input's line endings normalized and the leading newline of each
    ///   `pre`, `listing` and `textarea` dropped.
    /// - Throws: The failure SwiftSoup reports for a document it cannot parse.
    static func parse(_ html: String) throws -> Document {
        let document = try SwiftSoup.parse(normalizedLineEndings(html))
        for element in try document.select(leadingNewlineElements) {
            // Only the element's first child counts: a comment before the newline keeps it, as the
            // reference's check is that the element has no child yet when the text arrives.
            guard let first = element.getChildNodes().first as? TextNode else { continue }
            let text = first.getWholeText()
            if text.hasPrefix("\n") {
                first.text(String(text.dropFirst()))
            }
        }
        return document
    }

    /// CR LF and a lone CR as LF, read by Unicode scalar: Swift reads CR LF as one character, which a
    /// character-based replacement would miss.
    private static func normalizedLineEndings(_ html: String) -> String {
        guard html.unicodeScalars.contains("\r") else { return html }

        var out = String.UnicodeScalarView()
        var previousWasCR = false
        for scalar in html.unicodeScalars {
            if scalar == "\r" {
                out.append("\n")
                previousWasCR = true
                continue
            }
            if scalar == "\n" && previousWasCR {
                previousWasCR = false
                continue
            }
            previousWasCR = false
            out.append(scalar)
        }
        return String(out)
    }
}
