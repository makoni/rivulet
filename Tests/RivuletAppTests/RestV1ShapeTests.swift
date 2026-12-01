import Foundation
import Testing
@testable import RivuletApp
@testable import RivuletCore

/// The document this path writes for the account row, read as `internal/model/user.go` at
/// `c4d54f87` declares it.
///
/// What this pin can fail on, each shown by patching the rule and reverting it: the key set being
/// the 31 fields the reference writes, which a patch that dropped one of them fires here; the order
/// they are written in, which a patch that wrote `is_admin` before `username` fires here; the hash
/// not being written, which a patch that wrote the model's hash column fires here; the column
/// defaults for the settings this port has no columns for, which a patch that changed one of them
/// fires here; the two value rules, a boolean written as `true` or `false` and a number written as a
/// number, which a patch that wrote either as a string fires here; and the shape of the login time —
/// three patches, one for each of the three examples the pin for it reads: keeping the trailing zeros,
/// writing the `.` for a zero fraction, and dropping the whole fraction. The patch for the key order
/// also fires on the route suite's pins for the document as bytes and for the row the read
/// hands the handler, which is the round of the third slice.
///
/// The two documents the category half writes are pinned: the key order of the
/// category document, which a patch that wrote `hide_globally` before `title` fires on; the two counts
/// being written only for the half that reads them, which a patch that wrote them for a zero count
/// fires on; and the key order of the feed document, which a patch that dropped `description` fires
/// on. The counts
/// pins also fire on the route suite's pins that read a document this shape builds.
///
/// What this pin cannot fail on, for the account document: the settings it reads as the reference's
/// column defaults, because this port's schema has no columns for them, so the values a user changed
/// through the reference's web UI cannot be read here; the login time, which is read as the time the
/// pin passes rather than as the clock the handler gives it; and the three row values, which are the
/// ones the pin put into the model itself, so what reaches them from a stored row is read by no pin
/// here — the row read and the handler that answers it are the slice that registers the route, which
/// pins the login time as the time of the request.
@Suite struct RestV1ShapeTests {
    @Test func theCategoryDocumentCarriesTheKeysTheStructDeclares() {
        let category = Category()
        category.id = 4
        category.userID = 1
        category.title = "News"
        category.hideGlobally = false

        #expect(RestV1Shape.categoryDocument(category, counts: nil).written() ==
            "{\"id\":4,\"user_id\":1,\"title\":\"News\",\"hide_globally\":false}",
            "the four keys in the order the struct declares them, with the two counts left out")
    }

    @Test func theTwoCountsAreWrittenOnlyForTheHalfThatReadsThem() {
        let category = Category()
        category.id = 4
        category.userID = 1
        category.title = "News"
        category.hideGlobally = true

        // The reference's two count fields are pointers with `omitempty`: the half that reads them
        // writes them even for a zero, and the half that does not writes nothing. A patch that wrote
        // the counts for every document, or that skipped a zero, fires on one of the two assertions
        // here and not on the other.
        #expect(RestV1Shape.categoryDocument(category,
            counts: CategoryCounts(feedCount: 0, totalUnread: 0)).written() ==
            "{\"id\":4,\"user_id\":1,\"title\":\"News\",\"hide_globally\":true,"
            + "\"feed_count\":0,\"total_unread\":0}",
            "the counts are written for the half that read them, a zero included")
        #expect(RestV1Shape.categoryDocument(category, counts: nil).written() ==
            "{\"id\":4,\"user_id\":1,\"title\":\"News\",\"hide_globally\":true}",
            "and not for the half that did not")
    }

    @Test func theFeedDocumentCarriesTheKeySetTheSchemaHasColumnsFor() {
        let feed = Feed()
        feed.id = 3
        feed.userID = 1
        feed.url = "https://example.com/feed.xml"
        feed.siteURL = ""
        feed.title = "News"
        feed.feedDescription = ""
        feed.etag = ""
        feed.lastModified = ""
        feed.parsingErrorMessage = ""
        feed.parsingErrorCount = 2
        feed.userAgent = ""
        feed.disabled = false
        feed.ignoreHTTPCache = true
        feed.fetchViaProxy = false

        #expect(RestV1Shape.feedDocument(feed).written() ==
            "{\"id\":3,\"user_id\":1,\"feed_url\":\"https://example.com/feed.xml\","
            + "\"site_url\":\"\",\"title\":\"News\",\"description\":\"\","
            + "\"etag_header\":\"\",\"last_modified_header\":\"\","
            + "\"parsing_error_message\":\"\",\"parsing_error_count\":2,\"user_agent\":\"\","
            + "\"disabled\":false,\"ignore_http_cache\":true,\"fetch_via_proxy\":false}",
            "the fields the port has columns for, in the order the struct declares them")
    }

    @Test func theAccountDocumentIsTheReferenceModelWithItsColumnDefaults() {
        let user = User()
        user.id = 7
        user.username = "alice"
        user.isAdmin = true
        // The hash stays in the model so this pin still shows the writer leaves it out.
        user.passwordHash = "$2a$10$notwritten"

        let document = RestV1Shape.userDocument(user,
            lastLoginAt: Date(timeIntervalSince1970: 1_796_078_475.1234)).written()

        #expect(document ==
            "{\"id\":7,\"username\":\"alice\",\"is_admin\":true,\"theme\":\"light_serif\","
            + "\"language\":\"en_US\",\"timezone\":\"UTC\",\"entry_sorting_direction\":\"asc\","
            + "\"entry_sorting_order\":\"published_at\",\"stylesheet\":\"\",\"custom_js\":\"\","
            + "\"external_font_hosts\":\"\",\"google_id\":\"\",\"openid_connect_id\":\"\","
            + "\"entries_per_page\":100,\"keyboard_shortcuts\":true,\"show_reading_time\":true,"
            + "\"entry_swipe\":true,\"gesture_nav\":\"tap\","
            + "\"last_login_at\":\"2026-11-30T22:41:15.1234Z\","
            + "\"display_mode\":\"standalone\",\"default_reading_speed\":265,"
            + "\"cjk_reading_speed\":500,\"default_home_page\":\"unread\","
            + "\"categories_sorting_order\":\"unread_count\",\"mark_read_on_view\":true,"
            + "\"mark_read_on_media_player_completion\":false,\"media_playback_rate\":1,"
            + "\"block_filter_entry_rules\":\"\",\"keep_filter_entry_rules\":\"\","
            + "\"always_open_external_links\":false,\"open_external_links_in_new_tab\":true}",
            "the reference model with its column defaults, and the hash left out")
    }

    @Test func theLoginTimeIsGoTimeInUTC() {
        // The three shapes Go's RFC3339Nano writes for a time.Time: a fraction with its trailing
        // zeros dropped, no separator at all for a zero fraction, and six digits when none of them
        // is a trailing zero. The date part of each is read against `date -u -d @1796078475`, which
        // answers 2026-11-30T22:41:15 UTC.
        #expect(RestV1Shape.goTime(Date(timeIntervalSince1970: 1_796_078_475.1234)) ==
            "2026-11-30T22:41:15.1234Z", "the fraction with its trailing zeros dropped")
        #expect(RestV1Shape.goTime(Date(timeIntervalSince1970: 1_796_078_475)) ==
            "2026-11-30T22:41:15Z", "no fraction, so no separator at all")
        #expect(RestV1Shape.goTime(Date(timeIntervalSince1970: 1_796_078_475.000005)) ==
            "2026-11-30T22:41:15.000005Z", "six digits when none of them is a trailing zero")
    }
}
