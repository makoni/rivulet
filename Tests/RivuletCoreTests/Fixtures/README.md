# Fixture corpus

Upstream inputs are byte-for-byte copies from Miniflux **v2.3.3** at commit `c4d54f87`
(Apache License 2.0, see `/LICENSE` and `/NOTICE`). The table distinguishes those inputs from
local examples and reference output.

| Directory | Upstream path | Files |
| --- | --- | --- |
| `encoding/` | `internal/reader/encoding/testdata` | 11 |
| `parser/` | `internal/reader/parser/testdata` | 8 |
| `parser/` | Local examples `rss_091.xml`, `rss_092.xml`, `atom_03.xml`, `json_11.json` | 4 |
| `parser/parser_error_corpus.txt` | not an upstream file — the parser error corpus the plan names, see below | 1 |
| `parser/golden/` | Output of Miniflux on all twelve parser inputs | 12 |
| `xml/` | `internal/reader/xml/testdata` | 3 |
| `sanitizer/` | `internal/reader/sanitizer/testdata` | 2 |
| `sanitizer/golden/` | not an upstream file — the reference's output on the two fixtures, see below | 2 |
| `sanitizer/hostile_corpus.txt` | not an upstream file — the corpus the plan names, see below | 1 |
| `xml/tolerance_corpus.txt` | not an upstream file — the tolerance corpus the plan names, see below | 1 |
| `readability/` | `internal/reader/readability/testdata` | 2 |
| `readability/golden/` | not an upstream file — the reference's output on the two pages, see below | 2 |

Upstream tests for these files live next to them (`encoding_test.go`, `decoder_test.go`);
where a Rivulet test mirrors an upstream assertion, it names the upstream test in a comment.
The whole corpus is copied in one go so that later slices of stage 3 work on the same inputs;
the eight upstream parser fixtures are used only as benchmark and fuzz inputs — no upstream test
asserts their parsed output, so the parser tests define their own expected values as golden files.
As of the charset, the XML reader, the parser corpus, the hostile sanitizer corpus, the tolerance
corpus, the parser error corpus and the sanitizer fixture corpus slices, `encoding/`, `xml/`
including `xml/tolerance_corpus.txt`, `parser/` including `parser/parser_error_corpus.txt`,
`sanitizer/hostile_corpus.txt`, the two `sanitizer/` HTML files and the two `readability/` pages
are read by tests. The two
`sanitizer/` HTML files are read end to end against `sanitizer/golden/`: upstream reads them only in
`BenchmarkSanitize` and `BenchmarkTruncateHTML`, and no upstream test asserts what they produce, so
their golden files are the reference's output from a run rather than a ported assertion.
`parser/golden/`, `sanitizer/golden/`, `sanitizer/hostile_corpus.txt`, `xml/tolerance_corpus.txt`
and `parser/parser_error_corpus.txt` contain reference output and locally assembled cases. The golden files are the reference's output on the fixtures above — each file says so on its
own line, except the two sanitizer goldens, which are the output byte for byte because the test
compares the whole document — and the three corpora are the reference's output on inputs of our own,
written by running Miniflux v2.3.3 at commit `c4d54f87` on Go 1.26.0, the version `go.mod` declares,
with the clock fixed to UTC. Two kinds of line are not the reference's answer for their input, and
the files name them: the two date lines of `parser/golden/rdf_UTF8.xml.golden.txt` record the clock
the suite injects, because the adapter answers with the clock for an item that has no date; and the
outcome lines of `parser/parser_error_corpus.txt` name the branch the switch takes, which for a
routed case whose scan fails is not what the reference answers — for those two it answers with the
failure the adapter reports. The tolerance corpus was read through `NewXMLDecoder` and `Token()`,
the reader path, and the parser error corpus through `DetectFeedFormat` and the switch `ParseFeed`
makes. Each file names the rule its input pins, and each says what cannot be pinned: the corpora
also say that a case is left out when a wrong implementation of the rule its line names writes the
same output, so a rule that no output can tell apart has no case. The two sanitizer goldens were
written by running that same reference with `OpenLinksInNewTab: true` and the options
`config.NewConfigOptions()` gives, against the base URL the reference's own benchmark pairs with
each file, because the URLs the sanitizer writes out are resolved against it; the run was made on a
copy of the pinned clone, so the clone itself stayed clean. None of the five is Rivulet's output:
they record what the reference produces, so a test failing against them is a difference in the
implementation under test. Regenerating any of the five means running the reference again, never
running Rivulet.

The five were run again on that toolchain, in a copy of the pinned clone, and each value reproduces
the file committed here — except the two kinds of line named above, which a fresh run answers with
its own clock and with the adapter's failure. The counts the run reported are in the stage file.

At the pinned commit, `internal/reader/readability/testdata` is a symbolic link to the
sanitizer test data. The two input pages are identical in both directories. Each suite
uses its own expected output. The two `readability/` pages are read end to end against `readability/golden/`. Upstream reads them
only in `BenchmarkExtractContent`, and no upstream test asserts what they produce, so
`readability/golden/` contains reference output. Each of its two
files is the reference's `ExtractContent` answer for its page, byte for byte and with no header line,
because the test compares the whole extraction. Both pages answer the base URL `""`. They were written
by the pinned commit's own `ExtractContent`, called from a test file added to a copy of the pinned
clone, on Go 1.27.3. The reference picks its top candidate by walking a Go map, whose order changes
from run to run, so a tie would make the answer change too; fifteen runs wrote the same bytes, so no
tie decides these two pages. The Wikipedia test applies one difference to its golden before comparing,
the `noscript` content that `docs/parity.md` records, and names it; the file itself stays as the
reference wrote it. Like the five above, neither file is Rivulet's output, and regenerating them means
running the reference again.

To refresh the corpus, copy the files again from the pinned commit rather than editing
them here; a local edit would silently invalidate the provenance above.
