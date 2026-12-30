# Testing strategy

Rivulet is developed test-first (TDD): red → green → refactor. Integration tests are not an
afterthought — they run in CI together with unit tests.

## Levels

| Level | Location | Scope |
| --- | --- | --- |
| Unit | `Tests/RivuletCoreTests`, `Tests/RivuletAppTests` | Pure logic: date parsing, charset, sanitizer rules, merge decisions, scheduling math, config, OPML, log formatting |
| Fixture/golden | `Tests/RivuletCoreTests/Fixtures/` (target resources) | Ported Miniflux corpora: encoding (11 files), parser (8 upstream and 4 local examples), XML (3), sanitizer (2) — input bytes → golden output — plus the three corpora the port wrote from the reference's output: the hostile sanitizer corpus, the XML tolerance table and the parser error corpus |
| Integration | `Tests/RivuletIntegrationTests` | Real SQLite in a temp dir, local stub feed server, the full Vapor app over real HTTP |
| Documentation | `Tests/RivuletAppTests/DocumentationConsistencyTests.swift` | The README, the deployment docs, the DocC catalog and the deploy examples show only registered commands, declared flags and configuration variables; the README links to the [CLI reference](cli.md), which lists each registered command and configuration variable exactly once; every public declaration has a doc comment |
| Manual | `Scripts/` | Real clients, the static release build, the DocC archive and rough performance numbers — see below |

Integration tests use real sockets with Vapor's client. SwiftPM copies the fixtures
as resources and tests read them through `Bundle.module`. The process harness
(`Support/SpawnedProcess.swift`) launches the built executable to check signals, exit
codes and shutdown behavior.

