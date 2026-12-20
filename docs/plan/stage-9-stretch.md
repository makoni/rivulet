# Stage 9 — Post-MVP backlog

**Goal:** the 0.1.0 scope. **Status:** in progress. **Depends on:** stages 0–8.

Each item is one issue. The order below is the suggested order of work.

## Done

- Issue 98 — a multipart part declaring `Content-Transfer-Encoding: quoted-printable` is decoded as
  Go's MIME reader decodes it (`FeverMultipartReadTests`).
- Issue 102 — feed discovery beyond the `<link rel="alternate">` scan: the well-known feed paths are
  probed in the reference's order, without following redirects, and the content is not parsed
  (`SubscriptionFinderTests`: `theWellKnownPathsAreProbedInOrderWhenTheScanAnswersNothing`,
  `aDocumentWithAMatchingLinkAnswersTheLinkWithoutProbingTheKnownPaths`; the flag itself by
  `FetcherTests`: `aRequestBuiltWithoutRedirectsAnswersTheRedirectItReceived`). Only RSS-Bridge is
  missing: Rivulet has no RSS-Bridge setting to read.
- Issue 103 — `rivulet import` takes an `http(s)` URL as the reference's import-from-URL form does,
  read through the port's fetcher (`OPMLCommandTests`:
  `anImportFromAURLWritesTheRowsTheFetchedDocumentNames`,
  `anImportFromAURLThatAnswersAnErrorStatusWritesNothing`,
  `anImportFromAPrivateAddressIsRefusedByDefault`, `theURLIsTrimmed`).
- Issue 106 — adaptive scheduling from the observed update frequency: the division rule is
  `NextCheckPolicy`, and the mode and the five values behind it are now read from the environment,
  so the refresh path stamps the schedule from the policy the configuration reads (`ConfigTests`:
  `nextCheckPolicyDefaultsAreTheReferenceValues`, `nextCheckPolicyValuesComeFromTheEnvironment`,
  `invalidPollingSchedulerFails`, `theNextCheckMinimumsAreTheReferenceValidators`; the settings
  reaching the run through `RefreshCommandTests`:
  `theSchedulingSettingReachesTheScheduleTheRunStamps`).
- Issue 110 — the Miniflux REST v1 subset and API keys, worked as stage 10.
- Issue 117 — the process test harness reports a child that exits before it starts serving as that
  exit, not as "no serve event" (`ServeProcessTests`).
- Issue 125 — the multipart header-line read reports what Go's `readMIMEHeader` reports: the initial
  line of the block starting with a space or a tab, a line with no colon, an empty key, a key byte
  outside the token set, and a value byte outside `validHeaderValueByte`, while a key with a space
  before the colon is read without canonicalization (`FeverMultipartReadTests`:
  `theFirstHeaderLineOfTheBlockCannotStartWithASpaceOrTab`, `anEmptyHeaderKeyEndsTheWholeRead`,
  `aHeaderKeyByteOutsideTheTokenSetEndsTheWholeRead`,
  `aKeyWithASpaceBeforeTheColonIsReadWithoutCanonicalization`,
  `aControlByteInAHeaderValueEndsTheWholeRead`, `aByteAtOrAbove0x80InAHeaderValueIsPartOfTheValue`).
- Issue 131 — `serve` runs the retention pass every `CLEANUP_FREQUENCY_HOURS`, and
  `rivulet cleanup` runs it once (`CadenceLoopTests`, `ServeWiringTests`, `CleanupCommandTests`).
- Issue 105 — the scraper rules applied during a refresh: the crawler gate on the scrape, the feed's
  user agent on the scrape request, the content-type rule, the same-site rule, the selectors applied to
  the document, the head's `<base href>`, and the entry-update gate the crawler flag decides
  (`RefreshScraperTests`; the table by `ScraperRulesTests`). Readability, for a page the rules do not
  apply to, came with issue 142.
- Issue 100 — the search operators `websearch_to_tsquery` reads: `or` between two operands is the OR
  operator and binds loosest, so the query is an OR of AND-groups (`a b or c` is `(a AND b) OR c`), an
  unflanked `or` is an ordinary word, and a `-` directly before a word or a quoted phrase negates the
  term inside its group (`EntrySearchExpressionTests`: `orSeparatesTheQueryIntoGroups`,
  `orBindsLooserThanTheImplicitAnd`, `anOrOutsideTheTwoOperandsIsAnOrdinaryWord`,
  `aDashBeforeATermNegatesIt`, `aDashInsideAWordIsPartOfTheWord`,
  `aGroupOfNegatedTermsOnlyIsAnsweredAsAnExclusion`, `inputWithoutSearchableTermsMatchesNothing`; the
  rows through `EntrySearchTests`: `anOrGroupMatchesEitherTerm`, `aNegatedTermExcludesTheEntriesContainingIt`,
  `anExclusionOnlySearchAnswersEveryEntryWithoutTheTerm`,
  `aPositiveGroupOrANegationOnlyGroupFollowsTheRequestedOrder`). The negation-only groups are answered
  through subqueries, unranked, because FTS5 has no unary NOT. The saved-searches half of the issue is
  not done: Miniflux 2.3.3 has no saved searches, so there is nothing to port.
