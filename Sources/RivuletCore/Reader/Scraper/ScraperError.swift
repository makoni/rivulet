// Ported from Miniflux internal/reader/scraper/scraper.go (Apache-2.0); adapted for Swift/SQLite.

/// Scraper failures.
///
/// The reference reports a scraper failure as a localized error, and its caller on the refresh path
/// logs it and keeps the entry content the feed carried rather than failing the entry, so a failure
/// here is the case the caller decides on, not something the pipeline re-throws.
public enum ScraperError: Error, Equatable, Sendable {
    /// The resource is not an HTML document. The message is the reference's wording, with the content
    /// type it read after the parentheses.
    case notHTML(String)
}

extension ScraperError: CustomStringConvertible {
    /// The message the reference prints for this failure, with the content type it read. Rivulet has
    /// no locale keys, so the recorded message is the typed error's description.
    public var description: String {
        switch self {
        case .notHTML(let contentType):
            return "scraper: this resource is not a HTML document (\(contentType))"
        }
    }
}