`AcceptanceJourneyTests` creates accounts and integration credentials through the CLI,
imports OPML and refreshes local feeds before exercising Google Reader and Fever over
HTTP. Expected values come from the fixture and independent SQL reads. Miniflux has
little Fever test coverage, so the [Fever contract](reference-notes.md#fever-api-internalfever)
comes from its handlers.

A previous comparison with a running Miniflux 2.3.3 on a shared corpus found only the
[documented differences](parity.md). The comparison harness has been retired.
See [hands-on verification](clients.md#hands-on-verification) for real app results.

## Workflow (TDD)

1. Write a failing test that describes the behavior.
2. Implement the minimal change to make it pass.
3. Refactor with tests green.
4. Bug fixes start with a regression test that reproduces the bug.

Rules:

- No production code without a corresponding test change.
- Never delete, skip or weaken a test to make the suite pass (see `AGENTS.md`).
- When behavior crosses a module boundary, cover it with an integration test, not only a unit test.

### Checking that a test can fail

While writing a test, make sure it can actually fail on the behaviour it names: break that one rule
in production code (a *probe*), watch the test go red, and revert. A test no such patch can turn red
does not pin its rule; say in the suite header what it cannot show instead. Suite headers use the
words "pin" (an assertion) and "probe" (the breaking patch) in this sense. Probes are a check you do
while writing the test; they are not recorded or counted anywhere.

## Integration test infrastructure

Support helpers live in `Tests/RivuletIntegrationTests/Support/`:

- `TestDatabase.swift` — temp-file SQLite database in a temp dir per test. It registers the same
migrations as the application and removes the directory on teardown. Fixtures can apply the whole
list with `autoMigrate()`. `VersionedMigrationTests` starts from populated V1 files and exercises
the real commands, including rollback and retry after a migration log write fails.
- `MigratedStorage.swift` — the `withMigratedStorage` helper: runs a body with a `TestDatabase` and
a prepared, schema-migrated `SQLiteStorage`, shutting the app down (and removing the temp dir) on
both success and failure; used by every suite that needs the migrated schema.
- `ServedApp.swift` — the `withServedApp` helper for the routes suites: boots the real application
on an ephemeral port with the schema migrated and runs the body with the storage, the application
and the base URL of the socket it answers on. The server is stopped before the application on both
paths, because only `ServeCommand` stops it for the happy path and a started server that is not
stopped trips `HTTPServer`'s deinit assertion instead of reporting the failure; the temp directory
is removed here, so the teardown rule stays in one place.
- `GoogleReaderRequests.swift` — the requests and answer reads the Google Reader suite shares: the
form body is sent as the bytes are given, so a rule about what the form read sees is shown by the
bytes rather than by an encoding the client added. `body(token:pairs:)` builds the POST body with
the token as the `T` field of the merged form, which is what a POST request has to carry, and
`seedIntegrationUser` creates the user the way `UserRepository.create` does — with the default "All"
category — and sets the integration credentials the token read needs, so a pin that depends on which
categories a user has reads the graph the command creates rather than a set the test made.
- `FeverRequests.swift` — the requests and answer reads the five Fever suites over a real socket
share: `get`, `post` and `head` build the path the client calls, `postParts` and `multipart` send
the body as the bytes are given so a rule about what the form read sees is shown by the bytes rather
than by an encoding the client added, and `body`, `contentType` and `header` read the answer as the
transport left it, so the pin for a method that writes no bytes reads the framing name. `seed`
creates the account through `UserRepository.create`, so the default "All" category the create path
writes is one of the rows the pins read, and answers the token the guard reads; `categoryID` reads
the id the groups golden names. The rows are written through SQL on one connection and the request
runs after that connection goes back to the pool, because the driver keeps a single pooled
connection, so a pin cannot hold one while the handler checks out another.
- `EntryFixtures.swift` — seeds users, categories and feeds, inserts entries through the repository
with a chosen status/starred state, bulk-seeds entries for pagination limits, seeds the four-entry
set the stream branch pins read, builds entry inputs, counts entries, tombstones and FTS matches,
and backdates timestamps for the retention suites.
- `DatabaseCorruption.swift` — damages a real SQLite page (the two-byte cell count of page 2, the
`_fluent_migrations` root, using the page size from the file header) so integrity tests observe
`PRAGMA quick_check` failures without shipping a corrupt database fixture.
- `FileSize.swift` — file size in bytes, throwing when the file is missing or its metadata cannot be
read, so an assertion that a WAL is empty cannot be satisfied by a deleted file.
- `CommandRun.swift` — runs one command through the in-process console. By default the
free-space and verification doubles report enough space and a healthy snapshot.
`BackupRecoveryTests` passes `SystemDatabaseVerifier()` to check real copies after deliberately
breaking a foreign key or clearing FTS5 while leaving the entries intact.
- `AccountRows.swift` — what the three account command suites (`CreateUserTests`,
`ResetPasswordTests`, `RemoveUserTests`) share: `runAccountCommand` runs one command through the
in-process console and keeps the error the run threw, because `user not found` is the reference's
wording and the one string those pins read, along with the flag of each read; the `users` and
`categories` rows read back through SQL, with the integration credentials, so a pin is not satisfied
by the repository read it is testing; and `insertAccount`, which stores a row through SQL so a pin
can seed a name the rules would reject.
- `RecordingVerifier.swift` — the `DatabaseVerifier` seam the verify pins drive: answers the
problems the pin names and records the calls the run made through it, with whether the file was
already there at the call, which is how a pin reads the check as running after the write rather than
before it. The recording is a read the helper makes on the filesystem itself, not a rule the check
applies, so a pin that reads the check as not running answers a control that does run it.
- `DatabaseContent.swift` — the content read the command suites share: the tables a file holds and
one digest line per entry, ordered by id, read through SQL, so a pin is not satisfied by the read it
is testing. `content(at:on:as:)` reads a file through its own driver, which is what the copy pins
need, because the copy is not the connection the test seeded with.
- `RecordingSpace.swift` — the filesystem the free-space pins drive instead of the real one,
because the room a real filesystem reports is not something a pin can name.
- `SubscriptionSocket.swift` — the socket the four Google Reader subscription suites read through:
the authenticated account, the rows the pins write, and the values read back through SQL.
- `TestClock.swift` — a clock that answers one injected instant, so every stamp a pipeline pin reads
is that value rather than the process clock.
- `AcceptanceJourney.swift` — the chain the acceptance journey pin runs: account and credentials,
OPML import, one refresh pass, then client requests over the socket.
- `CommandLineTests` runs the built executable with closed input and also sends an OPML export
to a missing directory. The process must report the failure, shut down cleanly and exit with code 1.
The CLI and server tests share a POSIX launcher. Each short-lived command captures stdout and stderr
in its own file and waits for its own child, so concurrent commands keep separate output and exit codes.
A child killed by a signal fails the normal exit check. The launcher closes extra descriptors in
the child after redirection. On Linux, `SpawnedProcessTests` checks the server's open descriptors
in `/proc` to ensure it cannot keep a neighboring command's output pipe open.
- `SpawnedProcess.swift` — the process harness: spawns the built `rivulet` executable, reads the
line it writes once it serves, sends signals, and reports how the child exited (`ServeProcessTests`).
The port it hands the child stays bound by the probe socket until the run ends, so a test running
beside it cannot be given that port while the child starts.
- `CallingSets.swift` — reads the acceptance clients' calling sets from
`CallingSets/` for `ClientSequenceReplayTests`. Run these alongside `RestV1SyncTests` when
changing request parsing or write handlers. The sync tests check error precedence and read back
changes across APIs. Repeating a REST bulk update sets the same starred value, while the
bookmark route and Fever's saved action toggle it.
- `StubFeedServer.swift` — in-process HTTP server serving feed fixtures with configurable behavior:
status codes, `ETag`/ `Last-Modified`, gzip, redirects, delays (before the answer, or after the head
so a body can arrive later than a deadline), cut connections, chunked responses, charset headers.
**Binds port 0** and exposes the assigned address; no fixed ports. The behavior table can be filled
after the server started, with `setBehavior(_:_:)`, which is what lets a served document name
the port the server was given. Each connection records the index of its request head so simultaneous
uploads to one path keep their own bodies. `waitForArrival(for:)` returns at the head and
answers false on cancellation. `StubReads.swift` waits for complete webhook bodies in arrival
order. A five-second deadline catches incomplete uploads. Absence and duplicate checks observe
the entire window. `StubFeedServerTests` interleaves two POSTs and exercises cancellation before
waiter registration.
- `StubProxy.swift` — minimal proxy bound to port 0: it answers the `CONNECT` handshake and then
serves one canned response on the tunnel, which is how AsyncHTTPClient proxies a request. Records
the targets it was asked to connect to.
- `FetchTestSupport.swift` — setup shared by the fetch suites: the options with the values a test
cares about named at the call site, a server, proxy or fetcher started for one test and closed on
both the success and the failure path, and the two resolvers a fetch test injects (one seeded from a
table, one counting the lookups).
- `GzipStream.swift` writes stored DEFLATE blocks for ordinary stub responses and fixed
  Huffman blocks for the small, highly compressible fixture in `FetcherHostileInputTests`.
  `RefreshPipelineTests` also serves a compact gzip RSS document that fits on the wire
  but exceeds the decoded limit. It checks the failure through SQLite.
- `TestConsole.swift` — in-process console that captures output and replays input; CLI smoke tests
run commands against a temp database through it. It records the `isSecure` flag of every read, in
the order the reads happened, so a pin can name which path a read took rather than only the value
that came back.
- `SchemaTables.swift` — the tables a database file holds, read through an application built for
that file. CLI pins use it on both sides of the migration flag, so what a pin reports is the gate
rather than a schema the test built itself.
- Nullable columns in the CLI pins are read through `decodeNil(column:)`, so a pin can tell a stored
value apart from the column being empty: decoding a `NULL` as `String` throws, which a run would
report as a failure rather than as the rule the pin reads.
- `TemporaryDirectory.swift` — unique temp directory per test, removed on teardown (used by the CLI
and probe tests).
- `TestLogging.swift` — installs a silent handler once per process through `LoggingSetup`'s
bootstrap slot, so commands can run in-process without a second `LoggingSystem.bootstrap` (swift-log
traps on a second one).
- Time injection: long-running logic takes the current time explicitly — `Retention.run(now:)` takes
Unix seconds, scheduling uses an injected clock — so tests pass fixed values and never sleep.

`SystemAddressResolver` tests pass numeric IPv4 and IPv6 addresses to the real `getaddrinfo`.
This checks the bytes in network order without a DNS query. Run
`swift test -c release --filter AddressResolutionTests` when changing the resolver. The byte checks
can pass in debug builds even if a temporary buffer escapes its lifetime.

The fetcher tests use a seeded resolver to check validation and address pinning, and a counting
resolver to check that a direct hop performs only one lookup.

`FetcherClientCacheTests` and `FetcherLifetimeTests` check peer ports for reuse and inspect the
cache after hits, cancellation and bursts of concurrent requests. A held DNS answer lets a
shutdown or deadline win before a late redirect can create a client. The DNS fixture has a
four-second fallback so a regression that waits for the answer fails within a bounded time.
`FetcherRecoveryTests` advances the cache clock across expiry while a response is pending.
The socket fixture also sends a short body or resets a connection with `SO_LINGER`.
`OutboundShutdownTests` verifies that application teardown prevents late requests from
reopening any of the three outbound pools.

`reusedPOSTConnectionCanShutDownAfterTheSecondResponse` checks that two POSTs use one
HTTP/1.1 connection and that the pool has one event loop. This makes the regression check
independent of scheduling. To investigate #173 with AsyncHTTPClient 1.37.1, run the integration
suite in a debugger that can pause one thread at a time. In the webhook failure followed by
the ntfy POST, pause the second upload at `RequestBag.finishRequestBodyStream` so the peer
can reply, then pause the delegate just after it completes the response promise. Let shutdown
proceed before resuming it. With separate loops the late idle callback can hit
`HTTP1Connections.releaseConnection` after the pool has removed the connection. Check the
runner's exit and diagnostics even when the individual test reports success.

App-level tests build the real Vapor app with a temp database and speak real HTTP over a socket: the
`/healthz` tests start the server on an ephemeral port (never the configured one) and use Vapor's
client. The same socket-level approach backs the client-API journey tests.

Use ephemeral ports, per-test directories and local servers. Pass fixed dates to the parser
and scheduler. Prefer an observable event over a sleep. Give an unbounded wait a test time
limit and make sure cancellation can end the wait.

- `FetcherClientCacheTests` holds the slow response body until all cache fillers finish.
  A slow runner cannot let the request finish before eviction is exercised.
- `HeldWebhook` holds the entire HTTP reply while the caller returns or shutdown cancels the
  send. The three client APIs and refresh keep the three-second caller bound measured from
  request arrival. The two-second cancellation checks remain independent of that bound.
  Tests join sends before closing their client.
- A bounded wait is appropriate when the rule is a deadline or an absence. Examples include
  pool exhaustion, cancellation, fetch timeouts and checking that no second webhook arrives.

### Failure and recovery coverage

Use these suites to start a focused run. The full parallel run also checks interactions
between suites. Unit checks cover policy and parsing. Integration checks use real SQLite
files or local HTTP connections. Process checks launch the built executable.

| Failure | Suites | Observable result |
| --- | --- | --- |
| Invalid settings or closed input | `ConfigTests`, `CommandLineTests`, `SpawnedProcessTests` | Oversized settings fail before SQLite creates a file. CLI errors exit normally. Concurrent commands keep independent output and exit codes. |
| Interrupted migration or failed backup | `VersionedMigrationTests`, `BackupRecoveryTests`, `PragmasTests` | The migration batch rolls back, an existing snapshot survives failed verification and a retry succeeds. Independent pools observe WAL and connection settings. |
| Blocked address, redirect or oversized response | `NetworkAddressPolicyTests`, `FetcherRedirectRuleTests`, `FetcherHostileInputTests` | Outbound policy and body limits hold across hops and decompression. |
| Interrupted download, malformed feed or rate limit | `FetchResponseTests`, `FetcherRecoveryTests`, `RefreshRecoveryTests` | A retry reuses the previous validators. A 304 after a short download and a 429 clears both errors and restores the normal schedule. Search still finds the original entry. |
| Stale refresh or failed SQLite write | `ConcurrentRefreshTests`, `RefreshNotificationTests` | Two connections expose stale writes. Rollback leaves the batch due and a successful retry sends one webhook. |
| Cancelled batch or shutdown during delivery | `SchedulerTickTests`, `IntegrationSendLifetimeTests`, `IntegrationSendsTests` | Cancellation stops admission and pending retention. Concurrent shutdown callers join the same sends before returning. |
| Signal during server work | `ServeProcessTests`, `ManualRefreshShutdownTests` | The server drains a scheduled cycle and leaves an interrupted manual refresh due. The cadence check waits for a real one-minute tick. |
| Client authentication or sync error | `GoogleReaderAuthTests`, `FeverAuthTests`, `RestV1AuthTests`, `RestV1SyncTests` | The real HTTP routes enforce credentials, error precedence and account boundaries. See [client coverage](clients.md) for the scope of replay. |
| Invalid installer arguments or release tag | `LinuxInstallerTests`, `ReleaseVersionTests`, `DeploymentSecurityTests` | The scripts reject invalid inputs. The release branch also tests upgrade rollback, verifies packaged assets and runs the static binary in a container before publication. |

The release workflow and the Swift test job exercise different artifacts. Track real clients,
external integrations and deployment checks separately in issue #130.

## Fixtures

Ported from Miniflux (Apache-2.0) into `Tests/RivuletCoreTests/Fixtures/<area>/`. The directory gets
its own `README.md` recording provenance: upstream repository, commit `c4d54f87`, license, and which
files were copied verbatim vs regenerated. `NOTICE` is updated when fixtures land. Each ported case
carries a comment pointing to the original Go test (`internal/reader/...`).

The 12 fixtures in `ParserCorpusTests` go through `FeedParser.parse`, including format detection.
Eight come from Miniflux benchmarks and fuzz seeds. The four local examples cover RSS 0.91 and
0.92, Atom 0.3 and JSON Feed 1.1. They exercise relative links, title fallbacks, dates with
offsets, item identity, HTML and enclosures.

To reproduce the golden files, use a scratch package inside a copy of Miniflux v2.3.3
(`c4d54f87`, Go 1.26.0, `TZ=UTC`) so Go allows the internal imports. Call
`parser.DetectFeedFormat` and `parser.ParseFeed` with the fixture bytes and the base URL
in the test table. For the four local files the base is `https://example.org/feeds/index`.
Write the resulting fields as `path = value`, escape line breaks and use `(empty)` for empty
strings. Long content uses the first 120 code points and SHA-256 of the full content.

`ParserBoundsTests` covers both sides of the tree depth limit and integer overflow in RSS.
`RefreshRecoveryTests` uses a loopback server and SQLite. It checks the retry headers, error
counter, schedule, read and starred state, and search results after a rejected response, a
successful update and a 304. The same suite checks oversized discovery pages and invalid OPML.

The sanitizer fixture corpus (`SanitizerFixtureCorpusTests`) reads the two `sanitizer/` HTML
fixtures the same way, end to end, and its golden files hold the output as bytes with no header
line, because the assertion compares the whole document. The run used the version `go.mod` declares,
Go 1.26.0, the reference's test helper options — `OpenLinksInNewTab: true` with what
`config.NewConfigOptions()` gives — and the base URL the reference's own benchmark pairs with each
file, because the URLs the sanitizer writes out are resolved against it, and it ran in a copy of the
pinned clone so the clone itself stayed clean.

The reference output has two exceptions. The RDF fixture has two undated items, so the
expected dates use the injected clock. Two lines in the parser error corpus describe which
adapter ran, while the reference reports the error that adapter returned.

Only the values named below were traced independently of the run, from the fixture bytes; every
other pinned value rests on the run, which is why the golden files and the test say plainly that a
golden value is the reference's output and not Rivulet's. The independent checks are: the SHA-256 of
a GUID, of an entry URL and of an entry ID (`encoding_WINDOWS-1251.xml`, the entry-1 item of
`no_encoding_ISO-8859-1.xml`, which has no GUID, and `small_atom.xml`), the windows-1251 title, the
entry-1 content of `no_encoding_ISO-8859-1.xml` — the no-label path drops the bytes that are not XML
characters — a numeric character reference kept as written inside CDATA, the epoch a date resolves
to, and an entity decoded in a media thumbnail URL. The zone name a date resolves to is not pinned,
because the reference reads it through the machine's tzdata — see `docs/parity.md` — while the epoch
and the offset are. Nothing in this corpus reads a clock, a locale or the network; the date the RDF
items start with is the clock the suite injects.

The URL layer has no fixture corpus, because the reference has none for it: its cases are the ported
tables from `internal/urllib/url_test.go` and `internal/reader/urlcleaner/urlcleaner_test.go`, plus
pins traced against Go's `net/url` source, so each suite says which pins come from the upstream
corpus and which are traced from the source, and `docs/parity.md` records where the traced subset
stops. Nothing in it reads a clock, a locale or the network. The URL rules the sanitizer reads
attribute values through — that a value already read as absolute is written as it was read, that the
control-byte check is the parse's and not the writer's, that the query is not decoded, and that the
entity decoding happens in the tokenizer before the URL part sees the value — are pinned by the
hostile corpus below.

The sanitizer's upstream corpus is ported in full except the fuzz target `FuzzSanitizer`, whose
expectation is that the sanitized output has no more tokens than the input, which needs a fuzz
harness and a seed corpus that Swift Testing has neither. The two text-layer suites port
`TestStripTags` and `TestTruncateHTML`, and name the three rules the corpus does not cover: the
count per code point rather than per Swift grapheme, the set `unicode.IsSpace` answers with as its
generated table rather than as its comment reads it, and the raw state that ends at its end tag
because the script escaping states are not ported. The tokenizer and the insertion modes have no
upstream corpus, so the eight sanitizer suites — the hostile corpus among them — name what is traced
against `golang.org/x/net/html` at the version `miniflux/go.mod` pins, v0.57.0, which is the copy
the rules were read from, and `docs/parity.md` records where that subset stops. Four of those pins
cannot be seen through the sanitizer output and are asserted through the tokenizer itself: a NUL in
a tag name, a NUL in an attribute key — neither is ever in the allowlist — the shape of the entity
table, and where comment data ends, because the renderer writes nothing for a comment.

`SanitizerHostileCorpusTests` reads
`Fixtures/sanitizer/hostile_corpus.txt`: 146 inputs that try to make the sanitizer write active
content, each with the output the reference produced for it and the rule that output pins. The inputs are ours, not
upstream's; the outputs were written by running Miniflux v2.3.3 at commit `c4d54f87` with the
reference's test helper options — `OpenLinksInNewTab: true`, base URL `http://example.org/`,
`TZ=UTC` — the same method the parser corpus uses, so a failure here is a difference in the port.
Every case can fail on the rule its line names: a case is not in the corpus when a wrong
implementation of that rule writes the same output, which is what the fixture says.

What it pins is the rules its cases name: the scheme allowlist, the data-URI prefixes, the mandatory
attributes, the pixel tracker, the blocked resources, the hidden check, what a dropped tag leaves of
its content, the control bytes the URL parse refuses while the as-read path does not, the entity
lookup inside an attribute value — which is where the URL part's entity decoding happens, because
the value reaches the URL layer already decoded — the srcset whitespace class, that the URL part
normalizes no whitespace of its own, and the order a formatting element writes its attributes in.
What it cannot pin is content inside `math` or `svg`, which the reference inserts through the
foreign-content rules this port does not have, and the rules an output cannot tell apart, such as a
raw path that is already the canonical encoding, a plus in a query that round-trips to the same
string, an attribute allowlist with a single name, a read order that is already the sorted order, or
the sort tie-break by value, which needs two attributes with the same name. The limit of 512 open
elements in `parse.go` is pinned by the two cases that mirror `TestDeeplyNestedpage`: the reference
reaches it by panicking and its own parse recovers that as an error, so a chain one past the limit
answers with nothing, and the port refuses at the same count.

The XML tolerance comparison behind `XMLToleranceTests` covered 52
inputs over the four quirk classes, read through `NewXMLDecoder` and `Token()` — the reader path,
not `Decode` — with the same reference and the same method the parser corpus uses, comparing the
token stream and how the stream ends. The run found no divergence, so the table in
`docs/reference-notes.md` records what the reference reports rather than a difference; `docs/parity.md` records only the
modeling choice for the end of the stream. The
30 cases that can fail on the rule they name are committed as the fixture
`Tests/RivuletCoreTests/Fixtures/xml/tolerance_corpus.txt`; a case is left out when a wrong
implementation of its rule writes the same stream, so the suite reads the fixture rather than
carrying the inputs inline. What the corpus cannot pin: the production a run of text came from,
which `Token()` reports as character data either way, and a stream that ends at the end of the
document inside a CDATA section, because the port reports that as the one failure case it has. A pin
cannot fail on the wording of a failure message either, which is why the test compares the case the
message names, and it cannot tell a clean end of the stream from an end reached inside an element,
which is the equivalence recorded in `docs/parity.md`.

The typed error on the parser path (`ParserErrorTests`, over
`Fixtures/parser/parser_error_corpus.txt`) is read from the same reference with the same method: 10
inputs, comparing what `DetectFeedFormat` answers, which branch `ParseFeed` takes for that answer,
and how the scan ends.

Per-suite notes — what each pin can fail on and what it cannot show — live in the header comment of
the suite itself, not here.

`LargeFeedTests` checks a 250 ms bound on the 10k-entry read path and verifies the
query plan for unread counts. Run `HeavyTests` for the 100k-entry corpus. The default
15 MiB fetch limit applies to each response body. Process memory also includes the
runtime, parser, SQLite caches and concurrent work. See the [release measurements](performance.md)
for resident memory, CPU time, disk usage and latency across runs.

`InstallerUpgradeTests` exercises the shell upgrade transaction with temporary files, a
simulated service and a test CLI. Before shipping installer changes, use disposable systemd
VMs to check a real version change with a populated database, a repeat run, a downgrade
refusal, a missing download, concurrent installers and failed backup, migration and readiness
paths. Exercise stale SQLite journals, TERM and a hard stop between file replacements. Restore
a verified snapshot with the matching executable and check account data through all three APIs. Keep test builds and VM configuration outside the repository.

`ReleaseVersionTests` checks release tags against synthetic source versions.
`ReleaseAssetTests` runs the local verification step from the workflow against dummy
files, including simultaneous replacement of the binary and checksum. It requires no
GitHub credentials and does not invoke publication. Verify the managed installation
checks in disposable VMs before updating the installer.

## Build and manual checks

These checks run outside `swift test`. The release workflow runs the static build and the
container smoke test. The checks that require a real client or deployment remain in issue #130.

| Script | What it does |
| --- | --- |
| `Scripts/client-run.sh` | Serves a seeded throwaway instance behind `Tools/clients/observer.py`, a logging proxy, so a person can walk a real client and get one JSON line per request (see `docs/clients.md`) |
| `Scripts/build-release.sh` | Builds the native static musl binary, strips debug sections from a copy, checks linkage, version, migration and status, and stages the executable, SHA-256 checksum and release installer under `.build/static/assets/` |
| `Scripts/smoke-release.sh` | Verifies the checksum and runs the selected Linux package in the scratch image with Docker. Checks version, migration, startup, health, readiness and shutdown |
| `Scripts/build-docs.sh` | Builds the DocC archive for static hosting, outside the repository |
| `Scripts/perf.sh` | Prints rough timings for a refresh pass over 100 local feeds and the read path (`docs/performance.md`) |
| `Scripts/profile-release.py` | Compares Linux release binaries on the [100k-entry workload](performance.md) with local feeds and disposable databases |

## Running

- `swift test` runs the default suites in parallel, including `LargeFeedTests`.
- `swift test --filter RivuletCoreTests` runs the core tests.
- `swift test --filter RivuletIntegrationTests` runs the integration and process tests.
- `swift build --build-tests` must finish without warnings.
- `RIVULET_HEAVY=1 swift test --force-resolved-versions` matches CI and includes the
  100,000-entry SQLite check. Run just that test with `RIVULET_HEAVY=1 swift test --filter HeavyTests`.
  Without the environment variable the heavy test is the only expected local skip.
- The WAL, connection pragma and schema cache checks use four dedicated event loops to
  exercise independent pools even on a single-core host. To verify isolation, run
  `NIO_SINGLETON_GROUP_LOOP_COUNT=1 swift test --filter 'PragmasTests|MigrationsTests'`.
  Check the log for cancellations as well as the process exit status.
- `RIVULET_SKIP_BUILD=1 Scripts/build-release.sh` checks a static artifact already on disk without
  rebuilding it.

The [release workflow](../.github/workflows/release.yml) tests packaging on pull requests that
touch the release files. It uses Swift 6.4.4 with the matching SDK and verifies the SDK against
the checksum in [Swift's release metadata](https://www.swift.org/api/v1/install/releases.json).
Only a `v*` tag matching the version in the source and changelog can trigger publication.
The workflow builds and smoke-tests each executable on a matching Linux runner.
The packaging job checks both digests before `Scripts/package-installer.sh` generates a
single `install.sh` for x86-64 and arm64. The release contains this installer, two
executables and two checksums. A local build creates an installer for its target alone.

For a cross-build, set `RIVULET_STATIC_TRIPLE` to `aarch64-swift-linux-musl` or
`x86_64-swift-linux-musl` for both scripts. Use a separate `RIVULET_BUILD_DIR`.
The host needs `llvm-strip` and support for executing the target binary on the
host and in Docker, for example through QEMU and binfmt_misc.

### Diagnosing failed test runs

CI (`.github/workflows/ci.yml`) uses `swift:latest` on `ubuntu-latest` with the
resolved dependencies. The 15-minute job budget includes setup, compilation and testing.
Compare the build and test step durations separately. Swift Testing runs tests in parallel,
so adding individual durations overstates the elapsed time. The job keeps both output streams
and checks for nonzero exits, continuation misuse, skipped tests and cancellations.
A successful process exit alone can hide a cancelled test.

To capture a local failure in Bash, run the following from the repository root.

```sh
set -o pipefail
log=$(mktemp)
echo "$log"
RIVULET_HEAVY=1 swift test --force-resolved-versions 2>&1 | tee "$log"
```

For a crash, keep the first assertion or fatal error and the backtrace of the crashing thread.
Tests run concurrently, so the last test to start may be unrelated. Include the Swift version
and the commit when reporting the failure.

## Framework

Swift Testing everywhere (`import Testing`, `@Suite`/ `@Test`, `#expect`/ `#require`) — one
framework, no mixing; XCTest and `XCTVapor` are not in the tree. Tests run in parallel by default
and every test owns its resources (temp directories, kernel-assigned ports), so no suite depends on
execution order. Use the `.serialized` trait only where a suite must share process-wide state.
