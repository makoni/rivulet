# Stage 8 — Packaging & deployment

**Goal:** one static binary on a VPS; dead-simple backups; published documentation.
**Status:** done in code; running the binary on another machine and following the runbook on a fresh
server are in the release checklist (issue 130). **Effort:** S–M. **Depends on:** stage 6.

## What this stage delivered

- `Scripts/build-release.sh` builds and checks the static musl executable and writes its checksum.
  `Scripts/package-installer.sh` bundles the deployment files, pinned download URL and binary
  digest into the Linux x86-64 release installer.
  The release workflow installs the matching Swift Static Linux SDK, runs that script and
  checks the packaged binary in a scratch container. Only tag pushes publish release assets.
- The runbook `docs/deploy.md`, the backup guide `docs/backup-restore.md`, and the deployment examples
  `Dockerfile`, `deploy/compose.yml`, `deploy/rivulet.service` and `.env.example`.
- The DocC catalog in `Sources/RivuletCore/RivuletCore.docc` and `Scripts/build-docs.sh`, which builds
  the archive for static hosting; the site is published by hand outside this repository.
  `DocumentationConsistencyTests` keeps the catalog, the README and the runbook in step with the CLI
  and the configuration.
