import Fluent
import Foundation
import SQLKit
import Testing
import Vapor
@testable import RivuletApp
@testable import RivuletCore

/// The rewrite each client API applies to an entry before it writes the answer, read over a real
/// socket at the reference's call sites: `internal/fever/handler.go` for the items read,
/// `internal/googlereader/handler.go` for the contents read, and `internal/api/entry_handlers.go`
/// for the entry read and the entries listing.
///
/// Every pin seeds one entry whose content is the reference's own input for its image rewrite, so
/// the link the answer carries is the one `TestRewriteDocumentWithAbsoluteProxyURL_HttpOnly_Image`
/// writes for it: the signature of the media url under the key `test`, then the url-safe base64 of
/// the media url. The key is the value every pin names — without it the reference draws its own
/// bytes and no pin could write the link out. The base url is the default `http://localhost`, which
/// is the root the absolute link is built on.
///
/// The pins read the content in the form the document writer writes it, which `JSONValueTests`
/// pins: the three HTML-sensitive characters carry their `\uXXXX` form, a quote is escaped, and the
/// solidus is written as it is. A pin that compared against the stored content would fail on the
/// rewrite, because a document the mode lets through is re-rendered and a void element is closed
/// with `/>`.
@Suite struct MediaProxyReadTests: RestV1Suite {
    init() {
        TestLogging.bootstrapOnce()
    }

    /// The API key the `RestV1Suite` requests send; the last pin also writes it into the Fever
    /// credentials, so the same value answers both paths.
    let token = "key-for-alice"

    private let storedHash = "$2a$10$hOrIpoEkDKAMFrOt2/k1yeyHBaZKOwK8zEg9JVchReOAtQZ5mEeFu"

    /// The content as the row stores it.
    private let stored = "<p><img src=\"http://website/folder/image.png\" alt=\"Test\"></p>"

    /// The same content after the rewrite, in the form the document writer writes it.
    private let rewritten = "\\u003cp\\u003e\\u003cimg src=\\\"http://localhost/proxy/"
        + "okK5PsdNY8F082UMQEAbLPeUFfbe2WnNfInNmR9T4WA=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlLnBuZw=="
        + "\\\" alt=\\\"Test\\\"/\\u003e\\u003c/p\\u003e"

    /// The stored content as the document writer writes it when the mode rewrites nothing, so the void
    /// element is not closed.
    private let storedAsWritten = "\\u003cp\\u003e\\u003cimg src=\\\"http://website/folder/image.png"
        + "\\\" alt=\\\"Test\\\"\\u003e\\u003c/p\\u003e"

    /// The signed link as the document writer writes it inside a string value.
    private let proxyLink = "http://localhost/proxy/okK5PsdNY8F082UMQEAbLPeUFfbe2WnNfInNmR9T4WA="
        + "/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlLnBuZw=="