- Issue 99 — the media proxy: the five `MEDIA_PROXY_*` variables (`MediaProxyConfigTests`), the
  absolute rewrite the client APIs apply to the content and the attachment urls, with the reference's
  own test cases (`MediaProxyRewriteTests`, `MediaProxyURLTests`, `MediaProxyReadTests`), and the
  `/proxy/` route against a stub origin (`MediaProxyLinkTests`, `MediaProxyRouteTests`). A fetch of a
  real media asset from a real provider is a manual check in issue 130; the differences are in
  `docs/parity.md`.
- Issue 101 — per-feed retention ages, the port's own addition (Miniflux has none): the effective age
  of a feed for a status is its own value when it has one and the global `CLEANUP_ARCHIVE_*` value
  otherwise, a negative effective age never archives that status for that feed, a zero age clamps to
  one day as the reference's `max(days, 1)` does, the batch size still caps each status's pass across
  all feeds oldest first, and the pass runs even with a negative global age (`RetentionPerFeedTests`;
  the star rule and the batch rule are pinned there too, and `RetentionTests` pins the global rule the
  override does not replace). The command is the port's own too: `rivulet retention <url>` with
  `--read-days` and `--unread-days`, a number of days, `never` or `default` (`FeedRetentionCommandTests`).
- Issue 107 — the five notification providers (webhook, ntfy, Apprise, Pushover, Telegram bot): the
  settings in the `integrations` table, set with `rivulet integration-credentials --provider` and the
  per-feed values with `rivulet feed-notifications` (`IntegrationProviderSettingsTests`,
  `FeedNotificationsCommandTests`); the integration client with its private-network guard
  (`IntegrationHTTPClientTests`); each provider's request pinned at a stub server (`WebhookClientTests`,
  `NtfyClientTests`, `AppriseClientTests`, `PushoverClientTests`, `TelegramClientTests`); and the two
  triggers — the entries a refresh inserts (`RefreshNotificationTests`, `IntegrationDispatcherTests`)
  and an entry a Google Reader or Fever client saves (`GoogleReaderSaveEntryTests`,
  `FeverSaveEntryTests`, `IntegrationDispatcherSaveEntryTests`). A round trip with each real service is
  a manual check in issue 130; the differences are in `docs/parity.md`.
- Issue 121 — `POST /v1/entries/{id}/save`, the last Capy Reader REST v1 call, worked as stage 10: the
  segment read, the rule `HasSaveEntry` reads before the row read, the row read scoped to the account and
  the accepted answer are pinned by `RestV1SaveEntryTests`; the send is the save trigger issue 107 ported,
  started without the handler waiting for it, and it runs for the webhook flag only, so an account with
  Apprise alone answers 202 with nothing sent (`docs/parity.md`).
- Issue 108 — nothing to port: Miniflux 2.3.3's OAuth2 and OIDC flow signs a user in to the web UI
  only (a session cookie and a redirect; account linking from the settings page), no client API reads
  it, and Rivulet has no web UI (`docs/parity.md`, "OAuth2 and OIDC sign-in").
- Issue 104 — nothing to port: Miniflux 2.3.3's Google Reader API ignores `broadcast` and `like`
  and refuses a label on an item, which `GoogleReaderTagsTests` already pins, and its share codes
  belong to the web UI, which Rivulet does not have (`docs/parity.md`, "Shared entries and the tags
  beyond star").
- Issue 109 — multi-user: the per-user isolation was already in the schema and pinned across the
  APIs; the account commands an operator needs without a web UI are added. `rivulet create-user`
  writes a regular account through the path `create-admin` runs (`CreateUserTests`),
  `rivulet reset-password` is the port of the reference's `reset_password.go`
  (`ResetPasswordTests`), and `rivulet remove-user <name>` deletes the row as `RemoveUser` does,
  with the schema's cascades taking every row the account owns, the search rows included
  (`RemoveUserTests`). `docs/parity.md` records the differences.
- Issue 142 — readability: a crawler feed whose rules do not apply to the page stores the article
  `ExtractContent` picks, with the reference's tests ported case by case (`ReadabilityScoringTests`,
  `ReadabilityCandidatesTests`, `ReadabilityTransformTests`, `ReadabilityArticleTests`,
  `ReadabilityExtractTests`), the reference's own output on its two test pages as goldens, the tree read
  through the parser rules of `golang.org/x/net/html` SwiftSoup does not follow (`ScraperDocumentTests`,
  `ReadabilityRenderTests`), the 512-element limit that refuses a page nested past it, and the rules'
  selection written as goquery writes it (`RefreshScraperTests`). `docs/parity.md` records the parser
  differences left and the tie between two top candidates.
- Issue 111 — versioned SQLite migrations. The first upgrade fills in missing tables and settings
  on early databases. `VersionedMigrationTests` covers data preservation, rollback and retry.

## Release

1. Complete the pre-tag client, build and deployment checks in issue 130.
2. Finish issue 112 by tagging the reviewed 0.1.0 commit and checking that the release
   includes the static musl binary and checksum. See [the changelog](../../CHANGELOG.md).
