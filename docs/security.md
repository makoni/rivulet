# Security checklist

## Outbound requests

Every outbound HTTP request goes through `Fetcher`. The application has independent client
pools for feeds, media and notifications. The CLI uses the feed fetcher for URL imports.
No request relies on the HTTP library to follow redirects.

| Source | Request path | Network policy |
| --- | --- | --- |
| Scheduled, manual and CLI refreshes | `RefreshPipeline` builds a request from the stored feed | Direct unless the feed opts into the configured proxy |
| OPML URL import | The import command downloads the OPML document before parsing it | Direct. A local file has no network request or HTTP byte limit. Imported feed settings can enable the proxy on later refreshes. |
| Subscription discovery | `SubscriptionFinder` reads the site and probes known feed paths | Direct. Probes stop at the first response, including a redirect. |
| Article extraction and icons | `Scraper` fetches the article. `IconFinder` fetches pages and candidate icons. | Direct, even for a proxied feed |
| Built-in media proxy | `MediaProxyRoutes` validates the link before fetching the origin | Direct with the media timeout. A custom media proxy receives requests from the client instead. |
| Webhook, Telegram, ntfy, Apprise and Pushover | `IntegrationHTTPClient` sends the provider request | Direct with an independent private-network flag and same-origin redirects only |

### Addresses and redirects

Each hop must have an HTTP or HTTPS URL, a nonempty host and a port in 1–65535 if specified.
The fetcher checks these before resolving a name or contacting a proxy. It uses the first
`Location` header, compares header names case-insensitively, and follows at most ten redirects.
A missing or empty location leaves the response unchanged.

Direct requests check IP literals and every address returned by the resolver. One disallowed
answer rejects the whole lookup. `NetworkAddressPolicy` rejects loopback, private, link-local,
multicast, unspecified and shared IPv4 addresses (100.64.0.0/10). IPv4-mapped IPv6 addresses
use the IPv4 rules. These checks follow Miniflux's address categories. They cannot determine
which public addresses an operator routes to internal services.

A new client pins the first validated address with `dnsOverride`. The cache key includes the
host and proxy. Even on reuse, the current answers must pass the policy. A cached connection
may still use the earlier validated address. The client lifetime is 60 seconds.

`FETCHER_ALLOW_PRIVATE_NETWORKS` applies to feed, discovery, import, article, icon and media
requests. `INTEGRATION_ALLOW_PRIVATE_NETWORKS` applies to notifications. Both default to off.
Neither flag relaxes the HTTP scheme or notification redirect rules. Notification endpoints
must keep the same scheme, host and effective port across every redirect. Configure the
final endpoint directly if a service redirects to another origin.

### Proxy trust

Only feeds marked `fetchViaProxy` use `HTTP_CLIENT_PROXY`. Use a trusted HTTP or SOCKS5
proxy that enforces its own destination restrictions. The proxy resolves the target and
Rivulet cannot check or pin its answers. Redirects keep the same proxy. An HTTPS destination
can use an HTTP CONNECT tunnel. TLS to the proxy itself and proxy credentials are unsupported.

`NetworkAddressPolicyTests`, `AddressResolutionTests`, `FetcherSecurityTests`,
`OutboundPolicyTests`, `RepeatedResponseHeadersTests`, `FetcherMethodTests` and
`IntegrationHTTPClientTests` cover address selection, client reuse, proxy routing and redirects.

## Size, time and parsing limits

- The feed defaults are 20 seconds (`HTTP_CLIENT_TIMEOUT`) and 15 MiB per response
  (`HTTP_CLIENT_MAX_BODY_SIZE`). A single deadline covers DNS, connection, redirects and
  body reads. The connect timeout is ten seconds. The deadline does not cover subsequent
  parsing or storage. A cancelled lookup can finish on the resolver thread after its result
  has been discarded.
- The response accumulator counts decoded bytes for feeds and notifications. There is no
  expansion-ratio limit. The cap bounds the accepted body, not total process memory.
  Notifications have a ten-second deadline and a fixed 15 MiB cap. The built-in media
  proxy uses `MEDIA_PROXY_HTTP_CLIENT_TIMEOUT` and the configured byte limit on the
  encoded representation because it passes the body through without decompression.
- XML feed and OPML trees allow 128 open elements including the root. JSON trees allow
  128 open arrays and objects combined. The standalone JSON scanner has a separate
  10,000-container limit. Feed refresh records a fetch or parse failure without storing
  new entries or replacing existing validators.
- The article scraper limits nesting before extraction and checks the resulting tree.
  When extraction fails, the refresh uses the feed content. Both sources pass through
  the sanitizer before storage. The scraper and sanitizer each enforce a 512-element limit.

`FetcherTests`, `FetcherHostileInputTests`, `FetcherTimingTests`, `MediaProxyRouteTests`,
`RefreshPipelineTests` and `RefreshScraperTests` cover the limits and downstream behavior.

## Auth behavior

The database logger uses at least the info level, even when the application runs at debug
level. Fluent and SQLiteKit include bound values in debug messages. Those values can contain
credentials. `ApiKeyManagementTests` checks the output of the CLI and the running server.