    @Test func theFeverItemsReadWritesTheRewrittenContent() async throws {
        try await withServedApp(environment: ["MEDIA_PROXY_PRIVATE_KEY": "test"]) { storage, app, base in
            let requests = FeverRequests(app, base)
            let (userID, feverToken) = try await requests.seed(storage, name: "alice",
                password: "secret")
            try await seedEntryFor(storage, userID: userID, content: stored)

            let body = requests.document(of: try await requests.get("api&items&api_key=\(feverToken)"))
            #expect(body.contains("\"html\":\"\(rewritten)\""),
                "the item writes the rewritten content, not the row's")
            #expect(!body.contains("website/folder"),
                "and the link the row holds has been replaced by the signed one")
        }
    }

    @Test func theGoogleReaderContentsReadRewritesTheContentAndTheAttachment() async throws {
        try await withServedApp(environment: ["MEDIA_PROXY_PRIVATE_KEY": "test"]) { storage, app, base in
            let requests = GoogleReaderRequests(app, base)
            let userID = try await requests.seedIntegrationUser(storage, name: "alice",
                storedHash: storedHash)
            let readerToken = GoogleReaderToken.derive(username: "alice", storedHash: storedHash)

            let entryID = try await storage.withConnection { connection in
                let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
                let feedID = try await seedFeed(connection, userID: userID, categoryID: categoryID,
                    url: "https://example.com/feed")
                let id = try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h1",
                    content: stored)
                try await EntryRepository(connection).upsert(userID: userID, feedID: feedID,
                    input: entryInput(hash: "h1", content: stored, enclosures: [
                        .init(url: "http://website/folder/image.png", mimeType: "image/png")]),
                    updateExisting: true)
                return id
            }

            let response = try await requests.post("/reader/api/0/stream/items/contents",
                raw: requests.body(token: readerToken, pairs: ["i=\(itemID(entryID))"]),
                query: "s=user/-/state/com.google/reading-list&output=json",
                header: "GoogleLogin auth=\(readerToken)")
            let body = try requests.body(of: response)

            // The handler rewrites once and writes the value twice, so the pin counts the two fields
            // rather than matching one of them.
            #expect(occurrences(of: body, of: rewritten) == 2,
                "the summary and the content both carry the rewritten document")
            #expect(body.contains("\"enclosure\":[{\"url\":\"\(proxyLink)\",\"type\":\"image/png\"}]"),
                "and the attachment url is the signed link")
        }
    }

    @Test func theRestEntryReadAndTheListingRewriteTheContentAndTheAttachmentUrl() async throws {
        try await withServedApp(environment: ["MEDIA_PROXY_PRIVATE_KEY": "test"]) { storage, app, base in
            let entryID = try await storage.withConnection { connection in
                let alice = try #require(try await UserRepository(connection)
                    .create(username: "alice", passwordHash: storedHash, isAdmin: false).id)
                try await insertKey(connection, userID: alice, token: token)
                let categoryID = try await seedCategory(connection, userID: alice, title: "Tech")
                let feedID = try await seedFeed(connection, userID: alice, categoryID: categoryID,
                    url: "https://example.com/feed")
                let entryID = try await seedEntry(connection, userID: alice, feedID: feedID, hash: "h1",
                    content: stored)
                try await EntryRepository(connection).upsert(userID: alice, feedID: feedID,
                    input: entryInput(hash: "h1", content: stored, enclosures: [
                        .init(url: "http://website/folder/image.png", mimeType: "image/png")]),
                    updateExisting: true)
                return entryID
            }

            let single = try await request(app, base, method: .GET, path: "/v1/entries/\(entryID)")
            #expect(single.status == .ok, "the single row read")
            #expect(try body(of: single).contains("\"content\":\"\(rewritten)\""),
                "the document writes the rewritten content")
            #expect(try body(of: single).contains("\"url\":\"\(proxyLink)\""),
                "and the attachment url as the handler proxifies it next to the content rewrite")

            let listing = try await request(app, base, method: .GET, path: "/v1/entries")
            #expect(listing.status == .ok, "the listing")
            #expect(try body(of: listing).contains("\"content\":\"\(rewritten)\""),
                "with the same rewrite applied to each row")
            #expect(try body(of: listing).contains("\"url\":\"\(proxyLink)\""),
                "and the same attachment url, read for the page's ids in one query")
        }
    }

    @Test func noneLeavesTheStoredContentInEveryAPI() async throws {
        try await withServedApp(environment: ["MEDIA_PROXY_PRIVATE_KEY": "test",
            "MEDIA_PROXY_MODE": "none"]) { storage, app, base in
            let (entryID, readerToken) = try await storage.withConnection { connection in
                let alice = try await seedUser(connection, username: "alice")
                try await insertKey(connection, userID: alice, token: token)
                try await sqlDatabase(connection).raw("""
                    UPDATE users SET fever_username = \(bind: "alice"), fever_token = \(bind: token),
                        google_reader_username = \(bind: "alice"),
                        google_reader_password_hash = \(bind: storedHash)
                    WHERE id = \(bind: alice)
                    """).run()
                let categoryID = try await seedCategory(connection, userID: alice, title: "Tech")
                let feedID = try await seedFeed(connection, userID: alice, categoryID: categoryID,
                    url: "https://example.com/feed")
                let entryID = try await seedEntry(connection, userID: alice, feedID: feedID, hash: "h1",
                    content: stored)
                try await EntryRepository(connection).upsert(userID: alice, feedID: feedID,
                    input: entryInput(hash: "h1", content: stored, enclosures: [
                        .init(url: "http://website/folder/image.png", mimeType: "image/png")]),
                    updateExisting: true)
                return (entryID, GoogleReaderToken.derive(username: "alice", storedHash: storedHash))
            }

            let fever = FeverRequests(app, base)
            let reader = GoogleReaderRequests(app, base)

            let items = fever.document(of: try await fever.get("api&items&api_key=\(token)"))
            #expect(items.contains("\"html\":\"\(storedAsWritten)\""),
                "the mode that rewrites nothing answers the content as the row holds it")
            #expect(!items.contains("/proxy/"), "with no signed link")

            let contents = try reader.body(of: try await reader.post(
                "/reader/api/0/stream/items/contents",
                raw: reader.body(token: readerToken, pairs: ["i=\(itemID(entryID))"]),
                query: "s=user/-/state/com.google/reading-list&output=json",
                header: "GoogleLogin auth=\(readerToken)"))
            #expect(contents.contains(
                "\"content\":{\"direction\":\"ltr\",\"content\":\"\(storedAsWritten)\"}"),
                "the contents read answers the same content")
            #expect(contents.contains("\"enclosure\":[{\"url\":\"http://website/folder/image.png\","
                + "\"type\":\"image/png\"}]"),
                "the attachment url is written as the row holds it")
            #expect(!contents.contains("/proxy/"), "and nothing is pointed at the proxy")

            let entryDocument = try body(of: try await request(app, base, method: .GET,
                path: "/v1/entries/\(entryID)"))
            #expect(entryDocument.contains("\"content\":\"\(storedAsWritten)\""),
                "and so is the entry document")
            #expect(entryDocument.contains("\"url\":\"http://website/folder/image.png\""),
                "and the attachment url is written as the row holds it, because the mode does not cover it")
            #expect(!entryDocument.contains("/proxy/"), "with no rewrite anywhere")
        }
    }

    // MARK: - Helpers

    /// Seeds the graph one entry needs — a category, a feed and the row — through the repository, so
    /// the stored content is what the pins read.
    @discardableResult
    private func seedEntryFor(_ connection: any Database, userID: Int, content: String) async throws
        -> Int {
        let categoryID = try await seedCategory(connection, userID: userID, title: "Tech")
        let feedID = try await seedFeed(connection, userID: userID, categoryID: categoryID,
            url: "https://example.com/feed")
        return try await seedEntry(connection, userID: userID, feedID: feedID, hash: "h1",
            content: content)
    }

    @discardableResult
    private func seedEntryFor(_ storage: SQLiteStorage, userID: Int, content: String) async throws
        -> Int {
        try await storage.withConnection { connection in
            try await seedEntryFor(connection, userID: userID, content: content)
        }
    }

    /// `ItemIDFormat`: the prefix with the value as 16 lowercase hex digits.
    private func itemID(_ value: Int) -> String {
        "tag:google.com,2005:reader/item/" + String(format: "%016x", value)
    }

    private func occurrences(of body: String, of value: String) -> Int {
        var count = 0
        var searchStart = body.startIndex
        while let range = body.range(of: value, range: searchStart..<body.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }
}
