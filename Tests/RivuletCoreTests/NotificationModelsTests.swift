import Testing
import RivuletCore

/// The input the providers read, and the error they throw.
///
/// What these pins can fail on, each checked by patching the rule and reverting: that the memberwise
/// init keeps each value with its own name — the pin reads one where every field of the entry and the
/// feed carries a different value, so an init that assigns a field to the wrong parameter answers
/// something else; that ``NotificationEntry`` carries the enclosures it was given; and that
/// ``IntegrationError`` reports the message it was built with as its description, which a description that
/// dropped the message fails. What these pins cannot fail on: the equality the compiler synthesizes for
/// `Equatable`, so nothing is pinned there, and nothing else — these types hold no behavior beyond what
/// the providers read, which the provider pins read.
@Suite struct NotificationModelsTests {
    private var feed: NotificationFeed {
        NotificationFeed(id: 7, userID: 1, categoryID: 3, categoryTitle: "News & <tag>",
            feedURL: "https://example.com/feed.xml", siteURL: "https://example.com",
            title: "Feed & \"q\" <t>", checkedAt: 1700000000)
    }

    private var entry: NotificationEntry {
        NotificationEntry(id: 42, userID: 2, feedID: 8, status: "unread", hash: "h42",
            title: "E & <b> \"q\"", url: "https://example.com/e&x",
            publishedAt: 1700000100, createdAt: 1700000110, changedAt: 1700000120,
            content: "c <p> & \"x\"", author: "A & B", starred: true, readingTime: 4,
            enclosures: [NotificationEnclosure(id: 5, userID: 2, entryID: 42,
                url: "https://example.com/media&z", mimeType: "image/png", size: 128)])
    }

    @Test func theInitKeepsEachFieldWithItsOwnName() throws {
        // Every field carries a different value, so a swapped assignment shows up here.
        #expect(feed.id == 7 && feed.userID == 1 && feed.categoryID == 3)
        #expect(feed.categoryTitle == "News & <tag>")
        #expect(feed.feedURL == "https://example.com/feed.xml" && feed.siteURL == "https://example.com")
        #expect(feed.title == "Feed & \"q\" <t>" && feed.checkedAt == 1700000000)

        let read = entry
        #expect(read.id == 42 && read.userID == 2 && read.feedID == 8)
        #expect(read.status == "unread" && read.hash == "h42")
        #expect(read.title == "E & <b> \"q\"" && read.url == "https://example.com/e&x")
        #expect(read.publishedAt == 1700000100 && read.createdAt == 1700000110)
        #expect(read.changedAt == 1700000120)
        #expect(read.content == "c <p> & \"x\"" && read.author == "A & B")
        #expect(read.starred && read.readingTime == 4)
        let enclosure = try #require(read.enclosures.first, "the entry keeps the enclosures it was given")
        #expect(enclosure.id == 5 && enclosure.userID == 2 && enclosure.entryID == 42)
        #expect(enclosure.url == "https://example.com/media&z")
        #expect(enclosure.mimeType == "image/png" && enclosure.size == 128)
    }

    @Test func theErrorDescribesItselfWithTheMessageItCarries() {
        let error = IntegrationError.failed("webhook: missing webhook URL")
        #expect(error.description == "webhook: missing webhook URL")
    }
}
