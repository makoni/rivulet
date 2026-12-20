// Pins the cost of the scoring walks: the reference walks the nodes it already has, so a walk that
// deep-copies every child's whole subtree at every level is quadratic per level on a page nested deep,
// where the reference is linear. The expected content is the reference's, produced with Go's own
// libraries for the same page.

import Foundation
import Testing
@testable import RivuletCore

@Suite struct ReadabilityCostTests {
    /// A page of 300 nested `div` around 300 paragraphs, scored at every level: the walk has to read the
    /// children it is given. With SwiftSoup's `childNodesCopy()` the same page takes about two minutes in
    /// a debug build, and the answer is the same.
    @Test func theScoringWalksReadTheChildrenTheyAreGiven() throws {
        let paragraph = "<p>Lorem ipsum, dolor sit amet, consectetur adipiscing elit.</p>"
        let input = "<html><body>" + String(repeating: "<div>" + paragraph, count: 300)
            + String(repeating: "</div>", count: 300) + "</body></html>"

        let clock = ContinuousClock()
        let start = clock.now
        let (_, content) = try Readability.extractContent(input)
        let elapsed = clock.now - start
        #expect(elapsed < .seconds(5), "the extraction took \(elapsed)")

        // The top candidate is the first `div`, so the wrapper is the reference's `div` and every node is
        // written: the copy the walk made changed nothing but the time.
        #expect(content == "<div><div>" + paragraph + String(repeating: "<div>" + paragraph, count: 299)
            + String(repeating: "</div>", count: 300) + "</div>")
    }

    /// The writing walk on its own: `Text()` is linear over the nodes it already has, so a copy of each
    /// subtree at every level is quadratic per level. 300 levels of `div` around 1000 paragraphs: the walk with
    /// `childNodesCopy()` takes about five seconds in a debug build where this reads in two milliseconds.
    @Test func theWritingWalkReadsTheChildrenItIsGiven() throws {
        let paragraph = "Lorem ipsum, dolor sit amet, consectetur adipiscing elit."
        let input = "<html><body>" + String(repeating: "<div>", count: 300)
            + String(repeating: "<p>" + paragraph + "</p>", count: 1000)
            + String(repeating: "</div>", count: 300) + "</body></html>"
        let body = try #require(ScraperDocument.parse(input).body())

        let clock = ContinuousClock()
        let start = clock.now
        let text = ReadabilityScoring.text(of: body)
        let elapsed = clock.now - start
        #expect(elapsed < .seconds(1), "the walk took \(elapsed)")
        #expect(text == String(repeating: paragraph, count: 1000))
    }
}
