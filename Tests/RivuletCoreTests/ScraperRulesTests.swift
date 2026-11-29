import Foundation
import Testing
@testable import RivuletCore

/// The predefined scraper rule table, ported verbatim from `internal/reader/scraper/rules.go`, and
/// the lookup `getPredefinedScraperRules` answers with: the host as `urllib.Domain` reads it, with a
/// leading `www.` removed, looked up in the table, and nothing for a domain the table does not hold.
///
/// What these pins can fail on, checked by patching each rule and reverting: the `www.` strip, the
/// table lookup, the empty answer for an unknown domain, and the size of the table against the
/// reference source. What they cannot show: a rule string that differs from `rules.go` in a way no
/// case here names — the count pin shows an entry was dropped or added, and the two lookup pins read
/// the selector strings of the domains they name, not every one of the 52.
@Suite struct ScraperRulesTests {
    /// The reference lookup, for the domain as `urllib.Domain` reads it and for the same domain with
    /// the `www.` prefix. The selector is the value `rules.go` holds for `arstechnica.com`.
    @Test func theTableAnswersTheSelectorForAKnownDomainWithAndWithoutWWW() {
        #expect(ScraperRules.predefined(for: "https://www.arstechnica.com/x") == "div.post-content")
        #expect(ScraperRules.predefined(for: "https://arstechnica.com/x") == "div.post-content")
    }

    /// The reference lookup, for a domain the table does not hold.
    @Test func anUnknownDomainAnswersWithNothing() {
        #expect(ScraperRules.predefined(for: "https://unknown.example.org/article") == "")
    }

    /// The table is the reference table: 52 entries, counted from `rules.go`.
    @Test func theTableHasEveryEntryOfTheReferenceTable() {
        #expect(ScraperRules.predefinedRules.count == 52)
    }

    /// A ported table is verified entry by entry against the reference source, so two of its entries
    /// are read here beside the count pin, one with a selector containing an attribute value.
    @Test func someTableEntriesAreReadAsTheReferenceSourceWritesThem() {
        #expect(ScraperRules.predefined(for: "https://developpez.com/article") ==
            "div[itemprop=articleBody]")
        #expect(ScraperRules.predefined(for: "https://www.theverge.com/x") ==
            "h2.inline:nth-child(2),h2.duet--article--dangerously-set-cms-markup,figure.w-full," +
            "div.duet--article--article-body-component")
    }
}
