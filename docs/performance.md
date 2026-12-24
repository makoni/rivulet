# Release performance

The [0.1.0 performance audit](https://github.com/makoni/rivulet/issues/195) compared
three static Linux x86-64 musl builds on one Intel Core i7-7820HQ laptop with 16 GiB
of RAM, using Swift 6.4.4 and the same fixtures. **Baseline** is `60641b8`.
**Before** is release candidate `6d5e6ed`. **After** adds the refresh and entry
query changes from the audit to that candidate.

The main trade-off was lower CPU time and less SQLite write traffic at the cost
of higher peak resident memory. The strongest read improvement appeared on accounts
with many subscriptions. Fetching a single entry no longer decodes every feed.

## Three runs per binary

Numbers show the median and the range across runs. For repeated requests each
run contributes its own median. Timings varied with background load and CPU
frequency on the shared laptop. Treat overlapping ranges cautiously, especially
for broad searches and process startup. These measurements describe this fixture.

| Wall time in ms unless noted | Baseline | Before | After |
| --- | ---: | ---: | ---: |
| CLI refresh, 100 due feeds | 1,677 (1,664–4,256) | 2,274 (1,934–2,426) | 737 (737–1,990) |
| Feeds per second | 59.6 (23.5–60.1) | 44.0 (41.2–51.7) | 135.7 (50.2–135.7) |
| CLI refresh, nothing due | 14.3 (14.0–17.5) | 19.5 (16.5–20.0) | 14.9 (14.6–24.8) |
| Initial 1,000-item refresh | 1,140 (1,127–2,433) | 1,657 (1,112–2,437) | 736 (724–1,150) |
| Next 11 refreshes | 1,663 (1,167–2,383) | 1,593 (1,180–2,304) | 684 (681–1,645) |
| Unread page with total | 68.0 (64.3–88.4) | 65.7 (64.9–84.7) | 49.4 (48.8–63.5) |
| Single entry | 19.9 (18.6–28.1) | 20.6 (20.1–26.8) | 5.9 (5.7–8.6) |
| Search, 100 hits | Unsupported | 53.3 (52.3–65.1) | 39.2 (37.6–41.7) |
| Search, 10,000 hits | Unsupported | 72.9 (70.0–96.5) | 56.2 (55.8–151.3) |

| Resource | Baseline | Before | After |
| --- | ---: | ---: | ---: |
| Executable, bytes | 122,644,576 | 122,804,816 | 122,843,984 |
| Idle RSS, MiB | 73.6 (72.2–73.6) | 72.4 (72.4–73.8) | 72.4 (72.3–72.4) |
| Peak RSS, MiB | 114.2 (113.8–117.3) | 111.6 (111.4–112.3) | 121.3 (115.8–124.0) |
| 12 cycles, wall seconds | 23.07 (15.09–32.81) | 21.97 (15.20–31.29) | 8.93 (8.92–20.03) |
| 12 cycles, CPU seconds | 21.94 (14.07–31.56) | 20.98 (14.22–30.17) | 8.79 (8.79–19.56) |
| Ten searches, CPU seconds | Unsupported | 1.06 (0.60–1.63) | 0.47 (0.45–1.31) |
| Database before cycles, MiB | 18.04 | 18.04 | 18.04 (18.04–18.06) |
| Database after shutdown, MiB | 18.52 (18.51–18.52) | 18.52 | 18.12 (18.11–18.15) |
| Largest sampled WAL, MiB | 4.09 (4.05–4.11) | 4.07 (3.97–4.10) | 1.42 (1.40–1.43) |

CPU is the server's user and system time in `/proc/PID/stat`. The idle interval
registered zero CPU ticks in every run. Cycles exclude the separate searches.
Peak memory is the server's `VmHWM` after searches. WAL samples follow each
cycle and the last search, so they can miss brief peaks. All nine runs ended
with 102,011 entries, 39 open descriptors before shutdown and zero WAL bytes
after shutdown.

## What changed

- The writer used to update unchanged rows and trigger full-text indexing on
  every refresh. It now compares stored fields in groups of 64, skips identical
  writes and inserts fresh rows in feed order within the same transaction.
  Groups with duplicate identities or attachments keep the sequential path.
  Tests cover deletion markers, changing content, attachment removal, user state,
  search results, ordering and rollback on a failure in the last group.
- The unread total previously looked up a feed for each matching row. Without
  a category filter SQLite can now use a covering index for the count. Search
  still uses FTS5. Entry responses load only the subscriptions represented on
  the page. In a separate three-cycle check with 1,000 subscriptions and the
  same entries, median page time went from 188.3 to 48.7 ms and single-entry
  time from 142.8 to 5.7 ms.

## Sustained workload

In one longer run the optimized server processed 120 refreshes and 240 reads
in 161.4 seconds of wall time and 158.2 seconds of CPU time. The database
grew from 18.03 to 18.14 MiB with 102,119 entries at shutdown. The sampled
WAL reached 3.96 MiB and returned to zero on exit. Every cycle ended with 39
open descriptors. Final SQLite and full-text integrity checks passed.

| Cycles | Median RSS, MiB | High-water mark by end of interval, MiB |
| --- | ---: | ---: |
| 1–30 | 115.5 | 126.5 |
| 31–60 | 115.4 | 126.8 |
| 61–90 | 119.5 | 133.6 |
| 91–120 | 123.2 | 138.8 |

Resident memory fell to 116.9 MiB after the final searches. The working set
varies under load. A finite run cannot exclude a slow leak.

## Reproduce the comparison

Use a full clone with the audit changes, the Swift 6.4.4 toolchain and matching
`swift-6.4.4-RELEASE_static-linux-0.1.0` SDK on x86-64 Linux. The profiler requires
Python 3 with SQLite FTS5 and access to the child process in `/proc`. Allow space
for SwiftPM checkouts. Run the commands in Bash from the repository root.

```bash
set -eu
tmp=$(mktemp -d)
audit=$(git log -1 --format=%H --diff-filter=A -- Sources/RivuletCore/Storage/Repositories/EntryRepository+Refresh.swift)
test -n "$audit"
git worktree add --detach "$tmp/build" 60641b8
for version in 60641b8 6d5e6ed optimized; do
    if [ "$version" = optimized ]; then
        git -C "$tmp/build" merge --no-ff --no-commit "$audit"
    else
        git -C "$tmp/build" switch --detach "$version"
    fi
    (cd "$tmp/build" && Scripts/build-release.sh)
    cp "$tmp/build/.build/static/assets/rivulet-linux-x86_64-musl" "$tmp/$version"
done
git -C "$tmp/build" merge --abort
git worktree remove "$tmp/build"

profile=Scripts/profile-release.py
"$profile" --runs 3 --cycles 12 --legacy "$tmp/60641b8" \
    "$tmp/60641b8" "$tmp/6d5e6ed" "$tmp/optimized" > "$tmp/comparison.jsonl"
"$profile" --runs 1 --cycles 3 --feeds 1000 \
    "$tmp/6d5e6ed" "$tmp/optimized" > "$tmp/subscriptions.jsonl"
"$profile" --runs 1 --cycles 120 "$tmp/optimized" > "$tmp/sustained.jsonl"
echo "$tmp"
RIVULET_HEAVY=1 swift test --force-resolved-versions --filter HeavyTests
```

Each line of JSON describes one binary run. The first binary rotates each round.
Keep other builds and benchmarks off the host during measurement. The profiler starts
a threaded HTTP server on loopback and a fresh database per run. Only the child
processes receive the private-network override. No external feeds or credentials
are required.

1. With 16 workers and a batch size of 100, time two complete `rivulet refresh`
   processes. The first fetches 100 feeds with ten items each. Nothing is due on
   the second pass. Insert 100,000 more entries directly into SQLite before starting
   `rivulet serve`.
2. After readiness, sample two idle seconds. Each cycle refreshes a 1,000-item
   RSS feed through REST, reads 50 unread entries with their total and fetches
   entry 1. After the initial load the feed advances one item per cycle.
3. Request five pairs of searches. `needle` matches 100 entries and `match`
   matches 10,000. The baseline ignores the search parameter, so its check
   expects the unfiltered total and omits those timings.
4. Check HTTP responses, totals, unique page IDs, the single entry ID, stored
   counts, distinct fixture hashes and feed errors. Check SQLite integrity,
   foreign keys and FTS5 consistency after the first pass and after SIGTERM.

This measures local end-to-end latency, including parsing, storage and HTTP.
Network delays, real publisher payloads, TLS and concurrent client traffic are
outside this workload. The heavy integration test exercises a separate 100k corpus.
The default `LargeFeedTests` still enforce a 250 ms read bound on 10k entries.
`Scripts/perf.sh` provides a quick debug-build check with smaller feeds.

## Earlier scheduler soak

A two-hour run with 20 local stub feeds completed without crashes. Both `fetched_at` and
`next_check_at` advanced in `rivulet status --json`. The original script has been retired.
`SchedulerBatchTests`, `SchedulerTickTests` and `CadenceLoopTests` check individual rules.
