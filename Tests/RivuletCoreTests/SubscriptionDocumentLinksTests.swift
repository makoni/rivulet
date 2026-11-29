import Foundation
import Testing
@testable import RivuletCore

/// The `link` elements the minimal discovery scan reads, in the order the tokens arrive. Ported
/// from `internal/reader/subscription/finder.go` (`findSubscriptionsFromWebPage`) at `c4d54f87`,
/// cut to the scan of the document and the two head reads the scan's base comes from. The
/// reference's other steps — the well-known paths and RSS-Bridge, which has no setting to read here —
/// are not ported, and the table row `minimal_scan` in `docs/parity.md` records what is missing. The
/// reference does not test the relation at all: it dispatches on the `type` attribute alone, so the
/// relation rule below is the port's own, and the same row records it.
///
/// The two head reads are ported too, on the same token stream: `baseURL` is the trimmed `href` of the
/// first `head base` when that value is absolute, and `canonicalURL` is the trimmed `href` of the first
/// `head link[rel='canonical']`, compared without case, resolved against the base. "In the head" here
/// is every token before the first `</head>` end tag or `<body>` start tag, which is the approximation
/// `docs/parity.md` records: the reference's head is the tree node its parser builds, and a token the
/// scan sees outside it is not in that node.
///
/// What these pins can fail on, each checked by patching the rule and reverting: the four type
/// branches, which a patch that matched a fifth type fails; that the type
/// is compared as read, which a patch that folds case fails on the case that says so; that
/// `application/json` alone has the WordPress skip, which a patch that applied the skip to every
/// branch fails on the same path read through another type; that the selector asks for the `type`
/// attribute present, which a patch that read a link without it fails on; the relation rule as the
/// whole value, which a patch that compared the first token fails, and as the port's own, which a
/// patch that dropped it fails; that an empty href is skipped, which a patch that resolved the
/// empty value fails on; that the answers come in the order the tokens arrive, which a patch that
/// ordered them fails on; that the same resolved value is read once, which a patch that answered
/// both halves of a pair fails on; that the href is resolved against the document the scan was
/// given, which a patch that resolved against the root fails on; and that an href the parse cannot
/// read is skipped rather than passed through, which a patch that passed it fails on. For the head
/// reads: the trim, which a patch that compared or resolved the value as the attribute holds it fails
/// on — an untrimmed absolute `href` is not absolute to the rule that reads it, and an untrimmed
/// relative canonical value is one the parse cannot read; the first match rather than the last, which
/// a patch that kept the last value it saw fails on; the head as far as the first `</head>` or
/// `<body>`, which a patch that read the whole document fails on; the relation compared without case,
/// which a case-sensitive patch fails on the case that says so; the canonical value resolved against the
/// base rather than against the root; and the two fallbacks — an empty or unreadable canonical value
/// answers the website url, and a relative base value answers the website url too.
///
/// What they cannot fail on: the resolution rules themselves, which the URL layer pins; the
/// tokenizer's rules as rules of the tokenizer, which its own suite pins, including that a `link`
/// inside a raw-text element is text rather than an element and that the self-closing token kind is
/// an element — the scan reads through both; the charset steps no case here reads, which the
/// charset suite pins; that the scan's attribute value is not trimmed, which the reference does not
/// either for the scan and which no case here can pin because the resolution layer decides what a
/// space is (the head reads do trim, and the pins above read that); and
/// the reference's logging, which this port has no layer for.
@Suite struct SubscriptionDocumentLinksTests {
    @Test func theFourTypeBranchesAnswerInDocumentOrder() {
        let document = Data("""
            <html><head>
            <link rel="alternate" type="application/rss+xml" href="/a">
            <link rel="alternate" type="application/feed+json" href="/c">
            <link rel="alternate" type="application/atom+xml" href="/b">
            <link rel="alternate" type="application/json" href="/d">
            <link rel="alternate" type="application/opml" href="/e">
            <link rel="alternate" href="/f">
            </head></html>
            """.utf8)

        // A patch that matched a fifth type, or read a link with no type attribute at all, added
        // `e` or `f` here; and a patch that ordered the answers failed here, because `c` arrives
        // before `b`. The order is the order the tokens arrive, not the order the branches are
        // written in.
        #expect(SubscriptionDocumentLinks.feedURLs(document: document, contentType: "text/html",
            documentURL: "https://example.org") == [
                "https://example.org/a", "https://example.org/c", "https://example.org/b",
                "https://example.org/d",
            ], "the four branches, in document order")
    }

    @Test func theTypeIsComparedAsItIsGiven() {
        let document = Data("""
            <html><head>
            <link rel="alternate" type="Application/RSS+xml" href="/folded">
            <link rel="alternate" type="application/rss+xml" href="/as-given">
            </head></html>
            """.utf8)

        // The reference's switch is on the value as the attribute holds it, so a patch that folded
        // the case answered both here.
        #expect(SubscriptionDocumentLinks.feedURLs(document: document, contentType: "text/html",
            documentURL: "https://example.org") == ["https://example.org/as-given"],
            "the branch that is not folded")
    }

    @Test func theWordPressPathIsSkippedByTheJSONBranchAlone() {
        let document = Data("""
            <html><head>
            <link rel="alternate" type="application/json" href="/wp-json/feed">
            <link rel="alternate" type="application/rss+xml" href="/wp-json/feed">
            </head></html>
            """.utf8)

        // The same path read through the other branch answers, so a patch that applied the skip to
        // every branch cannot pass this pin.
        #expect(SubscriptionDocumentLinks.feedURLs(document: document, contentType: "text/html",
            documentURL: "https://example.org") == ["https://example.org/wp-json/feed"],
            "the skip is part of the branch, not of the scan")

        // The value is compared as the attribute holds it, and the scan reads the href, not the
        // document URL, for this test.
        let upper = Data("""
            <html><head><link rel="alternate" type="application/json" href="/WP-JSON/feed"></head></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.feedURLs(document: upper, contentType: "text/html",
            documentURL: "https://example.org") == ["https://example.org/WP-JSON/feed"],
            "the path is read as it is given")
    }

    @Test func theRelationRuleIsThePortsOwnAndReadsTheWholeValue() {
        let document = Data("""
            <html><head>
            <link type="application/rss+xml" href="/no-relation">
            <link rel="alternate feed" type="application/rss+xml" href="/two-tokens">
            <link rel="ALTERNATE" type="application/rss+xml" href="/folded">
            <link rel="alternate" type="application/rss+xml" href="/read">
            </head></html>
            """.utf8)
        // The reference reads the first two as well, because it does not test the relation at all;
        // this port's scan is the plan's minimal rule, so the relation is the whole value. A patch
        // that compared the first token of the value, or that compared it case-sensitively, fails
        // on the second and the third case.
        #expect(SubscriptionDocumentLinks.feedURLs(document: document, contentType: "text/html",
            documentURL: "https://example.org") == ["https://example.org/folded",
            "https://example.org/read"], "the port's own rule, read whole")
    }

    @Test func anEmptyHrefIsSkippedAndTheFirstValueTheScanFoundAnswers() {
        let document = Data("""
            <html><head>
            <link rel="alternate" type="application/rss+xml">
            <link rel="alternate" type="application/rss+xml" href="">
            <link rel="alternate" type="application/rss+xml" href="/first">
            <link rel="alternate" type="application/rss+xml" href="/second">
            </head></html>
            """.utf8)
        // A patch that resolved the empty value added the document URL itself. The scan answers the
        // whole list it read; which value the handler picks from it is the socket suite's pin, and
        // the order is the pin above.
        #expect(SubscriptionDocumentLinks.feedURLs(document: document, contentType: "text/html",
            documentURL: "https://example.org") == ["https://example.org/first",
            "https://example.org/second"], "the empty value is skipped, the two others are read")

        let pick = Data("""
            <html><head>
            <link rel="alternate" type="application/rss+xml" href="/first">
            <link rel="alternate" type="application/atom+xml" href="/second">
            </head></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.feedURLs(document: pick, contentType: "text/html",
            documentURL: "https://example.org") == ["https://example.org/first",
            "https://example.org/second"], "the scan answers the list in the order it read it")
    }

    @Test func theSameResolvedValueIsReadOnce() {
        let document = Data("""
            <html><head>
            <link rel="alternate" type="application/rss+xml" href="/a">
            <link rel="alternate" type="application/atom+xml" href="/a">
            <link rel="alternate" type="application/json" href="https://example.org/a">
            <link rel="alternate" type="application/atom+xml" href="/b">
            </head></html>
            """.utf8)
        // The dedupe is on the resolved value, so the three spellings of the same value answer
        // once, whatever the format each of them names — a patch that keyed on the raw attribute,
        // or that keyed on the pair of attribute and format, answered four here.
        #expect(SubscriptionDocumentLinks.feedURLs(document: document, contentType: "text/html",
            documentURL: "https://example.org") == ["https://example.org/a",
            "https://example.org/b"], "the set is keyed by the resolved value")
    }

    @Test func theScanResolvesAgainstTheDocumentItWasGivenAndSkipsWhatItCannotRead() {
        let document = Data("""
            <html><head>
            <link rel="alternate" type="application/rss+xml" href="sub/a">
            <link rel="alternate" type="application/rss+xml" href="/root/b">
            <link rel="alternate" type="application/rss+xml" href="https://other.example.org/c">
            <link rel="alternate" type="application/rss+xml" href="/a%zz">
            </head></html>
            """.utf8)
        // The reference resolves against the `<base href>` value when that is absolute and otherwise
        // against the URL it was given, which is the base the head read answers; here the scan is
        // given that base directly, so a patch that resolved against the root moved `sub/a` to
        // the root, and a patch that passed the value the parse cannot read through added the last
        // case. The base is given with the trailing slash because the resolution rule drops a
        // base path that is not a directory, which the URL layer pins on its own.
        #expect(SubscriptionDocumentLinks.feedURLs(document: document, contentType: "text/html",
            documentURL: "https://example.org/blog/") == [
                "https://example.org/blog/sub/a", "https://example.org/root/b",
                "https://other.example.org/c",
            ], "the base the scan was given, and the href the parse cannot read is skipped")
    }

    // MARK: - The two head reads

    /// `TestFindCanonicalURL`
    @Test func canonicalLinkInTheHeadIsTheWebsiteUrlTheNextStepsRead() {
        let document = Data("""
            <html><head>
            <link rel="canonical" href="https://example.org/canonical-page">
            </head><body></body></html>
            """.utf8)
        // An absolute value is returned as it was read, whatever the base is — the resolution layer
        // decides that, so this pin reads the head, not the resolver.
        #expect(SubscriptionDocumentLinks.canonicalURL(document: document, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "http://example.org")
            == "https://example.org/canonical-page", "the canonical value, not the website url")
    }

    /// `TestFindCanonicalURLNotFound`
    @Test func canonicalLinkMissingFromTheHeadAnswersTheWebsiteUrl() {
        let document = Data("""
            <html><head>
            </head><body></body></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.canonicalURL(document: document, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://example.org")
            == "https://example.org/page", "no canonical link, so the website url stands")
    }

    @Test func baseHrefIsUsedWhenAbsoluteTrimmedAndIgnoredOtherwise() {
        // The absolute value is used, and the trim happens before the rule that reads it: an untrimmed
        // value is not absolute to that rule, because it does not start with the scheme.
        let absolute = Data("""
            <html><head><base href="  https://cdn.example.org/blog/  "></head><body></body></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.baseURL(document: absolute, contentType: "text/html",
            websiteURL: "https://example.org/page") == "https://cdn.example.org/blog/",
            "the trimmed absolute value")

        // A relative value is not a base at all: the website url answers, and the scan resolves
        // against the website url, not against the root plus the value.
        let relative = Data("""
            <html><head><base href="/blog/"></head><body></body></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.baseURL(document: relative, contentType: "text/html",
            websiteURL: "https://example.org/page") == "https://example.org/page",
            "a relative value is ignored")

        // The trim on a relative canonical value is read through the resolution: an untrimmed value is
        // one the parse cannot read, and that fallback answers the website url.
        let canonical = Data("""
            <html><head><link rel="canonical" href="  page/canonical  "></head><body></body></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.canonicalURL(document: canonical, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://cdn.example.org/blog/")
            == "https://cdn.example.org/blog/page/canonical", "the trimmed value, resolved against the base")
    }

    @Test func theHeadReadsTakeTheFirstMatchAndStopAtTheEndOfTheHead() {
        // The first match wins: a patch that kept the last value the scan saw read the second of each
        // pair. And a `base` or a `link` after the head, or after the body opens, is not in the head,
        // which is the approximation `docs/parity.md` records — a patch that read the whole document
        // answered these.
        let document = Data("""
            <html><head>
            <base href="https://first.example.org/blog/">
            <base href="https://second.example.org/blog/">
            <link rel="canonical" href="https://first.example.org/canonical">
            <link rel="canonical" href="https://second.example.org/canonical">
            </head><body>
            <base href="https://body.example.org/blog/">
            <link rel="canonical" href="https://body.example.org/canonical">
            </body></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.baseURL(document: document, contentType: "text/html",
            websiteURL: "https://example.org/page") == "https://first.example.org/blog/",
            "the first base in the head")
        #expect(SubscriptionDocumentLinks.canonicalURL(document: document, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://first.example.org/blog/")
            == "https://first.example.org/canonical", "the first canonical link in the head")

        // A document whose head ends at the `body` tag rather than at `</head>` ends there too.
        let unclosed = Data("""
            <html><head><base href="https://first.example.org/blog/"><link rel="canonical" href="/c">
            <body><link rel="canonical" href="/d"></body></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.canonicalURL(document: unclosed, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://first.example.org/blog/")
            == "https://first.example.org/c", "the head ends where the body opens")
    }

    @Test func theCanonicalRelationIsComparedWithoutCaseAndAnUnreadableValueAnswersTheWebsiteUrl() {
        // The selector's `i` flag: a patch that compared the relation as it was written answered the
        // website url for this document.
        let folded = Data("""
            <html><head><link rel="CANONICAL" href="https://example.org/canonical-page"></head><body></body></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.canonicalURL(document: folded, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://example.org")
            == "https://example.org/canonical-page", "the relation is folded")

        // The whole value, not its first token: a link whose relation carries another word is not the
        // canonical one.
        let otherToken = Data("""
            <html><head><link rel="canonical alternate" href="https://example.org/canonical-page"></head></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.canonicalURL(document: otherToken, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://example.org")
            == "https://example.org/page", "the relation is the whole attribute")

        // A value the resolver cannot read is the fallback, not a failure and not the raw value.
        let unreadable = Data("""
            <html><head><link rel="canonical" href="/a%zz"></head></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.canonicalURL(document: unreadable, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://example.org")
            == "https://example.org/page", "the resolution error falls back to the website url")

        // An empty value after the trim is the same fallback, which a patch that resolved the empty
        // value would answer as the base.
        let empty = Data("""
            <html><head><link rel="canonical" href="   "></head></html>
            """.utf8)
        #expect(SubscriptionDocumentLinks.canonicalURL(document: empty, contentType: "text/html",
            websiteURL: "https://example.org/page", baseURL: "https://cdn.example.org/blog/")
            == "https://example.org/page", "the empty value after the trim")
    }
}
