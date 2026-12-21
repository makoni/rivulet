import Foundation
import Testing
@testable import RivuletCore

@Suite struct ParserBoundsTests {
    private let clock = ParsedDate(epochSeconds: 1_700_000_000, nanoseconds: 0, zoneName: "UTC",
        zoneOffsetSeconds: 0)

    private func parse(_ body: String) throws -> ParsedFeed {
        try FeedParser.parse(baseURL: "https://example.org/feed", data: Data(body.utf8), now: clock)
    }

    @Test func xmlDepthIncludesTheRootAndEmptyElements() throws {
        func document(_ depth: Int) -> String {
            "<rss>" + String(repeating: "<x>", count: depth - 2) + "<leaf/>"
                + String(repeating: "</x>", count: depth - 2) + "</rss>"
        }
        _ = try parse(document(128))
        #expect(throws: XMLError.maxDepthExceeded) { try parse(document(129)) }
    }

    @Test func jsonDepthCountsObjectsAndArraysTogether() throws {
        func document(_ arrays: Int) -> String {
            #"{"extension":"# + String(repeating: "[", count: arrays) + "{}"
                + String(repeating: "]", count: arrays) + "}"
        }
        _ = try parse(document(126))
        #expect(throws: JSONError.maxDepthExceeded) { try parse(document(127)) }
    }

    @Test func opmlRejectsDeepOutlines() {
        let doc = "<opml><body>" + String(repeating: "<outline>", count: 127)
            + String(repeating: "</outline>", count: 127) + "</body></opml>"
        #expect(throws: OPMLError.documentNotReadable(.maxDepthExceeded)) { try OPMLParser.parse(Data(doc.utf8)) }
    }

    @Test func outOfRangeTTLIsIgnored() throws {
        let largest = try parse("<rss><channel><ttl>153722867</ttl></channel></rss>")
        #expect(largest.ttlMinutes == 153_722_867)
        for value in [Int.min, Int.max, 153_722_868] {
            let feed = try parse("<rss><channel><ttl>\(value)</ttl></channel></rss>")
            #expect(feed.ttlMinutes == 0)
        }
    }

    @Test func podcastDurationOverflowIsIgnored() throws {
        for value in ["\(Int.max):00", "1:\(Int.max)", "\(Int.min):01:02"] {
            let feed = try parse("""
                <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel>
                <item><itunes:duration>\(value)</itunes:duration></item></channel></rss>
                """)
            #expect(feed.entries.first?.readingTimeMinutes == 0)
        }
    }

    @Test(arguments: [
        "<feed/>", "<feed xmlns='urn:wrong'/>", "<RDF/>",
        "<rdf:RDF xmlns:rdf='http://www.w3.org/1999-02-22-rdf-syntax-ns#'/>",
        "<doc><feed xmlns='http://www.w3.org/2005/Atom'/></doc>",
    ])
    func detectionDoesNotReplaceRootValidation(document: String) {
        #expect(FeedFormatDetector.detect(Data(document.utf8)).format != .unknown)
        #expect(throws: XMLError.self) { try parse(document) }
    }
}
