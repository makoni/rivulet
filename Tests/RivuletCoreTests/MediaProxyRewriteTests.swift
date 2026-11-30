// Ported from Miniflux internal/mediaproxy/media_proxy_test.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation
import Testing
@testable import RivuletCore

/// The rewrite the client APIs apply, one case per reference test.
///
/// The cases are the reference's, with the reference's expected output, including the `/>` its
/// renderer closes a void element with.
@Suite struct MediaProxyRewriteTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let name: String
        let mode: MediaProxyOptions.Mode
        let resourceTypes: [String]
        var baseURL = "http://localhost"
        var customURL: String? = nil
        let input: String
        let expected: String
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_None_Image", mode: .none, resourceTypes: ["image"],
            input: #"<p><img src="http://website/folder/image.png" alt="Test"/></p>"#,
            expected: #"<p><img src="http://website/folder/image.png" alt="Test"/></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_None_Audio", mode: .none, resourceTypes: ["audio"],
            input: #"<p><audio src="http://website/folder/audio.mp3"></audio></p>"#,
            expected: #"<p><audio src="http://website/folder/audio.mp3"></audio></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_None_Video", mode: .none, resourceTypes: ["video"],
            input: #"<p><video src="http://website/folder/video.mp4"></video></p>"#,
            expected: #"<p><video src="http://website/folder/video.mp4"></video></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_None_VideoPoster", mode: .none, resourceTypes: ["video"],
            input: #"<p><video src="http://website/folder/video.mp4" poster="http://website/folder/poster.png"></video></p>"#,
            expected: #"<p><video src="http://website/folder/video.mp4" poster="http://website/folder/poster.png"></video></p>"#),

        Case(name: "RewriteDocumentWithAbsoluteProxyURL_HttpOnly_Image", mode: .httpOnly, resourceTypes: ["image"],
            input: #"<p><img src="http://website/folder/image.png" alt="Test"/></p>"#,
            expected: #"<p><img src="http://localhost/proxy/okK5PsdNY8F082UMQEAbLPeUFfbe2WnNfInNmR9T4WA=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlLnBuZw==" alt="Test"/></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_HttpOnly_Audio", mode: .httpOnly, resourceTypes: ["audio"],
            input: #"<p><audio src="http://website/folder/audio.mp3"></audio></p>"#,
            expected: #"<p><audio src="http://localhost/proxy/t5HoIOMfOlUs1_lCnhvaMI0sUz2_-gqWs_DyRevKIG0=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2F1ZGlvLm1wMw=="></audio></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_HttpOnly_Video", mode: .httpOnly, resourceTypes: ["video"],
            input: #"<p><video src="http://website/folder/video.mp4"></video></p>"#,
            expected: #"<p><video src="http://localhost/proxy/lKmvyYMkjI4iV7yxQqcYwJHWzMvJmjJZKl7VASyxEZ8=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL3ZpZGVvLm1wNA=="></video></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_HttpOnly_VideoPoster", mode: .httpOnly, resourceTypes: ["video"],
            input: #"<p><video src="http://website/folder/video.mp4" poster="http://website/folder/poster.png"></video></p>"#,
            expected: #"<p><video src="http://localhost/proxy/lKmvyYMkjI4iV7yxQqcYwJHWzMvJmjJZKl7VASyxEZ8=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL3ZpZGVvLm1wNA==" poster="http://localhost/proxy/YEEe0bAqTYpNrLijb25xYUNRFQsTPv5LlBikuDScPuo=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL3Bvc3Rlci5wbmc="></video></p>"#),

        Case(name: "RewriteDocumentWithAbsoluteProxyURL_All_Image", mode: .all, resourceTypes: ["image"],
            input: #"<p><img src="https://website/folder/image.png" alt="Test"/></p>"#,
            expected: #"<p><img src="http://localhost/proxy/LdPNR1GBDigeeNp2ArUQRyZsVqT_PWLfHGjYFrrWWIY=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9pbWFnZS5wbmc=" alt="Test"/></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_All_Audio", mode: .all, resourceTypes: ["audio"],
            input: #"<p><audio src="https://website/folder/audio.mp3"></audio></p>"#,
            expected: #"<p><audio src="http://localhost/proxy/EmBTvmU5B17wGuONkeknkptYopW_Tl6Y6_W8oYbN_Xs=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9hdWRpby5tcDM="></audio></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_All_Video", mode: .all, resourceTypes: ["video"],
            input: #"<p><video src="https://website/folder/video.mp4"></video></p>"#,
            expected: #"<p><video src="http://localhost/proxy/rg7VlAFvCFDe4kxg3YJRgtty6AblMwBVGXsn0WWl89k=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci92aWRlby5tcDQ="></video></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_All_VideoPoster", mode: .all, resourceTypes: ["video"],
            input: #"<p><video src="https://website/folder/video.mp4" poster="https://website/folder/poster.png"></video></p>"#,
            expected: #"<p><video src="http://localhost/proxy/rg7VlAFvCFDe4kxg3YJRgtty6AblMwBVGXsn0WWl89k=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci92aWRlby5tcDQ=" poster="http://localhost/proxy/u-yLZEYDELx9OlU9to8bt13iysttOWfYpqRfmQYkm3U=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9wb3N0ZXIucG5n"></video></p>"#),

        Case(name: "RewriteDocumentWithAbsoluteProxyURL_BasePath_All_Image", mode: .all, resourceTypes: ["image"],
            baseURL: "http://example.org:88/folder",
            input: #"<p><img src="https://website/folder/image.png" alt="Test"/></p>"#,
            expected: #"<p><img src="http://example.org:88/folder/proxy/LdPNR1GBDigeeNp2ArUQRyZsVqT_PWLfHGjYFrrWWIY=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9pbWFnZS5wbmc=" alt="Test"/></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_BasePath_All_Audio", mode: .all, resourceTypes: ["audio"],
            baseURL: "http://example.org:88/folder",
            input: #"<p><audio src="https://website/folder/audio.mp3"></audio></p>"#,
            expected: #"<p><audio src="http://example.org:88/folder/proxy/EmBTvmU5B17wGuONkeknkptYopW_Tl6Y6_W8oYbN_Xs=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9hdWRpby5tcDM="></audio></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_BasePath_All_Video", mode: .all, resourceTypes: ["video"],
            baseURL: "http://example.org:88/folder",
            input: #"<p><video src="https://website/folder/video.mp4"></video></p>"#,
            expected: #"<p><video src="http://example.org:88/folder/proxy/rg7VlAFvCFDe4kxg3YJRgtty6AblMwBVGXsn0WWl89k=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci92aWRlby5tcDQ="></video></p>"#),
        Case(name: "RewriteDocumentWithAbsoluteProxyURL_BasePath_All_VideoPoster", mode: .all, resourceTypes: ["video"],
            baseURL: "http://example.org:88/folder",
            input: #"<p><video src="https://website/folder/video.mp4" poster="https://website/folder/poster.png"></video></p>"#,
            expected: #"<p><video src="http://example.org:88/folder/proxy/rg7VlAFvCFDe4kxg3YJRgtty6AblMwBVGXsn0WWl89k=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci92aWRlby5tcDQ=" poster="http://example.org:88/folder/proxy/u-yLZEYDELx9OlU9to8bt13iysttOWfYpqRfmQYkm3U=/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9wb3N0ZXIucG5n"></video></p>"#),

        Case(name: "RewriteDocumentWithAbsoluteProxyURL_CustomMediaProxy_All_Image", mode: .all,
            resourceTypes: ["image"], customURL: "https://proxy-example/proxy",
            input: #"<p><img src="https://website/folder/image.png" alt="Test"/></p>"#,
            expected: #"<p><img src="https://proxy-example/proxy/aHR0cHM6Ly93ZWJzaXRlL2ZvbGRlci9pbWFnZS5wbmc=" alt="Test"/></p>"#),

        // The reference runs these through the relative rewrite its templates use; the client APIs use
        // the absolute one, which differs only by the root URL in front of /proxy/.
        Case(name: "RewriteDocumentWithRelativeProxyURL_HttpOnly_Image_Poster", mode: .httpOnly,
            resourceTypes: ["image"],
            input: #"<p><video src="http://website/folder/video.mp4" poster="http://website/folder/poster.png"></video></p>"#,
            expected: #"<p><video src="http://website/folder/video.mp4" poster="http://localhost/proxy/YEEe0bAqTYpNrLijb25xYUNRFQsTPv5LlBikuDScPuo=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL3Bvc3Rlci5wbmc="></video></p>"#),
        Case(name: "MediaProxyFilterWithImageSrcset", mode: .all, resourceTypes: ["image"],
            input: #"<p><img src="http://website/folder/image.png" srcset="http://website/folder/image2.png 656w, http://website/folder/image3.png 360w" alt="test"></p>"#,
            expected: #"<p><img src="http://localhost/proxy/okK5PsdNY8F082UMQEAbLPeUFfbe2WnNfInNmR9T4WA=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlLnBuZw==" srcset="http://localhost/proxy/aY5Hb4urDnUCly2vTJ7ExQeeaVS-52O7kjUr2v9VrAs=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlMi5wbmc= 656w, http://localhost/proxy/QgAmrJWiAud_nNAsz3F8OTxaIofwAiO36EDzH_YfMzo=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlMy5wbmc= 360w" alt="test"/></p>"#),
        Case(name: "MediaProxyFilterWithEmptySrcset", mode: .all, resourceTypes: ["image"],
            input: #"<p><img src="http://website/folder/image.png" srcset="" alt="test"></p>"#,
            expected: #"<p><img src="http://localhost/proxy/okK5PsdNY8F082UMQEAbLPeUFfbe2WnNfInNmR9T4WA=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlLnBuZw==" srcset="" alt="test"/></p>"#),
        Case(name: "ProxyFilterWithPictureSource", mode: .all, resourceTypes: ["image"],
            input: #"<picture><source srcset="http://website/folder/image2.png 656w,   http://website/folder/image3.png 360w, https://website/some,image.png 2x"></picture>"#,
            expected: #"<picture><source srcset="http://localhost/proxy/aY5Hb4urDnUCly2vTJ7ExQeeaVS-52O7kjUr2v9VrAs=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlMi5wbmc= 656w, http://localhost/proxy/QgAmrJWiAud_nNAsz3F8OTxaIofwAiO36EDzH_YfMzo=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlMy5wbmc= 360w, http://localhost/proxy/ZIw0hv8WhSTls5aSqhnFaCXlUrKIqTnBRaY0-NaLnds=/aHR0cHM6Ly93ZWJzaXRlL3NvbWUsaW1hZ2UucG5n 2x"/></picture>"#),
        Case(name: "ProxyFilterOnlyNonHTTPWithPictureSource", mode: .httpOnly, resourceTypes: ["image"],
            input: #"<picture><source srcset="http://website/folder/image2.png 656w, https://website/some,image.png 2x"></picture>"#,
            expected: #"<picture><source srcset="http://localhost/proxy/aY5Hb4urDnUCly2vTJ7ExQeeaVS-52O7kjUr2v9VrAs=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL2ltYWdlMi5wbmc= 656w, https://website/some,image.png 2x"/></picture>"#),
        Case(name: "MediaProxyWithImageDataURL", mode: .all, resourceTypes: ["image"],
            input: #"<img src="data:image/gif;base64,test">"#,
            expected: #"<img src="data:image/gif;base64,test"/>"#),
        Case(name: "MediaProxyWithImageSourceDataURL", mode: .all, resourceTypes: ["image"],
            input: #"<picture><source srcset="data:image/gif;base64,test"/></picture>"#,
            expected: #"<picture><source srcset="data:image/gif;base64,test"/></picture>"#),

        // The port's own case for the reference's `video` guard on the image branch: with both kinds
        // listed, the poster is rewritten once, by the video branch, so the answer is the video
        // case's answer rather than a link to a link.
        Case(name: "ImageAndVideo_VideoPosterIsRewrittenOnce", mode: .httpOnly, resourceTypes: ["image", "video"],
            input: #"<p><video src="http://website/folder/video.mp4" poster="http://website/folder/poster.png"></video></p>"#,
            expected: #"<p><video src="http://localhost/proxy/lKmvyYMkjI4iV7yxQqcYwJHWzMvJmjJZKl7VASyxEZ8=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL3ZpZGVvLm1wNA==" poster="http://localhost/proxy/YEEe0bAqTYpNrLijb25xYUNRFQsTPv5LlBikuDScPuo=/aHR0cDovL3dlYnNpdGUvZm9sZGVyL3Bvc3Rlci5wbmc="></video></p>"#),
    ]

    @Test(arguments: cases)
    func theDocumentIsRewrittenAsTheReferenceRewritesIt(_ testCase: Case) {
        let proxy = MediaProxy(options: MediaProxyOptions(mode: testCase.mode, customURL: testCase.customURL,
            resourceTypes: testCase.resourceTypes, privateKey: Array("test".utf8),
            httpClientTimeout: .seconds(120)), baseURL: URL(string: testCase.baseURL)!)
        #expect(proxy.rewriteDocument(testCase.input) == testCase.expected)
    }
}
