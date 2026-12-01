// The entry document the way Capy Reader reads it, over a real socket. The pins are the helpers of
// `RestV1EntryRouteTests`, which is why they are an extension of that suite.

import Foundation
import Testing
import Vapor
@testable import RivuletCore

extension RestV1EntryRouteTests {
    /// The entry document as Capy Reader's `minifluxclient` model reads it: every field the client
    /// declares must be there, and as the type its Kotlin field reads, because Moshi fails the whole
    /// decode when a field is missing or has the wrong type — an integer where it reads a `String`
    /// (the three times) or a missing `reading_time`, which are the two rules the client model added
    /// over the reference.
    ///
    /// The key list is Capy Reader 2026.11.1217's `minifluxclient` `Entry` and `Enclosure` models.
    /// The kind check re-encodes the parsed value because `JSONSerialization` answers a JSON number
    /// and a JSON boolean as the same `NSNumber` on Linux — see the note in the feed pin of
    /// `RestV1FeedRouteTests` — so a pin that only checked `is NSNumber` could not fail on `starred`
    /// being written as an integer or on a time being written as a second count.
    ///
    /// What this pin cannot show: it does not run Moshi, so it reads the key list and the kinds Capy's
    /// model declares rather than the client's own decode; and it reads kinds, not values or order, which
    /// `RestV1ShapeTests` pins. A field Capy reads as nullable is not pinned here, because Moshi accepts
    /// its absence, so a patch that dropped one of those keys would not fire.
    @Test func theEntryDocumentDecodesAsCapyReadersEntryModel() async throws {
        try await withServedApp { storage, app, base in
            try await storage.withConnection { connection in
                let alice = try await seedUser(connection)
                try await insertKey(connection, userID: alice, token: token)
                let categoryID = try await seedCategory(connection, userID: alice, title: "Tech")
                let feedID = try await seedFeed(connection, userID: alice, categoryID: categoryID,
                    url: "https://example.com/a")
                let outcome = try await EntryRepository(connection).upsert(
                    userID: alice, feedID: feedID,
                    input: entryInput(hash: "h-1",
                        content: String(repeating: "word ", count: 600),
                        enclosures: [.init(url: "https://example.com/media.png", mimeType: "image/png",
                            size: 1024)]),
                    updateExisting: false)
                guard case .created = outcome else { throw MissingRow(table: "entries") }
            }

            let response = try await request(app, base, method: .GET, path: "/v1/entries")
            let parsed = try JSONSerialization.jsonObject(with: Data(try body(of: response).utf8))
            let document = try #require(parsed as? [String: Any], "the response is an object")
            let entries = try #require(document["entries"] as? [Any], "the listing is an array")
            let entry = try #require(entries.first as? [String: Any], "the entry is an object")

            for key in ["id", "user_id", "feed_id", "reading_time"] {
                #expect(try jsonKind(of: entry[key]) == "number", "\(key) is read as a number")
            }
            for key in ["status", "hash", "title", "url", "published_at", "created_at",
                "changed_at", "content"] {
                #expect(try jsonKind(of: entry[key]) == "string", "\(key) is read as a string")
            }
            #expect(try jsonKind(of: entry["starred"]) == "bool", "starred is read as a boolean")
            #expect(try jsonKind(of: entry["feed"]) == "object", "feed is read as an object")
            #expect(try jsonKind(of: entry["enclosures"]) == "array",
                "enclosures is read as an array")
            #expect(try jsonKind(of: entry["tags"]) == "array", "tags is read as an array")
            #expect(entry["reading_time"] as? Int == 3, "600 words at 265 words a minute, rounded up")

            let publishedAt = try #require(entry["published_at"] as? String)
            #expect(publishedAt.wholeMatch(of: /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/) != nil,
                "the time is the shape Go writes for a `time.Time`, which is what the client parses")

            let enclosureList = try #require(entry["enclosures"] as? [Any])
            let enclosure = try #require(enclosureList.first as? [String: Any],
                "the attachment is an object")
            for key in ["id", "user_id", "entry_id", "size"] {
                #expect(try jsonKind(of: enclosure[key]) == "number", "\(key) is read as a number")
            }
            for key in ["url", "mime_type"] {
                #expect(try jsonKind(of: enclosure[key]) == "string", "\(key) is read as a string")
            }

            let feed = try #require(entry["feed"] as? [String: Any])
            #expect(try jsonKind(of: feed["checked_at"]) == "string",
                "the feed's clock is read as a string")
            #expect(try jsonKind(of: feed["crawler"]) == "bool", "the feed's crawler is read as a boolean")
        }
    }

    /// The JSON type the parsed value carries, read back through the encoder: `[true]` for a boolean,
    /// `[1]` for a number, `["x"]` for a string, `[{...}]` for an object, `[[]]` for an array. A value
    /// the pin expected to be there and is not answers `null`, which is its own kind, so a missing key
    /// and a null are named apart there.
    private func jsonKind(of value: Any?) throws -> String {
        let written = String(decoding: try JSONSerialization.data(withJSONObject: [value ?? NSNull()]),
            as: UTF8.self)
        let first = written.dropFirst().first
        switch first {
        case "{": return "object"
        case "[": return "array"
        case "\"": return "string"
        case "t", "f": return "bool"
        case "n": return "null"
        default: return "number"
        }
    }
}