Rule: what the pins name. The bcrypt cost is the reference's 10, the marker the reference writes is
`$2a$`, a plaintext longer than 72 bytes is refused on the hash path, and the compare path has no
length check and reads at most the first 72 key bytes, so a longer plaintext that shares those bytes
answers as a match. The Google Reader token is the name, a slash and the lowercase hex of
`hmac_sha256(key: name + stored hash, message: empty)`; the structure rule reads exactly two parts
with empty parts kept. The guard that an empty name ends the login before any read runs first. The
Fever lookup lowercases both sides, the Google Reader read compares the name as read, and both
answer nothing when no row matches; the admin flag is what `create-admin` writes, and the existence
read runs before any rule.

Google Reader login and REST Basic authentication release the SQLite connection before
running bcrypt on Vapor's thread pool. Both compare a nonempty password against a dummy
hash for unknown names. This reduces a timing difference without guaranteeing identical
response times. `RequestPasswordTests` checks the comparisons and the storage failure response.

Where the port reads it: `BcryptHasher`, `GoogleReaderToken`, the auth middleware of
`Sources/RivuletApp/Routes`, `UserRepository` and `IntegrationRepository` reads.

Which tests can fail on them: `BcryptHasherTests` — cost, stored value, verification, random salt,
the 72-byte guard, the compare path, the marker direction; `GoogleReaderTokenTests` — the goldens
from the reference's own run, the lowercase hex, the slash, the structure rule; `ClientAuthTests` —
the two reads and the control pin that shows the account lookup lowercases what it is given while
these do not; `GoogleReaderAuthTests` — the field names, the two shapes, the guards, the header
shape rules, the two 401 shapes; `UserValidationTests` and `IntegrationValidationTests` — the
character class read per Unicode scalar, the byte-counted minimum, the order of the two duplicate
checks, the per-user exclusion, the rule that a blank password read keeps the stored value.

What this pass cannot pin: the timing form of the constant-time compare, which the reference reads
through `crypto/subtle` — a patch here that compared with `==` would answer the same for every input
the suite can build, so the form is stated in the code comment; a plaintext that holds a NUL byte,
which is the dependency's divergence, because Vapor's C implementation measures the key with
`strlen` — `docs/parity.md` records it, and no patch of this port can change the measurement; the
marker this port writes; the single-row limit of the reads; the wording of the reported failures;
the guard's password half, which answers 401 for every input this suite can build; and the role
model, because the reference's `IsAdminUser` check gates its API user endpoints and this port has no
such endpoint yet — the admin flag is read by `create-admin` and by `list`, and nothing treats it as
a gate, so there is nothing to pin.

## Sanitized content

The HTML tokenizer decodes entities before the sanitizer checks attributes. Only allowed
tags and per-tag attributes are emitted. Missing mandatory attributes can remove the
element. The sanitizer drops scripts, hidden content and tracking pixels. A fragment over
the nesting limit produces an empty string.

External resource URLs are resolved against the entry or article base, then checked
against the URI scheme allowlist. Image data URLs and in-page anchors have separate rules.
The sanitizer checks every image candidate in `srcset` and restricts iframe domains.
A URI allowed in rendered HTML does not automatically qualify as a server request.
API media rewriting operates on the stored HTML and the built-in media route applies
the network policy again when the client requests a signed link.

The 146-case `SanitizerHostileCorpusTests` fixture and the sanitizer, tokenizer and
URL suites exercise the reference behavior. `MediaProxyRewriteTests` and
`MediaProxyReadTests` check rewriting and the three client APIs. See
[parity](parity.md#html-sanitizer-stage-3) for parser differences, including foreign
content, and [testing](testing.md) for fixture provenance.

## Dependency audit

On 2026-12-20 we compared all 39 pins in `Package.resolved` with the Swift entries in the
[GitHub Advisory Database](https://github.com/advisories?query=ecosystem%3Aswift).
Matching repository URLs yielded 26 distinct non-withdrawn advisories across eight packages.
None of the pinned versions fell in the affected ranges. The table lists only packages
with matching advisories and uses the highest first-patched version across all ranges.

| Package | Pin here | Advisories | Highest first patched |
| --- | --- | --- | --- |
| swift-asn1 | 1.8.1 | 1 | 1.3.1 |
| swift-crypto | 5.4.0 | 1 | 4.3.1 |
| swift-nio | 2.106.1 | 5 | 2.100.0 |
| swift-nio-extras | 1.35.5 | 2 | 1.34.1 |
| swift-nio-http2 | 1.47.0 | 8 | 1.45.0 |
| swift-nio-ssl | 2.39.1 | 1 | 2.4.1 |
| async-http-client | 1.37.1 | 1 | 1.13.2 |
| vapor | 4.122.4 | 7 | 4.90.0 |

Two of them touch the rules this document names. The unbounded HTTP/1 header block
(GHSA-rj37-6j9x-74q6, CVE-2026-28980, high) is a dependency-level rule. This port
reads no header-block limit of its own, so what it has is the cap the dependency added at 2.100.0,
which the pin is above — a pin here could only read the dependency's number, not a rule the port
has. The decompressor ratio limit bypass through an inflated `Content-Length` (GHSA-6ph5-fww6-vfwv,
CVE-2026-28975, medium) belongs to a guard this port does not have at all, because the ratio guard
was removed: the body cap is the only limit, which is upstream's shape, and the fix is what the
pinned version carries.

## Rules checked by hand, not by a pin

That no fixture, test or document in the repository carries a secret, a token or a personal feed
list; that the sanitizer allowlists were not widened to make a test pass; that the escape hatch is
off by default and every test that turns it on names why; and that no fetch path sleeps or fetches
inside a command that should not. These are the agreement in `AGENTS.md` under Safety, and they are
checked by reading the code, not by a pin.
