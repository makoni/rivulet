// Ported from Miniflux internal/mediaproxy/media_proxy_test.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import Testing
@testable import RivuletCore

/// The rules that decide whether a media link goes through the proxy: the MIME type rule and the
/// link itself, with the digest and the encoded URL.
@Suite struct MediaProxyURLTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let mediaURL: String
        let mimeType: String
        let mode: MediaProxyOptions.Mode
        let resourceTypes: [String]
        let expected: Bool
        var testDescription: String { name }
    }

    // Ported from Miniflux TestShouldProxifyURLWithMimeType.
    static let cases: [Case] = [
        Case(name: "Empty URL should not be proxified", mediaURL: "", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: false),
        Case(name: "Data URL should not be proxified",
            mediaURL: #"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg=="#,
            mimeType: "image/png", mode: .all, resourceTypes: ["image"], expected: false),
        Case(name: "HTTP URL with all mode and matching MIME type should be proxified",
            mediaURL: "http://example.com/image.jpg", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: true),
        Case(name: "HTTPS URL with all mode and matching MIME type should be proxified",
            mediaURL: "https://example.com/image.jpg", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: true),
        Case(name: "HTTP URL with http-only mode and matching MIME type should be proxified",
            mediaURL: "http://example.com/image.jpg", mimeType: "image/jpeg", mode: .httpOnly,
            resourceTypes: ["image"], expected: true),
        Case(name: "HTTPS URL with http-only mode should not be proxified",
            mediaURL: "https://example.com/image.jpg", mimeType: "image/jpeg", mode: .httpOnly,
            resourceTypes: ["image"], expected: false),
        Case(name: "URL with none mode should not be proxified",
            mediaURL: "http://example.com/image.jpg", mimeType: "image/jpeg", mode: .none,
            resourceTypes: ["image"], expected: false),
        Case(name: "URL with matching MIME type should be proxified",
            mediaURL: "http://example.com/video.mp4", mimeType: "video/mp4", mode: .all,
            resourceTypes: ["video"], expected: true),
        Case(name: "URL with non-matching MIME type should not be proxified",
            mediaURL: "http://example.com/video.mp4", mimeType: "video/mp4", mode: .all,
            resourceTypes: ["image"], expected: false),
        Case(name: "URL with multiple resource types and matching MIME type should be proxified",
            mediaURL: "http://example.com/audio.mp3", mimeType: "audio/mp3", mode: .all,
            resourceTypes: ["image", "audio", "video"], expected: true),
        Case(name: "URL with multiple resource types but non-matching MIME type should not be proxified",
            mediaURL: "http://example.com/document.pdf", mimeType: "application/pdf", mode: .all,
            resourceTypes: ["image", "audio", "video"], expected: false),
        Case(name: "URL with empty resource types should not be proxified",
            mediaURL: "http://example.com/image.jpg", mimeType: "image/jpeg", mode: .all,
            resourceTypes: [], expected: false),
        Case(name: "Relative URL should not be proxified",
            mediaURL: "/image.jpg", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: false),
        Case(name: "Protocol-relative URL should not be proxified",
            mediaURL: "//cdn.example.com/image.jpg", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: false),
        Case(name: "Unsupported scheme should not be proxified",
            mediaURL: "ftp://example.com/image.jpg", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: false),
        Case(name: "Blob URL should not be proxified",
            mediaURL: "blob:https://example.com/123", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: false),
        Case(name: "URL with partial MIME type match should be proxified",
            mediaURL: "http://example.com/image.jpg", mimeType: "image/jpeg", mode: .all,
            resourceTypes: ["image"], expected: true),
        Case(name: "URL with uppercase MIME type should be proxified",
            mediaURL: "http://example.com/image.jpg", mimeType: "Image/JPEG", mode: .all,
            resourceTypes: ["image"], expected: true),
        Case(name: "URL with audio MIME type and audio resource type should be proxified",
            mediaURL: "http://example.com/song.ogg", mimeType: "audio/ogg", mode: .all,
            resourceTypes: ["audio"], expected: true),
        Case(name: "URL with mixed-case audio MIME type should be proxified",
            mediaURL: "http://example.com/song.ogg", mimeType: "AuDiO/Ogg", mode: .all,
            resourceTypes: ["audio"], expected: true),
        Case(name: "URL with video MIME type and video resource type should be proxified",
            mediaURL: "http://example.com/movie.webm", mimeType: "video/webm", mode: .all,
            resourceTypes: ["video"], expected: true),
    ]

    @Test(arguments: cases)
    func theMimeTypeRuleIsTheReferenceRule(_ testCase: Case) {
        #expect(MediaProxyRewriter.shouldProxify(testCase.mediaURL, mimeType: testCase.mimeType,
            mode: testCase.mode, resourceTypes: testCase.resourceTypes) == testCase.expected)
    }

    // Ported from Miniflux internal/model/enclosure.go (ProxifyEnclosureURL).
    @Test func anEnclosureIsRewrittenWhenItsTypeIsProxied() {
        let proxy = MediaProxy(options: MediaProxyOptions(mode: .httpOnly, customURL: nil,
            resourceTypes: ["image"], privateKey: Array("test".utf8), httpClientTimeout: .seconds(120)),
            baseURL: URL(string: "http://localhost")!)

        #expect(proxy.enclosureURL("http://website/folder/image.png", mimeType: "image/png")
            == "http://localhost/proxy/okK5PsdNY8F082UMQEAbLPeUFfbe2WnNfInNmR9T4WA=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlLnBuZw==")
        #expect(proxy.enclosureURL("http://website/folder/song.mp3", mimeType: "audio/mpeg")
            == "http://website/folder/song.mp3")
    }

    @Test func anEnclosureWithACustomProxyIsTheCustomLink() {
        let proxy = MediaProxy(options: MediaProxyOptions(mode: .all, customURL: "https://proxy-example/proxy",
            resourceTypes: ["image"], privateKey: Array("test".utf8), httpClientTimeout: .seconds(120)),
            baseURL: URL(string: "http://localhost")!)

        #expect(proxy.enclosureURL("https://website/folder/image.png", mimeType: "image/png")
            == "https://proxy-example/proxy/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9pbWFnZS5wbmc=")
    }
}
