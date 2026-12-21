# Stage 4 — Ingestion & scheduling

**Goal:** unattended refresh loop; parsed entries land in the database correctly.
**Status:** done. **Effort:** M. **Depends on:** stages 3 and 1.

## Decisions this stage set

- The clock is a seam, which is what `Sources/RivuletCore/Scheduler/Clock.swift` reads: an injected
  clock answers one instant, so the pins are deterministic. Tests drive the scheduler with explicit
  `tick()` calls.
- The cadence loop is not pinned here, because nothing can pin a sleeping loop; it landed with stage 6
  as the calls the loop makes through its seam.
- The pipeline fetches, parses and sanitizes before opening one write transaction per feed.
  The merge preserves user state and tombstones. `ConcurrentRefreshTests` checks the writer
  during network waits, overlapping updates, rollback and retry.
- The icon path is the selector, the data-URL read, the download order, the checker wiring for one
  stored feed, and the resize step. The scan reads through the port's tokenizer subset, which is the
  precedent stage 3 set for the sanitizer.
- `status --json` is the minimal machine-readable contract (the release build checks it), and its
  keys are the column names; `docs/parity.md` records that it is the port's own shape.

## Exit criteria

- [x] Soak: a 2-hour run over 20 local stub feeds showed `fetched_at` and `next_check_at` advancing
  with no crashes. The soak script has since been removed; the scheduling rules it exercised are
  pinned by `SchedulerBatchTests`, `SchedulerTickTests` and `CadenceLoopTests`.

Each test suite's header comment names what its tests pin.
