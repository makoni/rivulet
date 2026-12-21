# Stage 6 — CLI & operations

**Goal:** everything is manageable without touching the database or a web UI.
**Status:** every exit criterion met. **Effort:** M. **Depends on:** stages 1–5.

## Decisions this stage set

- The commands are runs through the in-process console: `add`, `remove`, `list` for the feeds, `list`
  for the categories and the accounts, `backup`, `vacuum`, `refresh`, `status`. The flag that names
  which read `list` makes is a flag rather than an argument, because an argument has no default, so a
  run cannot name an optional listing.
- `status --json` is stable for monitoring and for the soak: it is the contract stage 4 set, and `list`
  does not grow a second machine-readable form.
- The process harness reads events rather than time — a line the child writes, a response, an exit —
  and kills the child on both paths, so the rules it holds cannot be pinned by a patch to production
  code; the suite names them in its header.
- The wiring runs the cadence loop to its end and the shutdown hook once after it, which is the
  reference's position for the teardown; this is what the process checks read as "no lost refresh
  batch". Dispatch sources observe SIGINT and SIGTERM before the server starts. Their
  callbacks run on a queue where it is safe to resume a waiting task. SIGHUP is not ported.
- The server logs failures and releases each batch report before the next wait.

## Exit criteria

- [x] The deployment runbook needs nothing beyond these commands: `docs/deploy.md` calls only commands
  the dispatch registers and only flags those signatures declare, and every command it calls is one the
  plan pins as a run. The one tool the page names outside that set is Litestream, named there as
  outside the port.

Each test suite's header comment names what its tests pin.
