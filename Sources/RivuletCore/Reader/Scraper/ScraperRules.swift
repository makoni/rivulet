// Ported from Miniflux internal/reader/scraper/rules.go (Apache-2.0); adapted for Swift/SQLite.

import Foundation

/// The predefined scraper rules, domain to CSS selectors, alphabetically sorted as the reference
/// table is.
///
/// The table is `predefinedRules` from `internal/reader/scraper/rules.go`, entry for entry, with the
/// selector strings as the reference writes them. `Scraper` applies what this answers; a domain the
/// table does not hold answers an empty rule set, which is where `Scraper` runs readability, and
/// readability answers at least `<div></div>` — an empty answer comes from rules that select nothing
/// or from a page the parser refuses, and then the caller keeps the content the feed carried. See `docs/parity.md` for
/// the minification the reference applies to the extracted content, which this port does not.
public enum ScraperRules {
    /// The reference table, verbatim.
    static let predefinedRules: [String: String] = [
        "arstechnica.com": "div.post-content",
        "bbc.co.uk": "div.vxp-column--single, div.story-body__inner, ul.gallery-images__list",
        "bleepingcomputer.com": ".articleBody",
        "blog.cloudflare.com": "div.post-content",
        "cbc.ca": ".story-content",
        "darkreading.com": "div.ArticleBase-Body",
        "developpez.com": "div[itemprop=articleBody]",
        "dilbert.com": "span.comic-title-name, img.img-comic",
        "explosm.net": "div#comic",
        "financialsamurai.com": "article",
        "francetvinfo.fr": ".text",
        "github.com": "article.entry-content",
        "heise.de": "header .article-content__lead, header .article-image, "
            + "div.article-layout__content.article-content",
        "igen.fr": "section.corps",
        "ikiwiki.iki.fi": ".page.group",
        "ilpost.it": ".entry-content",
        "ing.dk": "section.body",
        "lapresse.ca": ".amorce, .entry",
        "lemonde.fr": "article",
        "lepoint.fr": ".art-text",
        "lesjoiesducode.fr": ".blog-post-content img",
        "lesnumeriques.com": ".text",
        "linux.com": "div.content, div[property]",
        "mac4ever.com": "div[itemprop=articleBody]",
        "monwindows.com": ".blog-post-body",
        "npr.org": "#storytext",
        "oneindia.com": ".io-article-body",
        "opensource.com": "div[property]",
        "openingsource.org": "article.suxing-popup-gallery",
        "osnews.com": "div.newscontent1",
        "phoronix.com": "div.content",
        "pitchfork.com": "#main-content",
        "pseudo-sciences.org": "#art_main",
        "quantamagazine.org": ".outer--content, figure, script",
        "raywenderlich.com": "article",
        "royalroad.com": ".author-note-portlet,.chapter-content",
        "slate.fr": ".field-items",
        "smbc-comics.com": "div#cc-comicbody, div#aftercomic",
        "swordscomic.com": "img#comic-image, div#info-frame.tab-content-area",
        "techcrunch.com": "div.entry-content",
        "theoatmeal.com": "div#comic",
        "theregister.com": "#top-col-story h2, #body",
        "theverge.com": "h2.inline:nth-child(2),h2.duet--article--dangerously-set-cms-markup,"
            + "figure.w-full,div.duet--article--article-body-component",
        "turnoff.us": "article.post-content",
        "universfreebox.com": "#corps_corps",
        "version2.dk": "section.body",
        "vnexpress.net": ".detail-new p.description, article.fck_detail",
        "wdwnt.com": "div.entry-content",
        "webtoons.com": ".viewer_img,p.author_text",
        "wired.com": "main figure, article",
        "zeit.de": ".summary, .article-body",
        "zdnet.com": "div.storyBody",
    ]

    /// The rule set the reference answers with for `pageURL`: the host without a leading `www.` when
    /// it has one, as `urllib.DomainWithoutWWW` reads it, looked up in the table, and an empty string
    /// for a domain the table does not hold.
    public static func predefined(for pageURL: String) -> String {
        predefinedRules[URLRules.domainWithoutWWW(pageURL)] ?? ""
    }
}
